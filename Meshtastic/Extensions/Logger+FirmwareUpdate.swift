//
//  Logger+FirmwareUpdate.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import DatadogLogs
import DatadogRUM
import Foundation

/// How the firmware reached the radio. The web flasher reports `esptool` and `uf2`; these are
/// the app's own paths, reported under the same `method` attribute.
enum FirmwareFlashMethod: String {
	case esp32Bluetooth = "esp32-ble"
	case esp32WiFi = "esp32-wifi"
	case nordicDFU = "nrf-dfu"
	case uf2
	case bootloader = "nrf-bootloader"
	case bluetoothBootloader = "nrf-ble-bootloader"
	case factoryErase = "nrf-factory-erase"
}

/// Why the USB bootloader or factory erase screen refused a drive before writing anything.
enum UF2DriveRefusal: String {
	case driveNotOpened = "DriveNotOpened"
	case noInfoFile = "NoInfoFile"
	case noBoardID = "NoBoardID"
	case noBootloaderForBoard = "NoBootloaderForBoard"
	case unsupportedSoftDevice = "UnsupportedSoftDevice"
	case noEraseImage = "NoEraseImage"
	case drivePickFailed = "DrivePickFailed"

	/// A Board-ID cut down to what real ones are made of: at most 48 letters, digits,
	/// spaces, dots, dashes and underscores. Anything else becomes "?".
	static func reportable(boardID: String) -> String {
		let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .-_")
		return String(boardID.prefix(48).map { allowed.contains($0) ? $0 : "?" })
	}
}

/// Where the firmware being installed came from, as the web flasher names it.
enum FirmwareFlashChannel: String {
	case stable, alpha, nightly, local, unknown
}

/// One firmware update attempt, reported to Datadog with the web flasher's events and
/// attribute names so the two can be counted with the same query:
///
/// - `flash_start` when the update starts,
/// - `flash_success` and `firmware_flash`, plus a "Firmware flash completed" log, when it
///   finishes,
/// - `flash_error`, plus a "Firmware flash failed" log, when it fails or is cancelled.
///   `error_kind` is `user_cancelled`, `flash_failed` or `not_needed`, so cancels and
///   updates that turned out to be unnecessary can be left out of failure rates.
///
/// Only the first outcome counts; a retry is a new attempt.
@MainActor
final class FirmwareFlashAttempt {

	private let attributes: [String: any Encodable]
	private(set) var isFinished = false

	/// `details` carries what only the method knows: the bootloader and factory erase
	/// screens report the board the drive named, the file written, and the bootloader
	/// going on.
	init(radio: FirmwareUpdateRadio?, method: FirmwareFlashMethod, details: [String: String] = [:]) {
		var attributes: [String: any Encodable] = [
			"method": method.rawValue,
			"clean_install": false,
			"firmware_channel": (radio?.firmwareChannel ?? .unknown).rawValue
		]
		if let hardware = radio?.hardware {
			attributes["hw_model"] = hardware.hwModel
			attributes["hw_model_slug"] = hardware.hwModelSlug
			attributes["platformio_target"] = hardware.platformioTarget
			attributes["architecture"] = hardware.architecture
			attributes["support_level"] = hardware.supportLevel
		}
		// The flasher reports the release id, which starts with a "v".
		if let version = radio?.firmwareBuild ?? radio?.firmwareVersion {
			attributes["firmware_version"] = version.hasPrefix("v") ? version : "v\(version)"
		}
		for (key, value) in details {
			attributes[key] = value
		}
		self.attributes = attributes
		RUMMonitor.shared().addAction(type: .custom, name: "flash_start", attributes: attributes)
	}

	/// The update finished. `confirmedByRadio` is false when the app only wrote a file to the
	/// radio's USB drive and can't see whether the radio took it. That case is reported as
	/// `download`, the value the web flasher uses for its UF2 handoff.
	func succeeded(confirmedByRadio: Bool = true) {
		guard !isFinished else { return }
		isFinished = true
		var success = attributes
		success["outcome_source"] = confirmedByRadio ? "device" : "download"
		RUMMonitor.shared().addAction(type: .custom, name: "flash_success", attributes: success)
		RUMMonitor.shared().addAction(type: .custom, name: "firmware_flash", attributes: attributes)
		var log = attributes
		log["event_type"] = "firmware_flash"
		Self.logger.info("Firmware flash completed", attributes: log)
	}

	/// The screen refused before anything started, such as a drive whose board has no
	/// bootloader. Reported as an attempt that failed at once, so every start still has
	/// one outcome. `reason` is the error class, a fixed name with nothing from the drive's path.
	/// `manifestSource` is the source of the manifest that refused, for a refusal that
	/// looked one up.
	static func refused(
		radio: FirmwareUpdateRadio?,
		method: FirmwareFlashMethod,
		reason: UF2DriveRefusal,
		manifestSource: MaintenanceUf2ManifestStore.Source? = nil,
		details: [String: String] = [:]
	) {
		var details = details
		if let manifestSource {
			details["manifest_source"] = manifestSource.rawValue
		}
		// A refused drive can be any folder, so its Board-ID is whatever that folder's
		// file says.
		if let boardID = details["board_id"] {
			details["board_id"] = UF2DriveRefusal.reportable(boardID: boardID)
		}
		FirmwareFlashAttempt(radio: radio, method: method, details: details)
			.failed(errorClass: reason.rawValue, message: "nothing written", percentDone: 0)
	}

	/// The update failed. `message` is what the screen showed; it must not carry file paths.
	func failed(errorClass: String, message: String, percentDone: Double) {
		finish(kind: "flash_failed", errorClass: errorClass, message: message, percentDone: percentDone)
	}

	/// The user stopped the update or closed the screen while it was running.
	func cancelled(percentDone: Double) {
		finish(kind: "user_cancelled", errorClass: "Cancelled", message: "", percentDone: percentDone)
	}

	/// Nothing needed writing: the radio already had what the update would install.
	func notNeeded(reason: String) {
		finish(kind: "not_needed", errorClass: "NotNeeded", message: reason, percentDone: 0)
	}

	private func finish(kind: String, errorClass: String, message: String, percentDone: Double) {
		guard !isFinished else { return }
		isFinished = true
		var failure = attributes
		failure["error_kind"] = kind
		failure["error_class"] = errorClass
		failure["error_message"] = String(message.prefix(200))
		failure["flash_percent_done"] = Int((min(max(percentDone, 0), 1) * 100).rounded())
		RUMMonitor.shared().addAction(type: .custom, name: "flash_error", attributes: failure)
		failure["event_type"] = "flash_error"
		Self.logger.warn("Firmware flash failed", attributes: failure)
	}

	/// A class for an error that says what failed without its message, which can carry a
	/// file path.
	nonisolated static func errorClass(of error: Error) -> String {
		let nsError = error as NSError
		let errorClass = "\(String(describing: type(of: error))) \(nsError.domain) \(nsError.code)"
		// The underlying error often says why, as with a failed file write. Its domain and
		// code carry no path.
		guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError else { return errorClass }
		return "\(errorClass) (\(underlying.domain) \(underlying.code))"
	}

	/// A message that can be reported for an error. A Foundation file error names the file
	/// it could not read, so it is reported by its class alone.
	nonisolated static func reportableMessage(of error: Error) -> String {
		(error as NSError).domain == NSCocoaErrorDomain ? "" : error.localizedDescription
	}

	private static let logger = DatadogLogs.Logger.create(
		with: DatadogLogs.Logger.Configuration(name: "firmware-flash", remoteLogThreshold: .info)
	)
}
