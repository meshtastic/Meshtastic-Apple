//
//  NRFDFUSheet.swift
//  Meshtastic
//
//  Created by Jake Bordens on 12/11/25.
//

import SwiftUI
import OSLog

struct NRFDFUSheet: View {
	@Environment(\.firmwareUpdateRadio) private var radio
	@Environment(\.dismiss) var dismiss
	@EnvironmentObject var accessoryManager: AccessoryManager
	@StateObject private var dfuViewModel = DFUViewModel()
	/// The update being reported to Datadog; a retry starts a new one.
	@State private var attempt: FirmwareFlashAttempt?
	/// Held so closing the sheet while it's still reaching the radio cancels the start.
	@State private var startTask: Task<Void, Never>?

	let firmwareToFlash: URL
	/// Set when the radio's bootloader may not take a Bluetooth update. The firmware update is
	/// still tried first, since it's the less risky step and firmware 2.8.3 and later reports the
	/// bootloader; only if the radio then doesn't go into update mode is the bootloader offered.
	var bootloaderAdvice: BootloaderAdvice?
	/// The board's PlatformIO target, for opening the bootloader upgrade.
	var platformioTarget: String?
	/// The `.uf2` build of the same release, offered when the Bluetooth update fails before
	/// any firmware goes across.
	var usbFirmware: FirmwareFile?
	/// Set when the radio's Bluetooth pairing keeps the update from working. The update isn't
	/// offered; this opens the Bluetooth settings instead, after the sheet closes.
	var onOpenBluetoothSettings: (() -> Void)?

	@State private var showBootloaderUpgrade = false
	@State private var showUSBUpdate = false
	@State private var isPreparingUSB = false
	@State private var usbError: String?
	@State private var usbDownloadTask: Task<Void, Never>?

	var body: some View {
		FirmwareUpdateView(
			stage: stage,
			progress: dfuViewModel.progress,
			detail: dfuViewModel.statusMessage,
			isStartDisabled: !NRFUpdateOffers.deviceCanRunBluetoothUpdate
				|| !(accessoryManager.activeConnection?.connection is BLEConnection),
			onStart: { startTask = Task { await startUpdate() } },
			onRetry: {
				// A Bluetooth retry replaces a USB download that hasn't finished.
				cancelUSBDownload()
				if dfuViewModel.canRetry {
					accessoryManager.otaInProgress = true
					accessoryManager.shouldAutomaticallyConnectToPreferredPeripheralAfterError = false
					accessoryManager.stopDiscovery()
					attempt = FirmwareFlashAttempt(radio: radio, method: .nordicDFU)
					dfuViewModel.retry()
				} else {
					startTask = Task { await startUpdate() }
				}
			},
			onDismiss: {
				if stage.isUnderWay {
					Task { await stopUpdate() }
				} else {
					dismiss()
				}
			},
			// Only blame the bootloader when it isn't known to be current.
			failureNotice: dfuViewModel.failedBeforeTransfer && bootloaderAdvice != nil ? .didNotEnterUpdateMode : nil,
			onUpgradeBootloader: NRFUpdateOffers.deviceCanRunBluetoothUpdate && bootloaderAdvice != nil && platformioTarget != nil
				? { showBootloaderUpgrade = true } : nil,
			readyNotice: !NRFUpdateOffers.deviceCanRunBluetoothUpdate ? .updateFromAnotherDevice
				: onOpenBluetoothSettings != nil ? .noPinPairing
				: NRFUpdateOffers.warnsBeforeStart(advice: bootloaderAdvice) ? .outdatedBootloader : nil,
			onUseUSB: NRFUpdateOffers.offersUSB(
				failedBeforeTransfer: dfuViewModel.failedBeforeTransfer,
				hasUSBFirmware: usbFirmware != nil
			) ? { useUSB() } : nil,
			isPreparingUSB: isPreparingUSB,
			usbError: usbError,
			// Changing the radio's pairing doesn't help on a device that can't run the update.
			onOpenBluetoothSettings: onOpenBluetoothSettings.flatMap { open in
				NRFUpdateOffers.deviceCanRunBluetoothUpdate ? open : nil
			}.map { open in
				{
					dismiss()
					open()
				}
			}
		)
		.hostedSheet(isPresented: $showUSBUpdate) {
			if let usbFirmware {
				UF2MassStorageView(fileURL: usbFirmware.localUrl)
					.environment(\.firmwareUpdateRadio, radio)
			}
		}
		.hostedSheet(isPresented: $showBootloaderUpgrade) {
			if let platformioTarget {
				BootloaderUpgradeView(platformioTarget: platformioTarget)
					.environment(\.firmwareUpdateRadio, radio?.withoutFirmware)
			}
		}
		.onChange(of: dfuViewModel.state) { _, state in
			switch state {
			case .success:
				attempt?.succeeded()
			case .error(let message):
				if dfuViewModel.didAbort {
					attempt?.cancelled(percentDone: dfuViewModel.progress)
				} else {
					attempt?.failed(errorClass: dfuViewModel.lastErrorClass ?? "DFUError", message: message, percentDone: dfuViewModel.progress)
				}
			default:
				break
			}
		}
		.onDisappear {
			// Closed while the update was still going.
			attempt?.cancelled(percentDone: dfuViewModel.progress)
			usbDownloadTask?.cancel()
			usbDownloadTask = nil
			startTask?.cancel()
			startTask = nil
			if accessoryManager.otaInProgress {
				restoreDiscovery()
			}
		}
	}

