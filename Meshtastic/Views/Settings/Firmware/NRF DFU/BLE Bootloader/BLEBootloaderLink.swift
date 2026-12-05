//
//  BLEBootloaderLink.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import CoreBluetooth
import OSLog

/// The Bluetooth steps of the bootloader upgrade that NordicDFU doesn't do: sending the radio
/// into its bootloader, finding the bootloader, and reading what the bootloader says about
/// itself before anything is written. NordicDFU has no point between those steps where an app
/// can stop it, so the app does them itself and hands NordicDFU a bootloader it has checked.
///
/// Every wait has a time limit and ends when its task is cancelled. Each connection waits for
/// its own disconnect before the next step starts, so a late disconnect can't end a later wait.
@MainActor
final class BLEBootloaderLink: NSObject {

	enum LinkError: Error, LocalizedError {
		case bluetoothUnavailable
		case timeout
		case notFound
		case disconnected

		var errorDescription: String? {
			switch self {
			case .bluetoothUnavailable:
				return String(localized: "Bluetooth is not available.", comment: "OTA failed because Bluetooth is off or not permitted")
			case .timeout, .disconnected:
				return String(localized: "Lost the radio while checking its bootloader.", comment: "Bluetooth bootloader upgrade lost the connection while reading the bootloader")
			case .notFound:
				return String(localized: "The app couldn't find the radio's bootloader.", comment: "Bluetooth bootloader upgrade couldn't find the radio's bootloader")
			}
		}
	}

	/// A bootloader advertising its DFU service.
	struct Found: Equatable {
		let identifier: UUID
		let name: String?
		/// True when it advertises Secure DFU (FE59) and not Legacy DFU (1530).
		let isSecure: Bool
	}

	static let legacyDFUService = CBUUID(string: "00001530-1212-EFDE-1523-785FEABCD123")
	static let legacyControlPoint = CBUUID(string: "00001531-1212-EFDE-1523-785FEABCD123")
	static let secureDFUService = CBUUID(string: "FE59")
	static let deviceInformation = CBUUID(string: "180A")
	static let modelNumber = CBUUID(string: "2A24")
	static let firmwareRevision = CBUUID(string: "2A26")

	private var central: CBCentralManager!
	private var poweredOn: ((Result<Void, Error>) -> Void)?
	private var scanned: ((Found) -> Void)?
	private var connected: ((Result<Void, Error>) -> Void)?
	private var servicesFound: ((Result<Void, Error>) -> Void)?
	private var characteristicsFound: ((Result<Void, Error>) -> Void)?
	private var valueRead: ((Result<Data?, Error>) -> Void)?
	private var readingCharacteristic: CBUUID?
	private var notifySet: ((Result<Void, Error>) -> Void)?
	private var written: ((Result<Void, Error>) -> Void)?
	private var disconnected: [UUID: () -> Void] = [:]
	/// The peripheral the current step is connected or connecting to. Callbacks for any other
	/// peripheral are ignored.
	private var current: CBPeripheral?

	override init() {
		super.init()
		central = CBCentralManager(delegate: self, queue: nil)
	}

	// MARK: - Steps

	/// Asks the radio's firmware to restart into its bootloader with the Legacy DFU control
	/// point, as NordicDFU's own buttonless jump does. Best effort: the radio may already be in
	/// its bootloader, and it usually drops the link without answering. Only a cancellation
	/// is thrown.
	func triggerBootloader(on identifier: UUID) async throws {
		do {
			try await withConnection(to: identifier, timeout: 15) { peripheral in
				guard let controlPoint = try await self.legacyControlPoint(on: peripheral) else {
					Logger.services.warning("BLE bootloader: the radio has no Legacy DFU service; it may already be in its bootloader")
					return
				}
				try Task.checkCancellation()
				// Start DFU, application type: the firmware answers by restarting into its bootloader.
				// The restart can drop the link before the write response arrives, so a failed write
				// is logged, not thrown.
				do {
					try await self.write(Data([0x01, 0x04]), to: controlPoint, on: peripheral, timeout: 5)
					Logger.services.info("BLE bootloader: sent the restart into the bootloader")
				} catch is CancellationError {
					throw CancellationError()
				} catch {
					Logger.services.warning("BLE bootloader: the restart write wasn't confirmed: \(error.localizedDescription, privacy: .public)")
				}
			}
		} catch is CancellationError {
			throw CancellationError()
		} catch {
			Logger.services.warning("BLE bootloader: restart into the bootloader not confirmed (\(error.localizedDescription, privacy: .public)); it may already be there")
		}
	}

