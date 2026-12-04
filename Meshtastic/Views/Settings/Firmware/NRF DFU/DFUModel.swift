//
//  to.swift
//  Meshtastic
//
//  Created by jake on 12/2/25.
//

import Foundation
import NordicDFU
import CoreBluetooth
import OSLog

// A simple enum to track the UI state
enum DFUUpdateState: Equatable {
    case idle
	case starting
    case uploading
    case success
    case error(String)

	var isError: Bool {
		if case .error = self { return true }
		return false
	}
}

/// Whether a dropped BLE DFU starts over. From Meshtastic nRF52 Bootloader 2.6.0 the bootloader
/// drops an unfinished transfer on disconnect and accepts a fresh START on the next connection.
/// An older one answers that START with invalid state, and NordicDFU resets it and reconnects on
/// its own; the restart limit bounds whatever is left.
enum DFURestartPolicy {
	static let maxRestarts = 3
	static let delay: Duration = .seconds(2)
	/// How long each connection, and the scan for the bootloader after the radio restarts into
	/// it, may take. NordicDFU's default of 10 seconds is often too short for a radio to restart
	/// and start advertising its bootloader, which is the most common way these updates fail.
	static let connectionTimeout: TimeInterval = 25
	/// How long a restart looks for a bootloader advertising somewhere the app hasn't seen,
	/// before going back to the radio's normal identifier.
	static let bootloaderScan: TimeInterval = 10
	/// How long restarts keep trying before any bootloader has been reached. Until then the radio
	/// still has its firmware and boots back into it, so a restart is safe but has to stop
	/// somewhere; the bootloader itself gives up on an idle update after 6 minutes.
	static let budgetBeforeBootloader: Duration = .seconds(300)

	/// `finishing` covers a user stop and the disconnect after activation, when the device is
	/// booting its new firmware and a fresh session would reach it. Without a known bootloader
	/// the restart goes back to the radio's firmware, which sends it into the bootloader again.
	static func shouldRestart(
		linkLost: Bool,
		bootloaderTargetKnown: Bool,
		finishing: Bool,
		restartsSoFar: Int,
		elapsed: Duration
	) -> Bool {
		guard linkLost, !finishing, restartsSoFar < maxRestarts else { return false }
		return bootloaderTargetKnown || elapsed < budgetBeforeBootloader
	}
}

/// The default selector, remembering which peripheral it picked so a restart can go straight
/// back to the bootloader, which may advertise at a different address from the application.
private final class BootloaderPeripheralSelector: DFUPeripheralSelector {
	private(set) var selectedIdentifier: UUID?

	override func select(_ peripheral: CBPeripheral, advertisementData: [String: AnyObject], RSSI: NSNumber, hint name: String? = nil) -> Bool {
		let selected = super.select(peripheral, advertisementData: advertisementData, RSSI: RSSI, hint: name)
		if selected {
			selectedIdentifier = peripheral.identifier
		}
		return selected
	}
}

class DFUViewModel: NSObject, ObservableObject {
    // MARK: - Published Properties (UI Binding)
    @Published var progress: Double = 0.0
    @Published var state: DFUUpdateState = .idle
    @Published var statusMessage: String = "Ready"
	/// What kind of error ended the last attempt, for the update report.
	private(set) var lastErrorClass: String?
	/// Set when the library confirms an abort. Handing the radio back to the app before
	/// this lands restarts discovery while NordicDFU still owns the peripheral.
	@Published private(set) var didAbort = false
	/// True after the transfer, while the radio restarts into the new firmware.
	@Published private(set) var isRestarting = false
	/// True when the last failure came before any firmware went across: the radio never
	/// reached, or never stayed in, its bootloader's update mode.
	@Published private(set) var failedBeforeTransfer = false
	
    // MARK: - DFU Controller
    private var dfuController: DFUServiceController?
	private var selector = BootloaderPeripheralSelector()
	private var zipFileUrl: URL?
	private var targetIdentifier: UUID?
	/// Set when the upload begins. START has erased the application by then, so the peripheral
	/// last connected to is the bootloader.
	private var transferStarted = false
	/// The same, for this attempt only: Try Again starts a new attempt but keeps
	/// `transferStarted`, which picks the radio to retry against.
	private var attemptReachedTransfer = false
	/// The bootloader every restart goes back to, kept once known since a restart's own session
	/// never reports `.uploading` if it fails to connect.
	private var restartTarget: UUID?
	private var stopRequested = false
	private var activating = false
	private var restarts = 0
	private var restartTask: Task<Void, Never>?
	/// When this attempt started, for the restart budget.
	private var attemptStarted = ContinuousClock.now

