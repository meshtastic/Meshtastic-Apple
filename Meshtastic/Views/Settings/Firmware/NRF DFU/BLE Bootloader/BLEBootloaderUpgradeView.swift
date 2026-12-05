//
//  BLEBootloaderUpgradeView.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import OSLog
import SwiftUI

/// Upgrades an nRF52 radio's bootloader over Bluetooth, then reinstalls its firmware.
struct BLEBootloaderUpgradeView: View {
	@Environment(\.dismiss) private var dismiss
	@Environment(\.firmwareUpdateRadio) private var radio
	@EnvironmentObject private var accessoryManager: AccessoryManager
	@StateObject private var model: BLEBootloaderUpgradeModel
	/// The update being reported to Datadog; a retry starts a new one.
	@State private var attempt: FirmwareFlashAttempt?
	@State private var showStopConfirmation = false
	/// Set when the radio's Bluetooth pairing is No PIN, which keeps a Bluetooth update from
	/// starting. The upgrade isn't offered; this opens the Bluetooth settings after the sheet closes.
	private let onOpenBluetoothSettings: (() -> Void)?

	init(package: BLEBootloaderPackage, firmware: FirmwareFile, onOpenBluetoothSettings: (() -> Void)? = nil) {
		_model = StateObject(wrappedValue: BLEBootloaderUpgradeModel(package: package, firmware: firmware))
		self.onOpenBluetoothSettings = onOpenBluetoothSettings
	}

	/// A step failed after writing started: closing now gives up the only way to finish over
	/// Bluetooth, so it takes a second tap.
	private var leavesRadioWithoutFirmware: Bool {
		if case .failed = model.stage { return model.firmwareMayBeGone }
		return false
	}

	/// The bootloader reports another version after the install: the firmware is back on, but
	/// the upgrade didn't take.
	private var bootloaderNotInstalled: String? {
		if case .done(let reportedVersion) = model.stage { return reportedVersion }
		return nil
	}

	/// The upgrade hasn't started and the radio's pairing mode keeps it from working.
	private var isBlockedByPairing: Bool {
		model.stage == .ready && onOpenBluetoothSettings != nil
	}

	var body: some View {
		FirmwareUpdateScreen(
			title: Text("Bootloader Update", comment: "Title of the bootloader update screen"),
			onClose: {
				if model.stage == .downloading {
					// Nothing has been sent to the radio yet.
					model.stop()
					dismiss()
				} else if model.isUnderWay || leavesRadioWithoutFirmware {
					showStopConfirmation = true
				} else {
					dismiss()
				}
			},
			allowsSwipeToClose: false
		) {
			FirmwareUpdateCard(title: title, message: message) {
				switch model.stage {
				case .writingBootloader, .writingFirmware:
					FirmwareUpdateProgressBar(progress: model.progress, isIndeterminate: model.progress == 0)
						.accessibilityLabel(title)
				case .downloading, .findingBootloader, .installingBootloader:
					FirmwareUpdateProgressBar(progress: 0, isIndeterminate: true)
						.accessibilityLabel(title)
				case .ready where !isBlockedByPairing:
					FirmwareUpdateLearnMore(notes: [
						.init(symbol: "cable.connector.slash", text: String(localized: "Unplug the radio's USB cable first.", comment: "Bluetooth bootloader update screen, under Learn More")),
						.init(symbol: "clock", text: String(localized: "It takes about ten minutes. Keep the app open and your phone nearby.", comment: "Bluetooth bootloader update screen, under Learn More")),
						.init(symbol: "checkmark.shield", text: String(localized: "Nothing is written unless the bootloader matches this radio.", comment: "Bluetooth bootloader update screen, under Learn More"))
					])
				case .ready, .done, .alreadyCurrent, .failed:
					EmptyView()
				}
			}
			actions
		}
		.hostedConfirmation(
			Text("Stop the update?", comment: "Title of the confirmation shown when closing an update in progress"),
			isPresented: $showStopConfirmation,
			titleVisibility: .visible
		) {
			Button(role: .destructive) {
				model.stop()
				dismiss()
			} label: {
				Text("Stop Update", comment: "Button that abandons an update in progress")
			}
			Button(role: .cancel) { } label: {
				Text("Keep Waiting", comment: "Button that returns to an update in progress")
			}
		} message: {
			if model.firmwareMayBeGone {
				Text("The radio has no firmware until this finishes. If you stop, it stays in its bootloader until you install firmware over USB.",
					 comment: "Explains what happens when a Bluetooth bootloader update is stopped after writing started")
			} else {
				Text("The device stays in update mode until the update finishes or you power it off and on again.",
					 comment: "Explains what happens to the device when an update is abandoned")
			}
		}
		.onChange(of: model.stage) { _, stage in
			switch stage {
			case .done(let reportedVersion):
				if let reportedVersion {
					attempt?.failed(errorClass: "BLEBootloaderNotInstalled", message: "bootloader reports \(reportedVersion) after install", percentDone: 1)
				} else {
					attempt?.succeeded()
				}
			case .alreadyCurrent(let version):
				attempt?.notNeeded(reason: "bootloader \(version) already current")
			case .failed:
				let failure = model.lastFailure
				if failure?.errorClass == "Cancelled" {
					attempt?.cancelled(percentDone: model.progress)
				} else {
					attempt?.failed(errorClass: failure?.errorClass ?? "BLEBootloader", message: failure?.message ?? "", percentDone: model.progress)
				}
			default:
				break
			}
		}
		.onDisappear {
			if model.isUnderWay {
				attempt?.cancelled(percentDone: model.progress)
				model.stop()
			}
			if accessoryManager.otaInProgress {
				restoreDiscovery()
			}
		}
	}

