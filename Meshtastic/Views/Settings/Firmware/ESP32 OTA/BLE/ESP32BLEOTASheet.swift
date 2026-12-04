//
//  ESP32BLEOTASheet.swift
//  Meshtastic
//
//  Created by jake on 12/20/25.
//

import SwiftUI
import os
import CoreBluetooth
import CryptoKit

struct ESP32BLEOTASheet: View {
	@EnvironmentObject var accessoryManager: AccessoryManager
	@Environment(\.dismiss) var dismiss
	@Environment(\.modelContext) var context
	@Environment(\.firmwareUpdateRadio) private var radio
	@StateObject var ota = ESP32BLEOTAViewModel()
	/// The update being reported to Datadog; a retry starts a new one.
	@State private var attempt: FirmwareFlashAttempt?
	
	@State var rebootSuccessful = false
	/// The radio as the app knew it before the reboot, so Try Again can reconnect to it.
	@State private var otaDevice: Device?
	/// The radio has to be reconnected before the next try, and hasn't been yet.
	@State private var needsReconnect = false
	
	// The stuff we're updating, and the place we're updating it to
	let binFileURL: URL

	// To dismiss the intro sheet when complete.
	var onUpdateComplete: (() -> Void)?

	@State var peripheral: CBPeripheral?
	/// Retained so dismissing the sheet cancels it. Without this the flow could resume after
	/// cleanup had already handed the radio back and start a transfer against a reconnected node.
	@State private var otaTask: Task<Void, Never>?
	
	var body: some View {
		FirmwareOTAUpdateSheet(
			progress: ota.transferProgress,
			statusState: ota.otaStatus,
			statusMessage: ota.statusMessage,
			isStartDisabled: accessoryManager.activeDeviceNum == nil,
			onStart: { startBLEProcess() },
			onRetry: {
				let mustRestartRadio = needsReconnect || (rebootSuccessful && !ota.reachedDevice)
				var transaction = Transaction(animation: .none)
				transaction.disablesAnimations = true
				withTransaction(transaction) {
					ota.retry()
				}
				if mustRestartRadio {
					reconnectForRetry()
				}
			},
			onDismiss: {
				if let onUpdateComplete, ota.otaStatus == .completed {
					onUpdateComplete()
				} else {
					dismiss()
				}
			}
		)
		.task {
			// Attempt to grab peripheral from current BLE connection
			if let connection = accessoryManager.activeConnection?.connection as? BLEConnection {
				self.peripheral = await connection.peripheral
			}
		}
		.onReceive(NotificationCenter.default.publisher(for: .otaDeviceNotice)) { notice in
			guard let message = notice.object as? String else { return }
			ota.handleDeviceNotice(message)
			guard ota.deviceRefusal != nil else { return }
			// The radio is not going into update mode, so there is nothing left to wait for.
			// Without this the transfer keeps scanning for a device that will never appear.
			otaTask?.cancel()
			otaTask = nil
			// It refused, which means it did not reboot — whatever the reboot command
			// returned. Retry has to ask again rather than transfer to a radio still running
			// its normal firmware. Only cleared here: a refusal is the one case where we know
			// the reboot did not happen, and a failure after a successful reboot must not
			// re-send it, since by then the mesh connection is gone.
			rebootSuccessful = false
		}
		.onChange(of: ota.otaStatus) { _, status in
			switch status {
			case .completed:
				attempt?.succeeded()
			case .error:
				let errorClass = ota.deviceRefusal != nil ? "DeviceRefusal" : (ota.lastErrorClass ?? "OTAError")
				attempt?.failed(errorClass: errorClass, message: ota.lastReportableMessage ?? ota.statusMessage, percentDone: ota.transferProgress)
			default:
				break
			}
		}
		.onDisappear {
			// Closed while the update was still going.
			attempt?.cancelled(percentDone: ota.transferProgress)
			Logger.services.info("📡 [ESP32 BLE OTA] Sheet dismissed (otaInProgress=\(accessoryManager.otaInProgress))")
			otaTask?.cancel()
			otaTask = nil
			if accessoryManager.otaInProgress {
				releaseRadio()
			}
		}
	}

	/// Hand the radio back to the app: restart discovery and let auto-connect pick the device up
	/// once it reboots into the new firmware.
	private func releaseRadio() {
		Logger.services.info("📡 [ESP32 BLE OTA] Releasing the radio, restarting discovery")
		accessoryManager.otaInProgress = false
		accessoryManager.userRequestedConnectionCancellation = false
		accessoryManager.shouldAutomaticallyConnectToPreferredPeripheralAfterError = true
		accessoryManager.startDiscovery()
	}
	
	// MARK: - Logic

	/// The last try never reached the radio in update mode, and by now its OTA loader has
	/// usually given up and booted back into the firmware. Sending the update again from
	/// there needs the reboot command again, and that needs the radio connected, so reconnect
	/// to it. The radio stays claimed for the update, which keeps this screen up; Update is
	/// available again once the connection is back. If it can't reconnect, the screen fails
	/// again with Try Again, which tries the reconnect again.
	private func reconnectForRetry() {
		rebootSuccessful = false
		needsReconnect = true
		guard let otaDevice else {
			ota.reportReconnectFailure()
			return
		}
		otaTask?.cancel()
		otaTask = Task {
			Logger.services.info("📡 [ESP32 BLE OTA] Reconnecting to the radio before trying again")
			do {
				try await accessoryManager.connect(to: otaDevice, retries: 5)
				needsReconnect = false
			} catch is CancellationError {
				// The screen closed.
			} catch {
				Logger.services.error("📡 [ESP32 BLE OTA] Couldn't reconnect for another try: \(error.localizedDescription, privacy: .public)")
				ota.reportReconnectFailure()
			}
		}
	}

