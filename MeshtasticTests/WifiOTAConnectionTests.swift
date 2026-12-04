//
//  WifiOTAConnectionTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import Foundation
import Network
import os
import Testing
@testable import Meshtastic

@Suite("Wi-Fi OTA loader discovery")
struct WifiOTABeaconTests {

	@Test("The unified loader's broadcast is recognized")
	func unifiedLoaderBeacon() {
		#expect(WifiOTABeacon.matches("Meshtastic_a1B2 2.7.15"))
		#expect(WifiOTABeacon.matches("Meshtastic_00ff v1\n"))
	}

	@Test("The older loader's broadcast is still recognized")
	func legacyBeacon() {
		#expect(WifiOTABeacon.matches("MeshtasticOTA 192.168.1.20"))
	}

	@Test("Other traffic on the port is ignored")
	func otherMessages() {
		#expect(!WifiOTABeacon.matches("Meshtastic_12 2.7.15"))
		#expect(!WifiOTABeacon.matches("Meshtastic_zzzz 2.7.15"))
		#expect(!WifiOTABeacon.matches("Meshtastic_a1b2"))
		#expect(!WifiOTABeacon.matches("hello"))
		#expect(!WifiOTABeacon.matches(""))
	}

	@Test("The loader's name is the last two MAC bytes, the low 16 bits of the node number")
	func loaderNameFromNodeNum() {
		#expect(WifiOTABeacon.loaderName(forNodeNum: 0xAE02_4FD7) == "Meshtastic_4fd7")
		#expect(WifiOTABeacon.loaderName(forNodeNum: 0x1234_000A) == "Meshtastic_000a")
		#expect(WifiOTABeacon.loaderName(in: "Meshtastic_4FD7 2.7.15") == "Meshtastic_4FD7")
		#expect(WifiOTABeacon.loaderName(in: "MeshtasticOTA 2.7.15") == nil)
	}

	@Test("A broadcast from the radio's own address is trusted")
	func trustsOwnAddress() {
		#expect(WifiOTABeacon.isFromRadio("Meshtastic_0000 2.7.15", sender: "10.0.0.5", radioHost: "10.0.0.5", loaderName: "Meshtastic_4fd7"))
		#expect(WifiOTABeacon.isFromRadio("MeshtasticOTA", sender: "10.0.0.5", radioHost: "10.0.0.5", loaderName: nil))
	}

	@Test("A broadcast from another address is trusted only when it names this radio's loader")
	func otherAddressNeedsTheName() {
		#expect(WifiOTABeacon.isFromRadio("Meshtastic_4FD7 2.7.15", sender: "10.0.0.9", radioHost: "10.0.0.5", loaderName: "Meshtastic_4fd7"))
		#expect(!WifiOTABeacon.isFromRadio("Meshtastic_1234 2.7.15", sender: "10.0.0.9", radioHost: "10.0.0.5", loaderName: "Meshtastic_4fd7"))
		#expect(!WifiOTABeacon.isFromRadio("MeshtasticOTA", sender: "10.0.0.9", radioHost: "10.0.0.5", loaderName: "Meshtastic_4fd7"))
		#expect(!WifiOTABeacon.isFromRadio("Meshtastic_4fd7 2.7.15", sender: "10.0.0.9", radioHost: "10.0.0.5", loaderName: nil))
		#expect(!WifiOTABeacon.isFromRadio("hello", sender: "10.0.0.5", radioHost: "10.0.0.5", loaderName: nil))
	}

	@Test("A failed connection is tried again up to the limit, but not after the screen closes")
	func retries() {
		#expect(WifiOTARetry.shouldRetry(after: OTAError.timeout, attempt: 1))
		#expect(WifiOTARetry.shouldRetry(after: OTAError.timeout, attempt: WifiOTATimings.connectAttempts - 1))
		#expect(!WifiOTARetry.shouldRetry(after: OTAError.timeout, attempt: WifiOTATimings.connectAttempts))
		#expect(!WifiOTARetry.shouldRetry(after: CancellationError(), attempt: 1))
	}
}

@Suite("Wi-Fi OTA connection wait")
struct WifiOTAConnectionWaitTests {

	@Test("A connection to a listening port becomes ready")
	func readyWhenListening() async throws {
		let listener = try NWListener(using: .tcp, on: .any)
		defer { listener.cancel() }
		let port = try await Self.port(of: listener)

		let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
		defer { connection.cancel() }
		try await ESP32WifiOTAViewModel.waitForConnectionReady(connection, timeout: 5)
	}

	@Test("Nothing listening ends the wait with an error, within the time limit")
	func endsWhenNothingListens() async throws {
		// Port 1 on the loopback address: nothing listens there, so the connection is refused.
		let connection = NWConnection(host: "127.0.0.1", port: 1, using: .tcp)
		defer { connection.cancel() }
		let start = ContinuousClock.now
		await #expect(throws: (any Error).self) {
			try await ESP32WifiOTAViewModel.waitForConnectionReady(connection, timeout: 2)
		}
		#expect(ContinuousClock.now - start < .seconds(4))
	}

	@Test("Cancelling the task ends the wait at once")
	func endsOnCancel() async {
		// A documentation-range address: nothing answers, so only cancellation can end it early.
		let connection = NWConnection(host: "192.0.2.1", port: 3232, using: .tcp)
		defer { connection.cancel() }
		let start = ContinuousClock.now
		let wait = Task {
			try await ESP32WifiOTAViewModel.waitForConnectionReady(connection, timeout: 30)
		}
		try? await Task.sleep(for: .milliseconds(200))
		wait.cancel()
		_ = await wait.result
		#expect(ContinuousClock.now - start < .seconds(5))
	}

	private static func port(of listener: NWListener) async throws -> UInt16 {
		let gate = OSAllocatedUnfairLock(initialState: false)
		return try await withCheckedThrowingContinuation { continuation in
			let resumeOnce: (Result<UInt16, Error>) -> Void = { result in
				let first = gate.withLock { resumed -> Bool in
					defer { resumed = true }
					return !resumed
				}
				if first { continuation.resume(with: result) }
			}
			listener.stateUpdateHandler = { state in
				switch state {
				case .ready:
					resumeOnce(.success(listener.port?.rawValue ?? 0))
				case .failed(let error):
					resumeOnce(.failure(error))
				default:
					break
				}
			}
			listener.newConnectionHandler = { incoming in
				incoming.start(queue: .global())
			}
			listener.start(queue: .global())
		}
	}
}
