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

	/// The loader's name in a current-format broadcast, such as "Meshtastic_a1b2".
	static func loaderName(in message: String) -> String? {
		let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
		guard trimmed.range(of: #"^Meshtastic_[0-9A-Fa-f]{4}\s"#, options: .regularExpression) != nil else { return nil }
		return trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init)
	}

	/// The name a radio's loader broadcasts: "Meshtastic_" and the last two bytes of its MAC
	/// address, which are also the low 16 bits of its node number.
	static func loaderName(forNodeNum nodeNum: Int64) -> String {
		String(format: "Meshtastic_%04x", Int(nodeNum & 0xFFFF))
	}

	/// Whether a broadcast is from the radio being updated: sent from its own address, or
	/// naming its loader. A broadcast with no name, from another address, could be any radio.
	static func isFromRadio<Host: Equatable>(_ message: String, sender: Host, radioHost: Host, loaderName: String?) -> Bool {
		guard matches(message) else { return false }
		if sender == radioHost { return true }
		guard let loaderName, let heard = self.loaderName(in: message) else { return false }
		return heard.caseInsensitiveCompare(loaderName) == .orderedSame
	}
}

/// Connecting to the loader failed, after this many tries.
struct WifiOTAConnectFailure: Error {
	let error: Error
	let attempts: Int
}
