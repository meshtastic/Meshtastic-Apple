//
//  Logger+FirmwareUpdate.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import DatadogRUM
import Foundation

/// How the radio's firmware was being written.
enum FirmwareUpdateMethod: String {
	case esp32Bluetooth = "esp32-ble"
	case esp32WiFi = "esp32-wifi"
	case nordicDFU = "nrf-dfu"
	case bootloader = "nrf-bootloader"
	case factoryErase = "nrf-factory-erase"
}

extension DatadogLogger {

	/// Reports a finished firmware update, so updates can be counted by method and radio.
	/// The radio's model and firmware come with every event as global attributes.
	func firmwareUpdateSucceeded(_ method: FirmwareUpdateMethod, target: String? = nil) {
		var attributes: [String: any Encodable] = ["method": method.rawValue, "outcome": "success"]
		attributes["target"] = target
		RUMMonitor.shared().addAction(type: .custom, name: "firmwareUpdate", attributes: attributes)
	}

	/// Reports a firmware update that ended in an error, as both a RUM error (for Error
	/// Tracking) and a `firmwareUpdate` action (so successes and failures count together).
	/// `reason` must not carry file paths or anything else private.
	func firmwareUpdateFailed(_ method: FirmwareUpdateMethod, reason: String, target: String? = nil) {
		var attributes: [String: any Encodable] = ["method": method.rawValue, "outcome": "failure", "reason": reason]
		attributes["target"] = target
		RUMMonitor.shared().addAction(type: .custom, name: "firmwareUpdate", attributes: attributes)
		RUMMonitor.shared().addError(
			message: "Firmware update failed (\(method.rawValue)): \(reason)",
			type: "FirmwareUpdateFailed",
			source: .source,
			attributes: attributes
		)
	}

	/// A reason for an error that can't carry a path: its domain and code, not its message.
	static func privateSafeReason(_ error: Error) -> String {
		let nsError = error as NSError
		return "\(nsError.domain) \(nsError.code)"
	}
}