	/// Every bootloader seen advertising Legacy or Secure DFU within `timeout`, ending early when
	/// one of `preferred` shows up. Throws when Bluetooth is unavailable or the task is cancelled.
	func scanBootloaders(within timeout: TimeInterval, preferred: Set<UUID>) async throws -> [Found] {
		try await waitUntilPoweredOn()
		let seen = FoundList()
		defer {
			// Also on cancellation, or the scan would run on after a stop.
			scanned = nil
			if central.state == .poweredOn { central.stopScan() }
		}
		do {
			try await wait(timeout, register: { finish in
				self.scanned = { found in
					seen.add(found)
					if preferred.contains(found.identifier) { finish(.success(())) }
				}
				self.central.scanForPeripherals(withServices: [Self.legacyDFUService, Self.secureDFUService], options: nil)
			}, clear: {
				self.scanned = nil
			})
		} catch LinkError.timeout {
			// The window ended; whatever was seen is the answer.
		}
		return seen.items
	}

	/// Reads the bootloader's Device Information, then disconnects.
	func readIdentity(of identifier: UUID, connectTimeout: TimeInterval = 15) async throws -> BLEBootloaderIdentity {
		try await withConnection(to: identifier, timeout: connectTimeout) { peripheral in
			try await self.discoverServices([Self.deviceInformation], on: peripheral)
			guard let service = peripheral.services?.first(where: { $0.uuid == Self.deviceInformation }) else {
				return BLEBootloaderIdentity(model: nil, firmwareRevision: nil)
			}
			try await self.discoverCharacteristics([Self.modelNumber, Self.firmwareRevision], in: service, on: peripheral)
			let model = try await self.readString(Self.modelNumber, in: service, on: peripheral)
			let revision = try await self.readString(Self.firmwareRevision, in: service, on: peripheral)
			let identity = BLEBootloaderIdentity(model: model, firmwareRevision: revision)
			Logger.services.info("BLE bootloader: reports model \(identity.model ?? "none", privacy: .public), revision \(identity.firmwareRevision ?? "none", privacy: .public)")
			return identity
		}
	}

	/// Sends a refused bootloader back to its firmware with a Legacy DFU reset. Nothing was
	/// written, so the radio's firmware is intact. Best effort: a bootloader left waiting gives
	/// up on its own after a few minutes.
	/// Returns whether the reset went out.
	@discardableResult
	func resetBootloader(_ identifier: UUID, connectTimeout: TimeInterval = 10) async -> Bool {
		do {
			return try await withConnection(to: identifier, timeout: connectTimeout) { peripheral in
				guard let controlPoint = try await self.legacyControlPoint(on: peripheral) else { return false }
				do {
					// The bootloader often drops the link as it resets, which counts as the
					// write going through.
					try await self.write(Data([0x06]), to: controlPoint, on: peripheral, timeout: 2)
				} catch is CancellationError {
					throw CancellationError()
				} catch {
					Logger.services.warning("BLE bootloader: the reset write wasn't confirmed: \(error.localizedDescription, privacy: .public)")
					return false
				}
				Logger.services.info("BLE bootloader: sent the bootloader back to its firmware")
				return true
			}
		} catch {
			Logger.services.warning("BLE bootloader: couldn't reset the bootloader: \(error.localizedDescription, privacy: .public)")
			return false
		}
	}

	// MARK: - Connections

	/// Connects, runs `body`, and disconnects, waiting for the disconnect before returning.
	private func withConnection<T>(to identifier: UUID, timeout: TimeInterval, _ body: (CBPeripheral) async throws -> T) async throws -> T {
		try await waitUntilPoweredOn()
		let peripheral = try await connect(identifier, timeout: timeout)
		do {
			let result = try await body(peripheral)
			await disconnect(peripheral)
			return result
		} catch {
			await disconnect(peripheral)
			throw error
		}
	}

	private func legacyControlPoint(on peripheral: CBPeripheral) async throws -> CBCharacteristic? {
		try await discoverServices([Self.legacyDFUService], on: peripheral)
		guard let service = peripheral.services?.first(where: { $0.uuid == Self.legacyDFUService }) else { return nil }
		try await discoverCharacteristics([Self.legacyControlPoint], in: service, on: peripheral)
		guard let controlPoint = service.characteristics?.first(where: { $0.uuid == Self.legacyControlPoint }) else { return nil }
		try await setNotify(controlPoint, on: peripheral)
		return controlPoint
	}

