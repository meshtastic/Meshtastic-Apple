import Foundation
import UIKit
import Network
import CryptoKit
import Combine
import OSLog
import os

@MainActor
class ESP32WifiOTAViewModel: ObservableObject {
	
	// MARK: - Published State
	@Published var statusMessage: String = "Idle"
	@Published var progress: Double = 0.0
	@Published var errorMessage: String?
	@Published var otaState: LocalOTAStatusCode = .idle
	
	// MARK: - Constants
	private let port: NWEndpoint.Port = 3232
	private let chunkSize = 1024
	
	private let connectionTimeout: TimeInterval = 60.0
	private let packetTimeout: TimeInterval = 10.0
	private let finalVerifyTimeout: TimeInterval = 30.0
	
	// MARK: - Public Interface
	
	/// What the radio said about the update it was asked to start. A refusal arrives while
	/// the app is still waiting for the device to come up in update mode, and it is a far
	/// better error than the timeout that would otherwise be reported.
	@Published private(set) var deviceRefusal: String?

	/// The last thing the radio said about this update, recognized or not. A message we
	/// cannot classify does not end the update, but if the update then fails anyway the
	/// radio's own words are a better error than the timeout.
	private var lastDeviceNotice: String?

	func retry() {
		self.progress = 0
		self.statusMessage = "Idle"
		self.errorMessage = nil
		self.deviceRefusal = nil
		self.lastDeviceNotice = nil
		self.lastReportableMessage = nil
		self.otaState = .idle
	}

	/// End the update before any bytes are sent, and say why. The sheet shows
	/// `statusMessage`, so the reason has to land there and not only in the log.
	/// What kind of error ended the last attempt, for the update report.
	private(set) var lastErrorClass: String?

	/// What the update report may say about the last error. The screen can show
	/// `error.localizedDescription`, but a file error's description names the file,
	/// which the report must not carry.
	private(set) var lastReportableMessage: String?

	func reportFailure(_ message: String) {
		lastErrorClass = "SetupFailed"
		errorMessage = message
		statusMessage = message
		lastReportableMessage = message
		otaState = .error
	}

	func handleDeviceNotice(_ message: String) {
		guard otaState != .completed, otaState != .error else { return }
		lastDeviceNotice = message
		switch OTARefusal.classify(message) {
		case .refused(let explanation):
			statusMessage = explanation
			errorMessage = explanation
			deviceRefusal = explanation
			lastReportableMessage = explanation
			otaState = .error
		case .progress(let text):
			statusMessage = text
		case nil:
			// Not a sentence we know. Show it, but leave the update running: it may be
			// unrelated, and firmware wording changes.
			statusMessage = message
		}
	}
	
