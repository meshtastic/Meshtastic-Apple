//
//  WifiOTAPolicy.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import Foundation

/// How hard the app tries to reach an ESP32's OTA loader over Wi-Fi after the reboot command.
enum WifiOTATimings {
	/// Tries at opening the update connection once the loader answers.
	static let connectAttempts = 10
	static let connectTimeout: TimeInterval = 5
	static let retryDelay: Duration = .seconds(2)
	/// How long each check for the loader waits before trying again.
	static let probeTimeout: TimeInterval = 3
}

enum WifiOTARetry {
	/// Whether a failed connection to the loader is worth another try. A cancellation means
	/// the screen was closed.
	static func shouldRetry(after error: Error, attempt: Int) -> Bool {
		guard attempt < WifiOTATimings.connectAttempts else { return false }
		return !(error is CancellationError)
	}
}

/// The UDP broadcast an ESP32's OTA loader sends when it is ready for an update.
enum WifiOTABeacon {
	/// esp32-unified-ota sends "<name> <version>", where the name is "Meshtastic_" plus four hex
	/// digits of the radio's MAC address. Older loaders sent a message starting "MeshtasticOTA".
	static func matches(_ message: String) -> Bool {
		let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
		if trimmed.hasPrefix("MeshtasticOTA") { return true }
		return trimmed.range(of: #"^Meshtastic_[0-9A-Fa-f]{4}\s+\S{1,32}$"#, options: .regularExpression) != nil
	}
}

/// Connecting to the loader failed, after this many tries.
struct WifiOTAConnectFailure: Error {
	let error: Error
	let attempts: Int
}