	private func connect(_ identifier: UUID, timeout: TimeInterval) async throws -> CBPeripheral {
		guard let peripheral = central.retrievePeripherals(withIdentifiers: [identifier]).first else {
			throw LinkError.notFound
		}
		current = peripheral
		peripheral.delegate = self
		do {
			try await wait(timeout, register: { finish in
				self.connected = finish
				self.central.connect(peripheral, options: nil)
			}, clear: {
				self.connected = nil
			})
			return peripheral
		} catch {
			// Core Bluetooth keeps trying otherwise, and a late connection would never be closed.
			// Waits for the cancel to land, so its callback can't end the next connection's waits.
			await disconnect(peripheral)
			current = nil
			throw error
		}
	}

	private func disconnect(_ peripheral: CBPeripheral) async {
		defer { if current?.identifier == peripheral.identifier { current = nil } }
		guard peripheral.state != .disconnected else { return }
		central.cancelPeripheralConnection(peripheral)
		// In its own task, which a stop doesn't cancel: the next connection must not start until
		// this one has closed, or its late disconnect would end that connection's waits.
		await Task {
			_ = try? await self.wait(3, register: { finish in
				self.disconnected[peripheral.identifier] = { finish(.success(())) }
			}, clear: {
				self.disconnected[peripheral.identifier] = nil
			})
		}.value
	}

	// MARK: - Waits

	/// Waits for `register`'s callback, the time limit, or cancellation, whichever comes first.
	/// `clear` empties the callback slot so a late callback can't answer a later wait.
	private func wait<T>(
		_ timeout: TimeInterval,
		register: (@escaping (Result<T, Error>) -> Void) -> Void,
		clear: @escaping () -> Void
	) async throws -> T {
		let gate = WaitGate<T>()
		return try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { continuation in
				gate.continuation = continuation
				if Task.isCancelled {
					gate.finish(.failure(CancellationError()))
					return
				}
				register { gate.finish($0) }
				DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
					MainActor.assumeIsolated {
						guard !gate.isFinished else { return }
						clear()
						gate.finish(.failure(LinkError.timeout))
					}
				}
			}
		} onCancel: {
			Task { @MainActor in
				guard !gate.isFinished else { return }
				clear()
				gate.finish(.failure(CancellationError()))
			}
		}
	}

	private func waitUntilPoweredOn() async throws {
		switch central.state {
		case .poweredOn:
			return
		case .poweredOff, .unauthorized, .unsupported:
			throw LinkError.bluetoothUnavailable
		default:
			try await wait(10, register: { finish in self.poweredOn = finish }, clear: { self.poweredOn = nil })
		}
	}

	private func discoverServices(_ services: [CBUUID], on peripheral: CBPeripheral) async throws {
		try await wait(10, register: { finish in
			self.servicesFound = finish
			peripheral.discoverServices(services)
		}, clear: { self.servicesFound = nil })
	}

	private func discoverCharacteristics(_ characteristics: [CBUUID], in service: CBService, on peripheral: CBPeripheral) async throws {
		try await wait(10, register: { finish in
			self.characteristicsFound = finish
			peripheral.discoverCharacteristics(characteristics, for: service)
		}, clear: { self.characteristicsFound = nil })
	}

	private func setNotify(_ characteristic: CBCharacteristic, on peripheral: CBPeripheral) async throws {
		try await wait(5, register: { finish in
			self.notifySet = finish
			peripheral.setNotifyValue(true, for: characteristic)
		}, clear: { self.notifySet = nil })
	}

	private func write(_ data: Data, to characteristic: CBCharacteristic, on peripheral: CBPeripheral, timeout: TimeInterval) async throws {
		try await wait(timeout, register: { finish in
			self.written = finish
			peripheral.writeValue(data, for: characteristic, type: .withResponse)
		}, clear: { self.written = nil })
	}

	/// Reads a string characteristic. Nil when it's missing or doesn't answer in time. A dropped
	/// link, Bluetooth going away and a cancellation are thrown, so they aren't taken for a
	/// bootloader that doesn't say what it is.
	private func readString(_ uuid: CBUUID, in service: CBService, on peripheral: CBPeripheral) async throws -> String? {
		guard let characteristic = service.characteristics?.first(where: { $0.uuid == uuid }) else { return nil }
		do {
			let data: Data? = try await wait(5, register: { finish in
				self.readingCharacteristic = uuid
				self.valueRead = finish
				peripheral.readValue(for: characteristic)
			}, clear: {
				self.valueRead = nil
				self.readingCharacteristic = nil
			})
			return data.flatMap { String(data: $0, encoding: .utf8) }
		} catch is CancellationError {
			throw CancellationError()
		} catch LinkError.disconnected {
			throw LinkError.disconnected
		} catch LinkError.bluetoothUnavailable {
			throw LinkError.bluetoothUnavailable
		} catch {
			return nil
		}
	}

	/// Ends every pending wait for the current connection, as when its link drops.
	private func failPending(_ error: Error) {
		connected?(.failure(error)); connected = nil
		servicesFound?(.failure(error)); servicesFound = nil
		characteristicsFound?(.failure(error)); characteristicsFound = nil
		valueRead?(.failure(error)); valueRead = nil; readingCharacteristic = nil
		notifySet?(.failure(error)); notifySet = nil
		written?(.failure(error)); written = nil
	}

	private func isCurrent(_ peripheral: CBPeripheral) -> Bool {
		peripheral.identifier == current?.identifier
	}
}

