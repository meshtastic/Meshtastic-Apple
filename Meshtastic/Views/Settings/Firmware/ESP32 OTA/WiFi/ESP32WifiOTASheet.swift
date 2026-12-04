//
//  ESP32WifiOTASheet.swift
//  Meshtastic
//
//  Created by jake on 12/20/25.
//

import SwiftUI
import os
import CryptoKit

struct ESP32WifiOTASheet: View {
	@EnvironmentObject var accessoryManager: AccessoryManager
	@Environment(\.dismiss) var dismiss
	@Environment(\.modelContext) var context
	@Environment(\.firmwareUpdateRadio) private var radio
	@StateObject var ota = ESP32WifiOTAViewModel()
	/// The update being reported to Datadog; a retry starts a new one.
	@State private var attempt: FirmwareFlashAttempt?
	
	// The file we're updating, and the place we're updating it to
	let binFileURL: URL
	
	// IP address of the host (optional)
	@State var host: String?
	
	// To dismiss the intro sheet when complete.
	let onUpdateComplete: (() -> Void)?
	
	@State var alreadyRebooted: Bool = false
	/// Retained so dismissing the sheet cancels it. Without this the flow could resume after
	/// cleanup had already handed the radio back and start a transfer against a reconnected node.
	@State private var otaTask: Task<Void, Never>?

	init(binFileURL: URL, host: String? = nil, onUpdateComplete: (() -> Void)? = nil) {
		self.onUpdateComplete = onUpdateComplete
		self.binFileURL = binFileURL
		self._host = State(initialValue: host)
	}
	
	var body: some View {
		FirmwareOTAUpdateSheet(
			progress: ota.progress,
			statusState: ota.otaState,
			statusMessage: ota.statusMessage,
			isStartDisabled: accessoryManager.activeDeviceNum == nil,
			onStart: { startWifiProcess() },
			onRetry: {
				var transaction = Transaction(animation: .none)
				transaction.disablesAnimations = true
				withTransaction(transaction) {
					ota.retry()
				}
			},
			onDismiss: {
				if let onUpdateComplete = self.onUpdateComplete, ota.otaState == .completed {
					onUpdateComplete()
				} else {
					dismiss()
				}
			}
		)
		.onReceive(NotificationCenter.default.publisher(for: .otaDeviceNotice)) { notice in
			guard let message = notice.object as? String else { return }
			ota.handleDeviceNotice(message)
			guard ota.deviceRefusal != nil else { return }
			// The radio is not going into update mode, so there is nothing left to wait for.
			otaTask?.cancel()
			otaTask = nil
			// It refused, which means it did not reboot — whatever the reboot command
			// returned. Retry has to ask again rather than transfer to a radio still running
			// its normal firmware. Only cleared here: a failure after a successful reboot
			// must not re-send it, since by then the mesh connection is gone.
			alreadyRebooted = false
		}
		.onChange(of: ota.otaState) { _, state in
			switch state {
			case .completed:
				attempt?.succeeded()
			case .error:
				let errorClass = ota.deviceRefusal != nil ? "DeviceRefusal" : (ota.lastErrorClass ?? "OTAError")
				attempt?.failed(errorClass: errorClass, message: ota.lastReportableMessage ?? ota.statusMessage, percentDone: ota.progress)
			default:
				break
			}
		}
		.onDisappear {
			// Closed while the update was still going.
			attempt?.cancelled(percentDone: ota.progress)
			Logger.services.info("📡 [ESP32 WiFi OTA] Sheet dismissed (otaInProgress=\(accessoryManager.otaInProgress))")
			otaTask?.cancel()
			otaTask = nil
			if accessoryManager.otaInProgress {
				releaseRadio()
			}
		}
	}

	/// Hand the radio back to the app: let discovery and auto-connect pick the device up once it
	/// reboots into the new firmware.
	private func releaseRadio() {
		Logger.services.info("📡 [ESP32 WiFi OTA] Releasing the radio, restarting discovery")
		accessoryManager.otaInProgress = false
		accessoryManager.userRequestedConnectionCancellation = false
		accessoryManager.shouldAutomaticallyConnectToPreferredPeripheralAfterError = true
		accessoryManager.startDiscovery()
	}
	
	// MARK: - Logic
	
