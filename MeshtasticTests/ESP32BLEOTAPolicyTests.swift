//
//  ESP32BLEOTAPolicyTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import Foundation
import Testing
@testable import Meshtastic

@Suite("ESP32 Bluetooth update retries")
struct ESP32BLEOTAPolicyTests {

	@Test("A scan or connection failure is tried again, up to the limit")
	func retriesUpToTheLimit() {
		let last = ESP32BLEOTATimings.connectAttempts
		#expect(ESP32BLEOTARetry.shouldRetry(after: BLEError.scanTimeout, attempt: 1))
		#expect(ESP32BLEOTARetry.shouldRetry(after: BLEError.connectTimeout, attempt: last - 1))
		#expect(!ESP32BLEOTARetry.shouldRetry(after: BLEError.scanTimeout, attempt: last))
	}

	@Test("Bluetooth being off, or the screen closing, ends the update at once")
	func stopsForPowerAndCancellation() {
		#expect(!ESP32BLEOTARetry.shouldRetry(after: BLEError.poweredOff, attempt: 1))
		#expect(!ESP32BLEOTARetry.shouldRetry(after: CancellationError(), attempt: 1))
	}

	@Test("Before any radio is reached a scan takes any radio in update mode; after, only that one")
	func scanBinding() {
		let reached = UUID()
		#expect(ESP32BLEOTARetry.accepts(identifier: UUID(), boundTo: nil))
		#expect(ESP32BLEOTARetry.accepts(identifier: reached, boundTo: reached))
		#expect(!ESP32BLEOTARetry.accepts(identifier: UUID(), boundTo: reached))
	}

	@Test("All the tries together give the radio a couple of minutes to come back")
	func totalBudget() {
		let perTry = ESP32BLEOTATimings.scanTimeout + ESP32BLEOTATimings.connectTimeout
		let total = Double(ESP32BLEOTATimings.connectAttempts) * perTry
		#expect(total >= 120)
		#expect(total <= 240)
	}
}