	func startUpdate(host: String? = nil, firmwareUrl: URL, password: String? = nil) async {
		guard otaState == .idle || otaState == .error else { return }

		// A hostname here would be resolved again. Every node answers Meshtastic.local,
		// and the loader does not answer mDNS, so only an IPv4 literal is dialed.
		if let manualHost = host,
		   !manualHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
		   WifiOTAHandoffAddress.ipv4Literal(manualHost) == nil {
			Logger.services.error("[ESP OTA] \(OTAError.missingIPv4Address, privacy: .public)")
			reportFailure(OTAError.missingIPv4Address)
			return
		}
		
		progress = 0.0
		errorMessage = nil
		deviceRefusal = nil
		lastDeviceNotice = nil
		lastReportableMessage = nil
		statusMessage = "Starting..."
		otaState = .waitingForConnection
		
		do {
			let (firmwareData, fileHash) = try await Task.detached(priority: .userInitiated) {
				let data = try Data(contentsOf: firmwareUrl, options: .mappedIfSafe)
				let digest = SHA256.hash(data: data)
				let hash = digest.map { String(format: "%02hhx", $0) }.joined()
				return (data, hash)
			}.value
			
			let targetEndpoint: NWEndpoint
			
			// 1. Discovery / Connection Phase
			if let manualHost = WifiOTAHandoffAddress.ipv4Literal(host) {
				// The address was taken from the live socket before the reboot. Dial it as written.
				Logger.services.info("[ESP OTA] Using manual host: \(manualHost, privacy: .private)")
				targetEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(manualHost), port: port)
				
				statusMessage = "Waiting for device..."
				try await waitForManualHostReboot(endpoint: targetEndpoint)
			} else {
				statusMessage = "Scanning for device..."
				Logger.services.info("[ESP OTA] Listening for UDP broadcast...")
				targetEndpoint = try await discoverDevice()
			}
			
			// 2. Upload Phase
			statusMessage = "Device ready. Negotiating..."
			Logger.services.info("[ESP OTA] Device Ready at \(String(describing: targetEndpoint)). Starting Protocol.")
			
			try await connectAndUpload(endpoint: targetEndpoint, data: firmwareData, fileHash: fileHash)
			
			// 3. Success
			// Explicitly force progress to 1.0 to ensure Checkmark appears
			progress = 1.0
			statusMessage = "Success!"
			otaState = .completed
			Logger.services.info("[ESP OTA] Update Complete")
			
		} catch {
			lastErrorClass = deviceRefusal != nil ? "DeviceRefusal" : FirmwareFlashAttempt.errorClass(of: error)
			// The radio's own reason beats the timeout, which is only ever the symptom of it.
			let reason = deviceRefusal ?? lastDeviceNotice ?? error.localizedDescription
			Logger.services.error("[ESP OTA] Error: \(reason, privacy: .public)")
			errorMessage = reason
			lastReportableMessage = deviceRefusal ?? lastDeviceNotice ?? FirmwareFlashAttempt.reportableMessage(of: error)
			statusMessage = deviceRefusal ?? "Failed"
			otaState = .error
		}
	}
	
	// MARK: - TCP Protocol Logic
	
	private func connectAndUpload(endpoint: NWEndpoint, data: Data, fileHash: String) async throws {
		let connection = NWConnection(to: endpoint, using: .tcp)
		let reader = AsyncLineReader(connection: connection)
		
		// 1. Establish TCP Connection
		connection.start(queue: .global())
		try await waitForConnectionReady(connection)
		
		// 2. Prepare Command
		let command = "OTA \(data.count) \(fileHash)\n"
		
		Logger.services.info("[ESP OTA] Sending Command: \(command)")
		
		// 3. Send Command
		guard let commandData = command.data(using: .utf8) else { throw OTAError.connectionFailed }
		try await connection.sendAsync(data: commandData)
		self.otaState = .preparing
		
		// 4. Handshake (Wait for "OK" or "ERASING")
		var handshakeComplete = false
		while !handshakeComplete {
			let response: String
			do {
				// Timeout logic relies on the Reader unblocking immediately on cancel
				response = try await withTimeout(seconds: 30.0) {
					try await reader.readLine()
				}
			} catch {
				Logger.services.error("[ESP OTA] Handshake Timeout. Cancelling connection.")
				connection.cancel()
				throw error
			}
			
			let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
			
			if trimmed == "OK" {
				handshakeComplete = true
			} else if trimmed == "ERASING" {
				await updateUI { self.statusMessage = "Erasing partition..." }
			} else if trimmed.isEmpty {
				continue
			} else {
				connection.cancel()
				throw OTAError.unexpectedResponse(trimmed)
			}
		}
		
		// 5. Parallel Upload & Verification
		await updateUI {
			self.otaState = .transferring
			self.statusMessage = "Uploading firmware..."
		}
		
		let isUploading = OSAllocatedUnfairLock(initialState: true)
		
		try await withThrowingTaskGroup(of: Void.self) { group in
			
			// TASK A: Writer (Sends Data)
			group.addTask {
				var offset = 0
				let totalSize = data.count
				
				while offset < totalSize {
					try Task.checkCancellation()
					
					let endIndex = min(offset + self.chunkSize, totalSize)
					let chunk = data[offset..<endIndex]
					
					try await connection.sendAsync(data: chunk)
					
					offset += chunk.count
					
					// Update UI periodically to avoid flooding main thread
					if offset % (self.chunkSize * 10) == 0 {
						let percent = Double(offset) / Double(totalSize)
						await self.updateUI { self.progress = percent }
					}
				}
				
				// MARK: - FIX: Force 100% on upload completion
				// Because of the modulo operator above, the loop often ends at 99.xxx%.
				// We force it to 1.0 here so the user sees "100%" while waiting for verification.
				await self.updateUI { self.progress = 1.0 }
				
				isUploading.withLock { $0 = false }
				Logger.services.info("[ESP OTA] Writer Task: All data sent.")
			}
			
			// TASK B: Reader (Processes ACKs and OK)
			group.addTask {
				var finished = false
				while !finished {
					try Task.checkCancellation()
					
					let currentPhaseIsUploading = isUploading.withLock { $0 }
					let timeoutDuration = currentPhaseIsUploading ? self.packetTimeout : self.finalVerifyTimeout
					
					if !currentPhaseIsUploading {
						 await self.updateUI { self.statusMessage = "Verifying..." }
					}

					let line: String
					do {
						 line = try await self.withTimeout(seconds: timeoutDuration) {
							try await reader.readLine()
						}
					} catch {
						Logger.services.error("[ESP OTA] Read Timeout. Cancelling connection.")
						connection.cancel()
						throw OTAError.timeout
					}
					
					let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
					
					if trimmed == "OK" {
						finished = true
					} else if trimmed == "ACK" {
						continue
					} else if trimmed.isEmpty {
						continue
					} else {
						connection.cancel()
						throw OTAError.unexpectedResponse(trimmed)
					}
				}
			}
			
			try await group.waitForAll()
		}
		
		connection.cancel()
	}
	
	// MARK: - Helpers
	
	private func waitForManualHostReboot(endpoint: NWEndpoint) async throws {
		let deadline = Date().addingTimeInterval(connectionTimeout)
		while Date() < deadline {
			try Task.checkCancellation()
			if await probeTcpConnection(endpoint: endpoint) { return }
			try await Task.sleep(for: .seconds(1))
		}
		throw OTAError.timeout
	}
	
	private func probeTcpConnection(endpoint: NWEndpoint) async -> Bool {
		let connection = NWConnection(to: endpoint, using: .tcp)
		return await withCheckedContinuation { continuation in
			var hasResumed = false
			connection.stateUpdateHandler = { state in
				if hasResumed { return }
				switch state {
				case .ready:
					hasResumed = true
					connection.cancel()
					continuation.resume(returning: true)
				case .failed, .waiting:
					hasResumed = true
					connection.cancel()
					continuation.resume(returning: false)
				default: break
				}
			}
			connection.start(queue: .global())
		}
	}
	
	private func discoverDevice() async throws -> NWEndpoint {
		let parameters = NWParameters.udp
		parameters.allowLocalEndpointReuse = true
		let listener = try NWListener(using: parameters, on: port)
		
		return try await withCheckedThrowingContinuation { continuation in
			let hasResumed = OSAllocatedUnfairLock(initialState: false)
			listener.newConnectionHandler = { newConnection in
				newConnection.start(queue: .global())
				newConnection.receiveMessage { data, _, _, _ in
					if let data = data, let message = String(data: data, encoding: .utf8) {
						if message.hasPrefix("MeshtasticOTA") {
							hasResumed.withLock { resumed in
								if !resumed {
									resumed = true
									let endpoint = newConnection.endpoint
									continuation.resume(returning: endpoint)
									listener.cancel()
								}
							}
						}
					}
					newConnection.cancel()
				}
			}
			listener.start(queue: .global())
			Task {
				try await Task.sleep(for: .seconds(connectionTimeout))
				hasResumed.withLock { resumed in
					if !resumed {
						resumed = true
						listener.cancel()
						continuation.resume(throwing: OTAError.timeout)
					}
				}
			}
		}
	}
	
	private func updateUI(_ block: @MainActor @Sendable () -> Void) async {
		await MainActor.run { block() }
	}
	
	nonisolated private func waitForConnectionReady(_ connection: NWConnection) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			var didResume = false
			connection.stateUpdateHandler = { state in
				if didResume { return }
				switch state {
				case .ready:
					didResume = true
					continuation.resume()
				case .failed(let err):
					didResume = true
					continuation.resume(throwing: err)
				case .cancelled:
					didResume = true
					continuation.resume(throwing: CancellationError())
				default: break
				}
			}
		}
	}
	
	nonisolated private func withTimeout<T: Sendable>(seconds: TimeInterval, operation: @escaping @Sendable () async throws -> T) async throws -> T {
		return try await withThrowingTaskGroup(of: T.self) { group in
			group.addTask { return try await operation() }
			group.addTask {
				try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
				throw OTAError.timeout
			}
			guard let result = try await group.next() else { throw OTAError.timeout }
			group.cancelAll()
			return result
		}
	}
}