    // MARK: - Start DFU
    /// Call this function from your SwiftUI View
    /// - Parameters:
    ///   - peripheral: The CoreBluetooth device you are connected to
    ///   - zipFileUrl: The local URL of the Firmware Zip file
    func startDFU(peripheral: CBPeripheral, zipFileUrl: URL) {
		self.zipFileUrl = zipFileUrl
		self.targetIdentifier = peripheral.identifier
		self.selector = BootloaderPeripheralSelector()
		self.transferStarted = false
		self.attemptReachedTransfer = false
		self.restartTarget = nil
		self.stopRequested = false
		self.activating = false
		self.restarts = 0
		self.attemptStarted = .now
        self.didAbort = false
		self.isRestarting = false
		self.failedBeforeTransfer = false
        self.state = .uploading
		Logger.services.info("NRF DFU: starting on \(peripheral.identifier.uuidString, privacy: .public)")
		run(targetIdentifier: peripheral.identifier)
    }

	/// True once an update has been started, so Try Again can go back to the same radio.
	var canRetry: Bool { targetIdentifier != nil && zipFileUrl != nil }

	/// Starts over after a failure. A radio that failed mid-update is usually still waiting in
	/// its bootloader with no app connection, so go back to the bootloader when one was reached.
	func retry() {
		guard let target = bootloaderIdentifier ?? targetIdentifier else { return }
		stopRequested = false
		activating = false
		restarts = 0
		attemptStarted = .now
		didAbort = false
		isRestarting = false
		failedBeforeTransfer = false
		attemptReachedTransfer = false
		progress = 0
		state = .starting
		statusMessage = "Reconnecting..."
		Logger.services.info("NRF DFU: retrying on \(target.uuidString, privacy: .public)")
		run(targetIdentifier: target)
	}

	private func run(targetIdentifier: UUID) {
		guard let zipFileUrl, let firmware = try? DFUFirmware(urlToZipFile: zipFileUrl) else {
			Logger.services.error("NRF DFU: could not read the firmware zip")
			self.lastErrorClass = "InvalidZip"
			self.state = .error("Invalid Zip File")
			return
		}

		let initiator = DFUServiceInitiator(queue: .main, delegateQueue: .main)
		initiator.forceScanningForNewAddressInLegacyDfu = true
		initiator.dataObjectPreparationDelay = 0.4
		initiator.enableUnsafeExperimentalButtonlessServiceInSecureDfu = true
		initiator.forceDfu = false
		initiator.disableResume = true
		initiator.packetReceiptNotificationParameter = 8
		initiator.connectionTimeout = DFURestartPolicy.connectionTimeout
		initiator.peripheralSelector = selector
		initiator.delegate = self
		initiator.progressDelegate = self
		initiator.logger = self

		self.dfuController = initiator.with(firmware: firmware)
			.start(targetWithIdentifier: targetIdentifier)
	}

	/// The peripheral to start over against: the bootloader the library scanned for after the
	/// buttonless jump, or the original target when the bootloader kept its address.
	private var bootloaderIdentifier: UUID? {
		restartTarget ?? selector.selectedIdentifier ?? (transferStarted ? targetIdentifier : nil)
	}