	private var stage: FirmwareUpdateStage {
		switch dfuViewModel.state {
		case .idle:
			return .ready
		case .starting:
			return .preparing
		case .uploading:
			if dfuViewModel.isRestarting { return .restarting }
			// The library reports uploading from the moment it starts, before the radio has
			// restarted into its bootloader; nothing has gone across until progress moves.
			return dfuViewModel.progress > 0 ? .sending : .preparing
		case .success:
			return .done
		case .error:
			return .failed
		}
	}

	private func startUpdate() async {
		guard let connection = accessoryManager.activeConnection?.connection as? BLEConnection else {
			Logger.services.error("NRF DFU: no active BLE connection, cannot start")
			return
		}
		let peripheral = await connection.peripheral
		// Closed while reaching the radio: don't claim it or start an update nobody can see.
		guard !Task.isCancelled else {
			Logger.services.info("NRF DFU: start cancelled, the sheet was closed")
			return
		}
		// The DFU library reboots the radio into the bootloader and reconnects to it on its
		// own. Stop scanning and auto-connect first or the app grabs the device out from under it.
		accessoryManager.otaInProgress = true
		accessoryManager.shouldAutomaticallyConnectToPreferredPeripheralAfterError = false
		accessoryManager.stopDiscovery()
		Logger.services.info("NRF DFU: handing the radio to the DFU library")
		attempt = FirmwareFlashAttempt(radio: radio, method: .nordicDFU)
		dfuViewModel.startDFU(peripheral: peripheral, zipFileUrl: firmwareToFlash)
	}

	/// Opens the USB update with the same release's `.uf2` build, downloading it first if needed.
	private func useUSB() {
		guard let usbFirmware, !isPreparingUSB else { return }
		usbError = nil
		if FileManager.default.fileExists(atPath: usbFirmware.localUrl.path) {
			showUSBUpdate = true
			return
		}
		isPreparingUSB = true
		usbDownloadTask = Task {
			defer {
				isPreparingUSB = false
				usbDownloadTask = nil
			}
			do {
				try await usbFirmware.download()
				// A download can finish after Try Again cancelled it.
				guard !Task.isCancelled else { return }
				showUSBUpdate = true
			} catch is CancellationError {
				// The screen closed.
			} catch let error as URLError where error.code == .cancelled {
				// The screen closed.
			} catch {
				Logger.services.error("NRF DFU: couldn't download the USB firmware: \(error.localizedDescription, privacy: .public)")
				usbError = String(localized: "Couldn't download the USB firmware. Check your internet connection and try again.", comment: "Shown under Update over USB Instead when the .uf2 firmware download fails")
			}
		}
	}

	private func cancelUSBDownload() {
		usbDownloadTask?.cancel()
		usbDownloadTask = nil
		isPreparingUSB = false
	}

	/// Abort, then wait for the library to confirm before handing the radio back: restarting
	/// discovery while NordicDFU still owns the peripheral lets auto-connect grab it out from
	/// under the abort. Bounded, because an abort that never confirms must not leave the app
	/// unable to find the radio again.
	private func stopUpdate() async {
		dfuViewModel.abort()
		let deadline = Date().addingTimeInterval(3)
		while !dfuViewModel.didAbort && Date() < deadline {
			try? await Task.sleep(for: .milliseconds(100))
		}
		if !dfuViewModel.didAbort {
			Logger.services.error("NRF DFU: abort was not confirmed, handing the radio back anyway")
		}
		if accessoryManager.otaInProgress {
			restoreDiscovery()
		}
		dismiss()
	}

	/// Give the radio back to the app once DFU is finished: restart discovery and
	/// let auto-connect pick the device up when it reboots into the new firmware.
	private func restoreDiscovery() {
		Logger.services.info("NRF DFU: restoring discovery")
		accessoryManager.otaInProgress = false
		accessoryManager.userRequestedConnectionCancellation = false
		accessoryManager.shouldAutomaticallyConnectToPreferredPeripheralAfterError = true
		accessoryManager.startDiscovery()
	}
}

#Preview {
	NRFDFUSheet(firmwareToFlash: URL(fileURLWithPath: "/tmp/firmware-nrf52840.zip"))
		.environmentObject(AccessoryManager.shared)
}