	// MARK: - Wording

	private var title: String {
		switch model.stage {
		case .ready where isBlockedByPairing:
			return FirmwareUpdateCallout.noPinPairing.title
		case .ready:
			return String(localized: "Update Bootloader - Bluetooth", comment: "The Bluetooth bootloader upgrade: its Maintenance button and its screen's title before it starts")
				// The same string as the Maintenance button, broken at the dash so the heading
				// doesn't wrap with the dash starting a line.
				.replacingOccurrences(of: " - ", with: "\n")
		case .downloading:
			return String(localized: "Downloading", comment: "Bluetooth bootloader update screen title while downloading")
		case .findingBootloader:
			return String(localized: "Getting Your Radio Ready", comment: "Bluetooth bootloader update screen title while the radio restarts into its bootloader")
		case .writingBootloader:
			return String(localized: "Sending the Bootloader", comment: "Bluetooth bootloader update screen title while the bootloader is written")
		case .installingBootloader:
			return String(localized: "Installing the Bootloader", comment: "Bluetooth bootloader update screen title while the radio installs its new bootloader")
		case .writingFirmware:
			return String(localized: "Reinstalling the Firmware", comment: "Bluetooth bootloader update screen title while the firmware is written")
		case .done where bootloaderNotInstalled != nil:
			return String(localized: "The Bootloader Wasn't Updated", comment: "Bluetooth bootloader update screen title after a failure")
		case .done:
			return String(localized: "Bootloader Updated", comment: "Bluetooth bootloader update screen title when it finished")
		case .alreadyCurrent:
			return String(localized: "Bootloader Already Up to Date", comment: "Bluetooth bootloader update screen title when the radio already had the latest bootloader")
		case .failed:
			return String(localized: "The Bootloader Wasn't Updated", comment: "Bluetooth bootloader update screen title after a failure")
		}
	}

	/// The firmware that goes on after the bootloader, as people know it.
	private var firmwareVersion: String {
		FirmwareFileVersion.version(in: model.firmware.localUrl.lastPathComponent) ?? model.firmware.versionId
	}

