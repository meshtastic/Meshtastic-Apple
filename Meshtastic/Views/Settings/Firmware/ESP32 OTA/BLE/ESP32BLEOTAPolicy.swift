//
//  ESP32BLEOTAPolicy.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import Foundation

/// How long the app gives an ESP32 to come back in update mode after the reboot command.
///
/// The radio restarts into a separate OTA loader, and on some boards that takes well over the
/// 15 seconds a single scan used to wait. Not finding it again was the most common way these
/// updates failed, so the app now tries several times, about two to three minutes in all.
enum ESP32BLEOTATimings {
	/// Tries at finding and opening the update service, each a scan then a connection.
	static let connectAttempts = 6
	static let scanTimeout: TimeInterval = 15
	static let connectTimeout: TimeInterval = 10
	static let retryDelay: Duration = .seconds(2)
	/// How long to wait for the radio to confirm it is restarting into update mode. Firmware
	/// that predates the confirmation says nothing, so the wait ends and the update carries on.
	static let rebootConfirmation: Duration = .seconds(5)
}

enum ESP32BLEOTARetry {
	/// Whether a failed try at reaching the radio in update mode is worth another. Bluetooth
	/// being off won't change by waiting, and a cancellation means the screen was closed.
	static func shouldRetry(after error: Error, attempt: Int) -> Bool {
		guard attempt < ESP32BLEOTATimings.connectAttempts else { return false }
		if error is CancellationError { return false }
		if let bleError = error as? BLEError, bleError == .poweredOff { return false }
		return true
	}

	/// Whether a scan takes a device it found. Once a try has reached a radio's update service,
	/// later tries stay with that radio rather than another one nearby that is also updating.
	static func accepts(identifier: UUID, boundTo bound: UUID?) -> Bool {
		bound == nil || identifier == bound
	}
}