// MARK: - Async Buffered Reader (Corrected for Deadlocks)
actor AsyncLineReader {
	private let connection: NWConnection
	private var buffer = Data()
	
	init(connection: NWConnection) {
		self.connection = connection
	}
	
	func readLine() async throws -> String {
		while true {
			try Task.checkCancellation()
			if let range = buffer.range(of: Data([0x0A])) { // \n
				let lineData = buffer.subdata(in: 0..<range.lowerBound)
				buffer.removeSubrange(0..<range.upperBound)
				return String(data: lineData, encoding: .utf8) ?? ""
			}
			let incoming = try await receiveNextChunk()
			buffer.append(incoming)
		}
	}
	
	private func receiveNextChunk() async throws -> Data {
		// We use a Lock to hold the continuation so the cancellation handler
		// can force-resume it if the network stack hangs.
		let lock = OSAllocatedUnfairLock<CheckedContinuation<Data, Error>?>(initialState: nil)
		
		return try await withTaskCancellationHandler {
			return try await withCheckedThrowingContinuation { continuation in
				lock.withLock { $0 = continuation }
				
				// MARK: - FIX for Deadlock
				// If `onCancel` ran before we set the lock (race condition), `Task.isCancelled`
				// will be true here. We must abort immediately.
				if Task.isCancelled {
					lock.withLock { state in
						guard let cont = state else { return }
						state = nil
						cont.resume(throwing: CancellationError())
					}
					return
				}
				
				connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, error in
					lock.withLock { state in
						guard let cont = state else { return } // Already cancelled/resumed
						state = nil
						
						if let error = error {
							cont.resume(throwing: error)
						} else if let data = data {
							cont.resume(returning: data)
						} else {
							cont.resume(throwing: OTAError.connectionFailed)
						}
					}
				}
			}
		} onCancel: {
			connection.cancel()
			
			// Force resume the continuation to unblock 'await'
			lock.withLock { state in
				guard let cont = state else { return }
				state = nil
				cont.resume(throwing: CancellationError())
			}
		}
	}
}