	/// Starts the update over from START after the link dropped. Runs at once rather than
	/// waiting on the user: a drop before START leaves a valid application, which the bootloader
	/// boots after 6 minutes without activity. After START it waits in DFU with no application.
	///
	/// When no bootloader was found, usually because the radio took longer to restart into it
	/// than the scan waited, the restart first looks for a bootloader advertising anywhere,
	/// since it may have come up at an identifier the app hasn't seen. If none answers, the
	/// restart goes back to the radio's own firmware, which restarts it into the bootloader.
	private func restart(after error: DFUError, message: String) -> Bool {
		let linkLost = error == .deviceDisconnected || error == .failedToConnect
		let bootloaderIdentifier = self.bootloaderIdentifier
		guard DFURestartPolicy.shouldRestart(
				linkLost: linkLost,
				bootloaderTargetKnown: bootloaderIdentifier != nil,
				finishing: stopRequested || activating,
				restartsSoFar: restarts,
				elapsed: ContinuousClock.now - attemptStarted
			  ),
			  let target = bootloaderIdentifier ?? targetIdentifier else {
			return false
		}
		restarts += 1
		let attempt = restarts + 1
		let attempts = DFURestartPolicy.maxRestarts + 1
		Logger.services.warning("NRF DFU: link lost (\(message, privacy: .public)), starting over, attempt \(attempt) of \(attempts), bootloader known: \(bootloaderIdentifier != nil)")
		if let bootloaderIdentifier {
			restartTarget = bootloaderIdentifier
		}
		progress = 0
		isRestarting = false
		state = .starting
		statusMessage = String(
			localized: "Reconnecting (attempt \(attempt) of \(attempts))…",
			comment: "Firmware update status while an nRF52 update starts over; the attempt number, then the number of attempts"
		)
		let lookForBootloader = bootloaderIdentifier == nil
		restartTask = Task { @MainActor [weak self] in
			try? await Task.sleep(for: DFURestartPolicy.delay)
			guard let self, !Task.isCancelled else { return }
			var target = target
			if lookForBootloader, let found = await DFUBootloaderScanner().find(within: DFURestartPolicy.bootloaderScan) {
				Logger.services.info("NRF DFU: restarting against the bootloader found by scanning")
				self.restartTarget = found
				target = found
			}
			guard !Task.isCancelled else { return }
			self.restartTask = nil
			self.run(targetIdentifier: target)
		}
		return true
	}

    // Abort function
    func abort() {
		stopRequested = true
		if let restartTask {
			// Between attempts there is no library session to abort.
			restartTask.cancel()
			self.restartTask = nil
			dfuStateDidChange(to: .aborted)
			return
		}
        _ = dfuController?.abort()
    }
}

// MARK: - DFU Service Delegate (State Changes)
extension DFUViewModel: DFUServiceDelegate {
	
    func dfuStateDidChange(to state: DFUState) {
		// delegateQueue is .main, so we're already on the main thread
		switch state {
		case .starting:
			self.state = .starting
			self.statusMessage = state.description
		case .completed:
			self.isRestarting = false
			self.state = .success
			self.statusMessage = "Update Complete"
			self.progress = 1.0
		case .disconnecting:
			self.activating = true
			self.isRestarting = true
			self.statusMessage = "Disconnecting..."
		case .aborted:
			self.isRestarting = false
			self.state = .error("Aborted")
			self.statusMessage = "Update Aborted"
			self.didAbort = true
		case .uploading:
			self.transferStarted = true
			self.attemptReachedTransfer = true
			self.state = .uploading
			self.statusMessage = "Uploading..."
		default:
			self.statusMessage = state.description
		}
		Logger.services.info("NRF DFU State changed: \(state.description)")
    }
    
    func dfuError(_ error: DFUError, didOccurWithMessage message: String) {
		if restart(after: error, message: message) {
			return
		}
		if stopRequested {
			// A stop during a connect attempt ends as a connect failure, not `.aborted`.
			dfuStateDidChange(to: .aborted)
			return
		}
		self.failedBeforeTransfer = !attemptReachedTransfer
		self.lastErrorClass = "DFUError.\(String(describing: error))"
		// The tries go into the message, which is also what the update report carries.
		let reason = restarts > 0 ? "\(message) (after \(restarts + 1) tries)" : message
		self.state = .error(reason)
		self.statusMessage = "Error: \(reason)"
    }
}

// MARK: - DFU Progress Delegate (Progress Bar)
extension DFUViewModel: DFUProgressDelegate {
    func dfuProgressDidChange(for part: Int, outOf totalParts: Int, to progress: Int, currentSpeedBytesPerSecond: Double, avgSpeedBytesPerSecond: Double) {
		// Convert 0-100 Int to 0.0-1.0 Double for SwiftUI ProgressView
		self.progress = Double(progress) / 100.0
		
		Logger.services.info("NRF DFU Progress: \(progress)%")
	}
}

// MARK: - Logger Delegate (Optional)
extension DFUViewModel: LoggerDelegate {
    func logWith(_ level: LogLevel, message: String) {
		Logger.services.info("NRF DFU Log: \(message)")
    }
}