	private var message: String {
		switch model.stage {
		case .ready where isBlockedByPairing:
			return FirmwareUpdateCallout.noPinPairing.message
		case .ready:
			return String(
				localized: "Installs Meshtastic nRF52 Bootloader \(model.package.version) for faster, more reliable Bluetooth updates, then installs firmware \(firmwareVersion).",
				comment: "Bluetooth bootloader update screen message before it starts; the bootloader version, then the firmware version put on afterwards"
			)
		case .done(let reportedVersion):
			if let reportedVersion {
				return String(
					localized: "The firmware is back on, but the bootloader reports \(reportedVersion) instead of \(model.package.version).",
					comment: "Bluetooth bootloader update finished, but the bootloader reports another version; the reported version, then the expected one"
				)
			}
			return String(localized: "The radio is restarting into its firmware. The app reconnects on its own.", comment: "Bluetooth bootloader update screen message when it finished")
		case .alreadyCurrent(let version):
			return String(
				localized: "This radio already has bootloader \(version). Nothing was written, and the radio is restarting into its firmware.",
				comment: "Bluetooth bootloader update found the bootloader already current; the bootloader version"
			)
		case .failed(let reason):
			return reason
		default:
			return model.detail
		}
	}

	// MARK: - Actions

	@ViewBuilder
	private var actions: some View {
		switch model.stage {
		case .ready where isBlockedByPairing:
			Button {
				dismiss()
				onOpenBluetoothSettings?()
			} label: {
				Label {
					Text("Open Bluetooth Settings", comment: "Button on the firmware update screen that opens the radio's Bluetooth settings when its pairing mode blocks the update")
				} icon: {
					Image(systemName: "gearshape")
				}
				.frame(maxWidth: .infinity)
			}
			.buttonStyle(.borderedProminent)
			.tint(.accentFill)
			.controlSize(.large)
		case .ready:
			Button(action: start) {
				Text("Update Bootloader", comment: "Button that opens the bootloader upgrade from the firmware update screen")
					.frame(maxWidth: .infinity)
			}
			.buttonStyle(.borderedProminent)
			.tint(.accentFill)
			.controlSize(.large)
			.disabled(!(accessoryManager.activeConnection?.connection is BLEConnection))
		case .failed where !model.canRetry:
			Button {
				dismiss()
			} label: {
				Text("Close", comment: "Button that closes the bootloader update screen after a refusal that trying again won't change")
					.frame(maxWidth: .infinity)
			}
			.buttonStyle(.bordered)
			.controlSize(.large)
		case .failed:
			Button(action: start) {
				Label {
					Text("Try Again", comment: "Button that restarts a firmware update that failed")
				} icon: {
					Image(systemName: "arrow.clockwise")
				}
				.frame(maxWidth: .infinity)
			}
			.buttonStyle(.borderedProminent)
			.tint(.accentFill)
			.controlSize(.large)
		case .done, .alreadyCurrent:
			Button {
				dismiss()
			} label: {
				Text("Done", comment: "Button that closes the firmware update screen after a successful update")
					.frame(maxWidth: .infinity)
			}
			.buttonStyle(.borderedProminent)
			.tint(.accentFill)
			.controlSize(.large)
		default:
			EmptyView()
		}
	}

	// MARK: - Radio

	private func start() {
		attempt = FirmwareFlashAttempt(radio: radio, method: .bluetoothBootloader)
		Task {
			var radioIdentifier: UUID?
			if model.resumePoint == .start, let connection = accessoryManager.activeConnection?.connection as? BLEConnection {
				radioIdentifier = await connection.peripheral.identifier
			}
			// Claim the radio: it leaves the app for its bootloader, and the Firmware screen must
			// keep this sheet up through the disconnect.
			accessoryManager.otaInProgress = true
			accessoryManager.shouldAutomaticallyConnectToPreferredPeripheralAfterError = false
			accessoryManager.stopDiscovery()
			model.run(radioIdentifier: radioIdentifier) {
				try? await accessoryManager.disconnect()
			}
		}
	}

	/// Gives the radio back to the app: discovery and auto-connect pick it up once it runs its
	/// firmware again.
	private func restoreDiscovery() {
		Logger.services.info("BLE bootloader: restoring discovery")
		accessoryManager.otaInProgress = false
		accessoryManager.userRequestedConnectionCancellation = false
		accessoryManager.shouldAutomaticallyConnectToPreferredPeripheralAfterError = true
		accessoryManager.startDiscovery()
	}
}