/// Which address to dial on port 3232 after the radio reboots into the loader.
///
/// An IPv4 literal is used as given (the debug Device IP field). Otherwise the
/// address is the peer of the socket that is already connected. A hostname is
/// never returned: looking up Meshtastic.local again can reach a different radio,
/// and the loader does not answer that name.
enum WifiOTAHandoffAddress {
	static func resolve(providedHost: String?, connectedPeerIPv4: String?) -> String? {
		if let literal = ipv4Literal(providedHost) {
			return literal
		}
		return ipv4Literal(connectedPeerIPv4)
	}

	static func ipv4Literal(_ host: String?) -> String? {
		guard let host else { return nil }
		let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty, Network.IPv4Address(trimmed) != nil else { return nil }
		return trimmed
	}
}

// MARK: - Extensions & Errors
enum OTAError: Error, LocalizedError {
	/// Shown when the handoff has no IPv4 address to dial. Not a hostname fallback.
	static let missingIPv4Address = "This connection has no IPv4 address. Wi-Fi update dials that address after the radio reboots, so the update was not started."

	case connectionFailed
	case unexpectedResponse(String)
	case discoveryFailed
	case timeout
	case notAnIPv4Address
	
	var errorDescription: String? {
		switch self {
		case .timeout: return "Device stopped responding."
		case .connectionFailed: return "Failed to establish connection."
		case .discoveryFailed: return "Could not discover ESP32."
		case .unexpectedResponse(let r): return "Error from device: \(r)"
		case .notAnIPv4Address: return Self.missingIPv4Address
		}
	}
}

extension NWConnection {
	func sendAsync(data: Data) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			send(content: data, completion: .contentProcessed { error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume()
				}
			})
		}
	}
}
