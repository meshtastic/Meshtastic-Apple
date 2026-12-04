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
	
	/// - Parameter loaderName: The name the radio's OTA loader broadcasts, "Meshtastic_" and
	///   four hex digits of its MAC address. A broadcast from a different address than `host`
	///   is only trusted when it carries this name, so another radio updating on the same
	///   network can't receive this radio's firmware.
	func startUpdate(host: String? = nil, firmwareUrl: URL, password: String? = nil, loaderName: String? = nil) async {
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
		var connectAttempts = 1
		
		do {
			let (firmwareData, fileHash) = try await Task.detached(priority: .userInitiated) {
				let data = try Data(contentsOf: firmwareUrl, options: .mappedIfSafe)
				let digest = SHA256.hash(data: data)
				let hash = digest.map { String(format: "%02hhx", $0) }.joined()
				return (data, hash)
			}.value
			
			let loaderEndpoint: NWEndpoint
			
			// 1. Discovery / Connection Phase
			if let manualHost = WifiOTAHandoffAddress.ipv4Literal(host) {
				// The address was taken from the live socket before the reboot. Dial it as written.
				Logger.services.info("[ESP OTA] Using manual host: \(manualHost, privacy: .private)")
				let handoffEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(manualHost), port: port)
				
				statusMessage = "Waiting for device..."
				loaderEndpoint = try await findLoader(handoff: handoffEndpoint, loaderName: loaderName)
			} else {
				statusMessage = "Scanning for device..."
				Logger.services.info("[ESP OTA] Listening for UDP broadcast...")
				loaderEndpoint = try await discoverDevice(within: connectionTimeout) { _, _ in true }
			}
			
			// 2. Upload Phase
			statusMessage = "Device ready. Negotiating..."
			Logger.services.info("[ESP OTA] Device Ready at \(String(describing: loaderEndpoint)). Starting Protocol.")
			
			do {
				try await connectAndUpload(endpoint: loaderEndpoint, data: firmwareData, fileHash: fileHash)
			} catch let failure as WifiOTAConnectFailure {
				connectAttempts = failure.attempts
				throw failure.error
			}
			
			// 3. Success
			// Explicitly force progress to 1.0 to ensure Checkmark appears
			progress = 1.0
			statusMessage = "Success!"
			otaState = .completed
			Logger.services.info("[ESP OTA] Update Complete")
			
		} catch {
			lastErrorClass = deviceRefusal != nil ? "DeviceRefusal" : FirmwareFlashAttempt.errorClass(of: error)
			// The radio's own reason beats the timeout, which is only ever the symptom of it.
			let shown = deviceRefusal ?? lastDeviceNotice ?? error.localizedDescription
			let reason = connectAttempts > 1
				? String(localized: "\(shown) (after \(connectAttempts) tries)", comment: "Firmware update error after several tries; the error, then the number of tries")
				: shown
			Logger.services.error("[ESP OTA] Error: \(reason, privacy: .public)")
			errorMessage = reason
			// The report reads the same in every language.
			let reportable = deviceRefusal ?? lastDeviceNotice ?? FirmwareFlashAttempt.reportableMessage(of: error)
			lastReportableMessage = connectAttempts > 1 ? "\(reportable) (after \(connectAttempts) tries)" : reportable
			statusMessage = deviceRefusal ?? "Failed"
			otaState = .error
		}
	}
	
	// MARK: - TCP Protocol Logic
	
	/// Opens the TCP connection to the loader, trying again when it is refused, unreachable or
	/// slow. The loader can still be starting its listener when the address first answers.
	private func openConnection(to endpoint: NWEndpoint) async throws -> NWConnection {
		var attempt = 1
		while true {
			try Task.checkCancellation()
			if attempt > 1 {
				statusMessage = String(
					localized: "Connecting (attempt \(attempt) of \(WifiOTATimings.connectAttempts))…",
					comment: "Firmware update status while looking for the radio again; the attempt number, then the number of attempts"
				)
			}
			let connection = NWConnection(to: endpoint, using: .tcp)
			do {
				try await Self.waitForConnectionReady(connection, timeout: WifiOTATimings.connectTimeout)
				return connection
			} catch {
				connection.cancel()
				guard WifiOTARetry.shouldRetry(after: error, attempt: attempt) else {
					throw WifiOTAConnectFailure(error: error, attempts: attempt)
				}
				Logger.services.warning("[ESP OTA] Connection try \(attempt) of \(WifiOTATimings.connectAttempts) failed: \(error.localizedDescription, privacy: .public)")
				do {
					try await Task.sleep(for: WifiOTATimings.retryDelay)
				} catch {
					throw WifiOTAConnectFailure(error: error, attempts: attempt)
				}
				attempt += 1
			}
		}
	}

	private func connectAndUpload(endpoint: NWEndpoint, data: Data, fileHash: String) async throws {
		// 1. Establish TCP Connection
		let connection = try await openConnection(to: endpoint)
		let reader = AsyncLineReader(connection: connection)
		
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
	
	/// Waits for the loader to answer at the address the radio had before the reboot, and at the
	/// same time listens for the loader's broadcast. The broadcast wins if it comes first, which
	/// covers a router that hands the radio a new address when it restarts. A broadcast from a
	/// different address only counts when it names this radio's loader.
	private func findLoader(handoff endpoint: NWEndpoint, loaderName: String?) async throws -> NWEndpoint {
		guard case .hostPort(let handoffHost, _) = endpoint else {
			try await waitForManualHostReboot(endpoint: endpoint)
			return endpoint
		}
		return try await withThrowingTaskGroup(of: NWEndpoint?.self) { group in
			group.addTask {
				try await self.waitForManualHostReboot(endpoint: endpoint)
				return endpoint
			}
			group.addTask {
				// A listener that can't start, or hears nothing, leaves the address to answer.
				try? await self.discoverDevice(within: self.connectionTimeout) { sender, message in
					WifiOTABeacon.isFromRadio(message, sender: sender, radioHost: handoffHost, loaderName: loaderName)
				}
			}
			defer { group.cancelAll() }
			while let found = try await group.next() {
				if let found {
					if found != endpoint {
						Logger.services.info("[ESP OTA] The loader announced a different address than the radio had")
					}
					return found
				}
			}
			throw OTAError.timeout
		}
	}

	private func waitForManualHostReboot(endpoint: NWEndpoint) async throws {
		let deadline = Date().addingTimeInterval(connectionTimeout)
		while Date() < deadline {
			try Task.checkCancellation()
			if await probeTcpConnection(endpoint: endpoint) { return }
			try await Task.sleep(for: .seconds(1))
		}
		throw OTAError.timeout
	}
	
	/// Whether the loader accepts a connection yet. Bounded, so a connection that never leaves
	/// preparing can't stall the wait.
	private func probeTcpConnection(endpoint: NWEndpoint) async -> Bool {
		let connection = NWConnection(to: endpoint, using: .tcp)
		defer { connection.cancel() }
		do {
			try await Self.waitForConnectionReady(connection, timeout: WifiOTATimings.probeTimeout)
			return true
		} catch {
			return false
		}
	}
	
	/// Listens for the loader's UDP broadcast and returns the loader's address on the update port.
	/// Ends when the time is up or the task is cancelled.
	private func discoverDevice(
		within seconds: TimeInterval,
		accepting accept: @escaping @Sendable (NWEndpoint.Host, String) -> Bool
	) async throws -> NWEndpoint {
		let parameters = NWParameters.udp
		parameters.allowLocalEndpointReuse = true
		let listener = try NWListener(using: parameters, on: port)
		let updatePort = port
		let slot = OSAllocatedUnfairLock<CheckedContinuation<NWEndpoint, Error>?>(initialState: nil)
		let finish: @Sendable (Result<NWEndpoint, Error>) -> Void = { result in
			let continuation = slot.withLock { state -> CheckedContinuation<NWEndpoint, Error>? in
				defer { state = nil }
				return state
			}
			guard let continuation else { return }
			listener.cancel()
			continuation.resume(with: result)
		}

		return try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { continuation in
				slot.withLock { $0 = continuation }
				if Task.isCancelled {
					finish(.failure(CancellationError()))
					return
				}
				listener.newConnectionHandler = { newConnection in
					newConnection.start(queue: .global())
					newConnection.receiveMessage { data, _, _, _ in
						defer { newConnection.cancel() }
						guard let data, let message = String(data: data, encoding: .utf8),
							  WifiOTABeacon.matches(message) else { return }
						// The broadcast comes from an arbitrary port; the loader listens on the update port.
						guard case .hostPort(let host, _) = newConnection.endpoint, accept(host, message) else { return }
						finish(.success(.hostPort(host: host, port: updatePort)))
					}
				}
				listener.start(queue: .global())
				DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
					finish(.failure(OTAError.timeout))
				}
			}
		} onCancel: {
			finish(.failure(CancellationError()))
		}
	}
	
	private func updateUI(_ block: @MainActor @Sendable () -> Void) async {
		await MainActor.run { block() }
	}
	
	/// Starts `connection` and waits for it to become ready. Ends on failure, on the time limit, or when the
	/// task is cancelled, whatever the connection does. A connection the network stack keeps
	/// retrying reports `.waiting` with its reason, such as connection refused, and that reason
	/// is what a time-out reports.
	nonisolated static func waitForConnectionReady(_ connection: NWConnection, timeout: TimeInterval) async throws {
		let slot = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: nil)
		let lastWaitingError = OSAllocatedUnfairLock<NWError?>(initialState: nil)
		let finish: @Sendable (Result<Void, Error>) -> Void = { result in
			let continuation = slot.withLock { state -> CheckedContinuation<Void, Error>? in
				defer { state = nil }
				return state
			}
			continuation?.resume(with: result)
		}

		try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				slot.withLock { $0 = continuation }
				if Task.isCancelled {
					finish(.failure(CancellationError()))
					return
				}
				connection.stateUpdateHandler = { state in
					switch state {
					case .ready:
						finish(.success(()))
					case .failed(let error):
						finish(.failure(error))
					case .waiting(let error):
						lastWaitingError.withLock { $0 = error }
					case .cancelled:
						finish(.failure(lastWaitingError.withLock { $0 } ?? OTAError.timeout))
					default:
						break
					}
				}
				connection.start(queue: .global())
				DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
					finish(.failure(lastWaitingError.withLock { $0 } ?? OTAError.timeout))
				}
			}
		} onCancel: {
			finish(.failure(CancellationError()))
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