	/// Waits for the radio to say it is restarting into update mode, or for the time limit.
	/// Firmware that predates the confirmation says nothing, and then the update carries on
	/// once the wait ends. A refusal is handled where notices arrive, which cancels this wait.
	private static func awaitRebootConfirmation() async {
		await withTaskGroup(of: Void.self) { group in
			group.addTask {
				for await notice in NotificationCenter.default.notifications(named: .otaDeviceNotice) {
					guard let message = notice.object as? String else { continue }
					if case .progress = OTARefusal.classify(message) { return }
				}
			}
			group.addTask {
				try? await Task.sleep(for: ESP32BLEOTATimings.rebootConfirmation)
			}
			await group.next()
			group.cancelAll()
		}
	}
	
	private func startBLEProcess() {
		// Safe unwrap of required data
		guard let deviceNum = accessoryManager.activeDeviceNum,
			  let connectedNode = getNodeInfo(id: deviceNum, context: context),
			  let user = connectedNode.user else {
			return
		}
		attempt = FirmwareFlashAttempt(radio: radio, method: .esp32Bluetooth)

		otaTask = Task {
			do {
				if !rebootSuccessful {
					// 0. Claim the radio before the reboot command goes out. The device reboots into
					// OTA mode as soon as it lands, and the Firmware screen keys its content off
					// otaInProgress — a disconnect arriving while this is still false tears this
					// sheet down mid-update and leaves the device in OTA mode with nothing driving
					// it. Stopping discovery here also keeps the teardown from re-arming it.
					Logger.services.info("📡 [ESP32 BLE OTA] Step 1: claiming the radio (node \(deviceNum), peripheral \(peripheral?.identifier.uuidString ?? "nil", privacy: .private))")
					accessoryManager.otaInProgress = true
					accessoryManager.shouldAutomaticallyConnectToPreferredPeripheralAfterError = false
					accessoryManager.stopDiscovery()

					// 1. Move file reading/hashing to a detached task to avoid blocking Main Thread
					let sha256Digest = try await Task.detached(priority: .userInitiated) {
						let data = try Data(contentsOf: binFileURL)
						let digest = SHA256.hash(data: data)
						return Data(digest)
					}.value
					
					// 2. Send the reboot command via existing connection. Listen for the radio's
					// confirmation before sending, so a quick reply isn't missed.
					otaDevice = accessoryManager.activeConnection?.device
					let confirmation = Task { await Self.awaitRebootConfirmation() }
					Logger.services.info("📡 [ESP32 BLE OTA] Step 2: sending reboot into OTA mode")
					do {
						try await accessoryManager.sendRebootOta(fromUser: user, toUser: user, mode: .otaBle, otaHash: sha256Digest)
					} catch {
						confirmation.cancel()
						throw error
					}
					rebootSuccessful = true
					Logger.services.info("📡 [ESP32 BLE OTA] Reboot command accepted, waiting for the radio to confirm")
					await withTaskCancellationHandler {
						await confirmation.value
					} onCancel: {
						confirmation.cancel()
					}
					try Task.checkCancellation()

					// 3. Disconnect app so the ViewModel can grab the new OTA-Mode advertisement
					Logger.services.info("📡 [ESP32 BLE OTA] Step 3: disconnecting")
					try await accessoryManager.disconnect()
					Logger.services.info("📡 [ESP32 BLE OTA] Disconnected")

					// 4. Wait briefly for device to reboot
					try await Task.sleep(nanoseconds: 2_000_000_000) // 2 seconds
				}
				
				// The sheet can be dismissed during either sleep above, which cancels this task
				// and hands the radio back. Do not start a transfer after that.
				guard !Task.isCancelled else {
					Logger.services.info("📡 [ESP32 BLE OTA] Cancelled before the transfer — sheet was dismissed")
					return
				}

				// 5. Start the OTA process. Discovery and auto-connect are restored when this
				// sheet closes, not here: clearing the flag on completion lets the Firmware
				// screen rebuild and dismiss the sheet before the result is read.
				Logger.services.info("📡 [ESP32 BLE OTA] Step 4: starting the transfer")
				await ota.startOTA(binURL: binFileURL)
				Logger.services.info("📡 [ESP32 BLE OTA] Transfer returned, status \(String(describing: ota.otaStatus), privacy: .public)")

			} catch is CancellationError {
				// Dismissing the sheet cancels this task mid-sleep, which arrives here as a
				// thrown cancellation rather than the guard below. Not a failure.
				Logger.services.info("📡 [ESP32 BLE OTA] Cancelled — sheet was dismissed")
				releaseRadio()
			} catch {
				Logger.services.error("📡 [ESP32 BLE OTA] Failed: \(error.localizedDescription, privacy: .public)")
				attempt?.failed(errorClass: FirmwareFlashAttempt.errorClass(of: error), message: FirmwareFlashAttempt.reportableMessage(of: error), percentDone: 0)
				releaseRadio()
			}
		}
	}
}

#Preview {
	ESP32BLEOTASheet(binFileURL: URL(fileURLWithPath: "/tmp/firmware-esp32-s3-2.5.18.bin"))
		.environmentObject(AccessoryManager.shared)
}