	private func startWifiProcess() {
		guard let deviceNum = accessoryManager.activeDeviceNum,
			  let connectedNode = getNodeInfo(id: deviceNum, context: context),
			  let user = connectedNode.user else {
			return
		}
		attempt = FirmwareFlashAttempt(radio: radio, method: .esp32WiFi)

		otaTask = Task {
			do {
				// Read before Step 2. The reboot drops this socket, and the loader has no name to look up.
				let otaHost = try await handoffIPv4Address()
				host = otaHost
				let device = accessoryManager.activeConnection?.device

				if !alreadyRebooted {
					// Claim the radio before the reboot command goes out. The device reboots
					// into OTA mode as soon as it lands and the connection drops with it; the
					// Firmware screen keys its content off otaInProgress, so without this it
					// swaps to the "please reconnect" placeholder and takes this sheet — and
					// the update — down with it, leaving the device waiting in OTA mode.
					Logger.services.info("📡 [ESP32 WiFi OTA] Step 1: claiming the radio (node \(deviceNum), host \(otaHost, privacy: .private))")
					accessoryManager.otaInProgress = true
					accessoryManager.shouldAutomaticallyConnectToPreferredPeripheralAfterError = false

					// Move heavy file reading/hashing off the Main Actor
					let sha256Digest = try await Task.detached(priority: .userInitiated) {
						let data = try Data(contentsOf: binFileURL)
						return Data(SHA256.hash(data: data))
					}.value

					Logger.services.debug("Requesting reboot for OTA with hash: \(sha256Digest as NSData)")

					Logger.services.info("📡 [ESP32 WiFi OTA] Step 2: sending reboot into OTA mode")
					try await accessoryManager.sendRebootOta(fromUser: user, toUser: user, mode: .otaWifi, otaHash: sha256Digest)
					Logger.services.info("📡 [ESP32 WiFi OTA] Reboot command accepted")

					// Give the packet a moment to send before disconnecting
					try await Task.sleep(for: .seconds(0.5))
					Logger.services.info("📡 [ESP32 WiFi OTA] Step 3: disconnecting")
					try await accessoryManager.disconnect()
					Logger.services.info("📡 [ESP32 WiFi OTA] Disconnected")
					alreadyRebooted = true
				}

				// The sheet can be dismissed while the reboot settles, which cancels this task
				// and hands the radio back. Do not start a transfer after that.
				guard !Task.isCancelled else {
					Logger.services.info("📡 [ESP32 WiFi OTA] Cancelled before the transfer — sheet was dismissed")
					return
				}

				// Begin the HTTP update
				Logger.services.info("📡 [ESP32 WiFi OTA] Step 4: starting the transfer")
				await ota.startUpdate(
					host: otaHost,
					firmwareUrl: self.binFileURL,
					loaderName: WifiOTABeacon.loaderName(forNodeNum: deviceNum)
				)
				Logger.services.info("📡 [ESP32 WiFi OTA] Transfer returned, state \(ota.otaState.rawValue, privacy: .public) error \(ota.errorMessage ?? "none", privacy: .public)")

				// Attempt to reconnect after update. The reconnect needs the gate open, but
				// the sheet stays up: releaseRadio only restores discovery and auto-connect,
				// and the Firmware screen behind it rebuilds once the node is back.
				if let device {
					accessoryManager.otaInProgress = false
					accessoryManager.userRequestedConnectionCancellation = false
					accessoryManager.shouldAutomaticallyConnectToPreferredPeripheralAfterError = true
					try await Task.sleep(for: .seconds(3))
					try await accessoryManager.connect(to: device, retries: 5)
				}
			} catch OTAError.notAnIPv4Address {
				Logger.services.error("📡 [ESP32 WiFi OTA] Failed: \(OTAError.missingIPv4Address, privacy: .public)")
				ota.reportFailure(OTAError.missingIPv4Address)
				if accessoryManager.otaInProgress {
					releaseRadio()
				}
			} catch is CancellationError {
				// Dismissing the sheet cancels this task mid-sleep, which arrives here as a
				// thrown cancellation rather than the guard above. Not a failure.
				Logger.services.info("📡 [ESP32 WiFi OTA] Cancelled — sheet was dismissed")
				releaseRadio()
			} catch {
				Logger.services.error("📡 [ESP32 WiFi OTA] Failed: \(error.localizedDescription, privacy: .public)")
				attempt?.failed(errorClass: FirmwareFlashAttempt.errorClass(of: error), message: FirmwareFlashAttempt.reportableMessage(of: error), percentDone: 0)
				releaseRadio()
			}
		}
	}

	/// IPv4 address to dial after the reboot. See `WifiOTAHandoffAddress`.
	private func handoffIPv4Address() async throws -> String {
		let peer: String?
		if WifiOTAHandoffAddress.ipv4Literal(host) == nil,
		   let tcp = accessoryManager.activeConnection?.connection as? TCPConnection {
			peer = await tcp.connectedIPv4Address()
		} else {
			peer = nil
		}
		guard let address = WifiOTAHandoffAddress.resolve(providedHost: host, connectedPeerIPv4: peer) else {
			throw OTAError.notAnIPv4Address
		}
		return address
	}
}

#Preview {
	ESP32WifiOTASheet(
		binFileURL: URL(fileURLWithPath: "/tmp/firmware-esp32-heltec-2.5.18.bin"),
		host: "192.168.1.100"
	)
	.environmentObject(AccessoryManager.shared)
}