/// One wait's continuation, resumed at most once.
@MainActor
private final class WaitGate<T> {
	var continuation: CheckedContinuation<T, Error>?
	private(set) var isFinished = false

	func finish(_ result: Result<T, Error>) {
		guard !isFinished else { return }
		isFinished = true
		continuation?.resume(with: result)
		continuation = nil
	}
}

/// Bootloaders seen during one scan, each once, in the order first seen.
@MainActor
private final class FoundList {
	private(set) var items: [BLEBootloaderLink.Found] = []

	func add(_ found: BLEBootloaderLink.Found) {
		guard !items.contains(where: { $0.identifier == found.identifier }) else { return }
		items.append(found)
	}
}

extension BLEBootloaderLink: CBCentralManagerDelegate, CBPeripheralDelegate {
	nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
		MainActor.assumeIsolated {
			switch central.state {
			case .poweredOn:
				poweredOn?(.success(())); poweredOn = nil
			case .poweredOff, .unauthorized, .unsupported:
				poweredOn?(.failure(LinkError.bluetoothUnavailable)); poweredOn = nil
				failPending(LinkError.bluetoothUnavailable)
			default:
				break
			}
		}
	}

	nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
	                                advertisementData: [String: Any], rssi RSSI: NSNumber) {
		MainActor.assumeIsolated {
			let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
			let isSecure = services.contains(Self.secureDFUService) && !services.contains(Self.legacyDFUService)
			scanned?(Found(identifier: peripheral.identifier, name: peripheral.name, isSecure: isSecure))
		}
	}

	nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
		MainActor.assumeIsolated {
			guard isCurrent(peripheral) else { return }
			connected?(.success(())); connected = nil
		}
	}

	nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
		MainActor.assumeIsolated {
			guard isCurrent(peripheral) else { return }
			connected?(.failure(error ?? LinkError.disconnected)); connected = nil
		}
	}

	nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
		MainActor.assumeIsolated {
			disconnected.removeValue(forKey: peripheral.identifier)?()
			guard isCurrent(peripheral) else { return }
			// The firmware restarting into its bootloader drops the link before it answers the
			// trigger; that write counts as sent.
			written?(.success(())); written = nil
			// Always as a dropped link, whatever Core Bluetooth gave as the reason, so a read cut
			// short isn't taken for a characteristic that didn't answer.
			failPending(LinkError.disconnected)
		}
	}

	nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
		MainActor.assumeIsolated {
			guard isCurrent(peripheral) else { return }
			servicesFound?(error.map { .failure($0) } ?? .success(())); servicesFound = nil
		}
	}

	nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
		MainActor.assumeIsolated {
			guard isCurrent(peripheral) else { return }
			characteristicsFound?(error.map { .failure($0) } ?? .success(())); characteristicsFound = nil
		}
	}

	nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
		MainActor.assumeIsolated {
			guard isCurrent(peripheral), characteristic.uuid == readingCharacteristic else { return }
			valueRead?(error.map { .failure($0) } ?? .success(characteristic.value)); valueRead = nil
			readingCharacteristic = nil
		}
	}

	nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
		MainActor.assumeIsolated {
			guard isCurrent(peripheral) else { return }
			notifySet?(error.map { .failure($0) } ?? .success(())); notifySet = nil
		}
	}

	nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
		MainActor.assumeIsolated {
			guard isCurrent(peripheral) else { return }
			written?(error.map { .failure($0) } ?? .success(())); written = nil
		}
	}
}
