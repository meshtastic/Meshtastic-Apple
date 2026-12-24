//
//  LabelPrinterLink.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/23/26.
//

import CoreBluetooth
import Foundation
import OSLog

/// The Bluetooth LE connection to a label printer: finding printers, connecting, sending
/// bytes and handing on what the printer sends back. The print drivers (`NiimbotPrinter`,
/// `TSPLPrinter`) talk to the printer through it. Its own CBCentralManager, so it never
/// touches the radio's connection.
@MainActor
final class LabelPrinterLink: NSObject, ObservableObject {

	enum Status: Equatable {
		case idle
		case bluetoothOff
		case searching
		case connecting(String)
		case ready(String)
		case printing(String)
		case failed(String)
	}

	@Published private(set) var status: Status = .idle
	@Published private(set) var found: [CBPeripheral] = []

	/// Name prefixes of the printers the app knows. Niimbot printers advertise as e.g.
	/// "D110-H12345678", the Nelko P21 as "P21".
	static let namePrefixes = ["D110", "D11", "D101", "B21", "B1", "B18", "B3S", "P21", "P22"]

	/// The Nelko P21's serial service: commands go to FF02, replies come on FF01.
	private static let tsplService = CBUUID(string: "FF00")
	private static let tsplWrite = CBUUID(string: "FF02")
	private static let tsplNotify = CBUUID(string: "FF01")

	/// Bytes from the printer, as each notification brings them. Set by the driver in use.
	var onReceive: (([UInt8]) -> Void)?

	private var central: CBCentralManager?
	private var peripheral: CBPeripheral?
	private var language: LabelPrinterModel.Language = .niimbot
	private var writeChannel: CBCharacteristic?
	private var notifyChannel: CBCharacteristic?
	private var poweredOn: CheckedContinuation<Void, Error>?
	private var ready: CheckedContinuation<Void, Error>?
	private var written: CheckedContinuation<Void, Error>?

	var isConnected: Bool { writeChannel != nil && notifyChannel != nil }
	var connectedIdentifier: UUID? { isConnected ? peripheral?.identifier : nil }
	var printerName: String { peripheral?.name ?? "printer" }

	// MARK: Finding and connecting

	func search() async throws {
		try await powerOn()
		found = []
		status = .searching
		central?.scanForPeripherals(withServices: nil)
	}

	func stopSearching() {
		central?.stopScan()
		if status == .searching { status = .idle }
	}

	func connect(_ target: CBPeripheral) async throws {
		try await powerOn()
		central?.stopScan()
		status = .connecting(target.name ?? "printer")
		writeChannel = nil
		notifyChannel = nil
		language = LabelPrinterModel(peripheralName: target.name).language
		peripheral = target
		target.delegate = self
		// CoreBluetooth never gives up on a connection; a printer that's off would hang here.
		let timeout = Task { [weak self] in
			try await Task.sleep(for: .seconds(10))
			guard let self, self.ready != nil else { return }
			self.central?.cancelPeripheralConnection(target)
			self.fail(LabelPrinterLinkError.noResponse)
		}
		defer { timeout.cancel() }
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			ready = continuation
			central?.connect(target)
		}
		status = .ready(target.name ?? "printer")
	}

	/// Reconnects to a printer found before, by the identifier CoreBluetooth gave it. False
	/// when this device doesn't know it any more.
	func connect(identifier: UUID) async throws -> Bool {
		try await powerOn()
		guard let known = central?.retrievePeripherals(withIdentifiers: [identifier]).first else { return false }
		try await connect(known)
		return true
	}

	/// Closes the sheet's link. A connection still being made ends with CancellationError, so
	/// the caller knows not to search again.
	func disconnect() {
		central?.stopScan()
		if let ready {
			self.ready = nil
			ready.resume(throwing: CancellationError())
		}
		finishWrite(throwing: CancellationError())
		if let peripheral { central?.cancelPeripheralConnection(peripheral) }
		peripheral = nil
		writeChannel = nil
		notifyChannel = nil
		status = .idle
	}

	private func powerOn() async throws {
		if central == nil {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				poweredOn = continuation
				central = CBCentralManager(delegate: self, queue: .main)
			}
		} else if central?.state != .poweredOn {
			status = .bluetoothOff
			throw CBError(.unknown)
		}
	}

	// MARK: Sending

	/// Shows the printer as printing while `work` runs, then as ready again.
	func whilePrinting<T>(_ work: () async throws -> T) async rethrows -> T {
		let name = printerName
		status = .printing(name)
		defer { if case .printing = status { status = .ready(name) } }
		return try await work()
	}

	/// Writes bytes in pieces no longer than the printer takes, or than `maxChunk` when it's
	/// given. Without response when the characteristic allows it, else with, waiting for each
	/// acknowledgement: CoreBluetooth drops a write of a type the characteristic doesn't
	/// list, without an error. `pause` waits between pieces, for printers that drop writes
	/// sent back to back.
	func send(_ bytes: [UInt8], maxChunk: Int? = nil, pause: Duration? = nil) async throws {
		guard let peripheral, let writeChannel else { throw LabelPrinterLinkError.noResponse }
		let type: CBCharacteristicWriteType = writeChannel.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
		var chunk = max(20, peripheral.maximumWriteValueLength(for: type))
		if let maxChunk { chunk = min(chunk, maxChunk) }
		var offset = 0
		while offset < bytes.count {
			while type == .withoutResponse && !peripheral.canSendWriteWithoutResponse {
				try await Task.sleep(for: .milliseconds(5))
			}
			let end = min(offset + chunk, bytes.count)
			let piece = Data(bytes[offset..<end])
			if type == .withResponse {
				try await writeWithResponse(piece, to: writeChannel, of: peripheral)
			} else {
				peripheral.writeValue(piece, for: writeChannel, type: type)
			}
			offset = end
			if let pause, offset < bytes.count {
				try await Task.sleep(for: pause)
			}
		}
	}

	private func writeWithResponse(_ piece: Data, to characteristic: CBCharacteristic, of peripheral: CBPeripheral) async throws {
		let timeout = Task { [weak self] in
			try await Task.sleep(for: .seconds(5))
			self?.finishWrite(throwing: LabelPrinterLinkError.noResponse)
		}
		defer { timeout.cancel() }
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			written = continuation
			peripheral.writeValue(piece, for: characteristic, type: .withResponse)
		}
	}

	private func finishWrite(throwing error: Error? = nil) {
		guard let written else { return }
		self.written = nil
		if let error {
			written.resume(throwing: error)
		} else {
			written.resume()
		}
	}
}

enum LabelPrinterLinkError: LocalizedError {
	case noResponse

	var errorDescription: String? {
		String(localized: "The printer didn't answer. Check that it's on and nearby.", comment: "Label printer error")
	}
}

// MARK: - CoreBluetooth

extension LabelPrinterLink: CBCentralManagerDelegate, CBPeripheralDelegate {

	nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
		MainActor.assumeIsolated {
			guard let poweredOn else { return }
			self.poweredOn = nil
			if central.state == .poweredOn {
				poweredOn.resume()
			} else {
				status = .bluetoothOff
				poweredOn.resume(throwing: CBError(.unknown))
			}
		}
	}

	nonisolated func centralManager(
		_ central: CBCentralManager,
		didDiscover peripheral: CBPeripheral,
		advertisementData: [String: Any],
		rssi RSSI: NSNumber
	) {
		MainActor.assumeIsolated {
			guard let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String,
				  Self.namePrefixes.contains(where: { name.hasPrefix($0) }),
				  !found.contains(where: { $0.identifier == peripheral.identifier }) else { return }
			found.append(peripheral)
		}
	}

	nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
		peripheral.discoverServices(nil)
	}

	nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
		MainActor.assumeIsolated {
			guard peripheral.identifier == self.peripheral?.identifier else { return }
			fail(error ?? CBError(.peripheralDisconnected))
		}
	}

	nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
		MainActor.assumeIsolated {
			// A printer given up on (a timeout, or picking another) disconnects later; that
			// must not touch the connection that replaced it.
			guard peripheral.identifier == self.peripheral?.identifier else { return }
			writeChannel = nil
			notifyChannel = nil
			finishWrite(throwing: error ?? CBError(.peripheralDisconnected))
			if ready != nil {
				fail(error ?? CBError(.peripheralDisconnected))
			} else if case .failed = status {
				// Keep the failure on screen rather than replacing it with "not connected".
			} else {
				status = .idle
			}
		}
	}

	nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
		MainActor.assumeIsolated {
			for service in peripheral.services ?? [] {
				switch language {
				case .tspl where service.uuid == Self.tsplService:
					peripheral.discoverCharacteristics([Self.tsplWrite, Self.tsplNotify], for: service)
				case .niimbot where service.uuid.uuidString.count > 4:
					// Skip the standard short-UUID services; Niimbot's print channel is on a custom one.
					peripheral.discoverCharacteristics(nil, for: service)
				default:
					break
				}
			}
		}
	}

	nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
		MainActor.assumeIsolated {
			guard notifyChannel == nil else { return }
			let characteristics = service.characteristics ?? []
			switch language {
			case .niimbot:
				// One characteristic that both notifies and takes writes without response (how
				// MultiMote/niimbluelib finds it).
				guard let match = characteristics.first(where: {
					$0.properties.contains(.notify) && $0.properties.contains(.writeWithoutResponse)
				}) else { return }
				writeChannel = match
				notifyChannel = match
			case .tspl:
				guard let write = characteristics.first(where: { $0.uuid == Self.tsplWrite }),
					  let notify = characteristics.first(where: { $0.uuid == Self.tsplNotify }) else {
					let found = characteristics.map { "\($0.uuid.uuidString) 0x\(String($0.properties.rawValue, radix: 16))" }
					Logger.services.error("🏷️ [Label] \(self.printerName, privacy: .public) has no FF02/FF01 in FF00: \(found.joined(separator: ", "), privacy: .public)")
					return
				}
				writeChannel = write
				notifyChannel = notify
			}
			if let notifyChannel {
				peripheral.setNotifyValue(true, for: notifyChannel)
			}
		}
	}

	nonisolated func peripheral(
		_ peripheral: CBPeripheral,
		didUpdateNotificationStateFor characteristic: CBCharacteristic,
		error: Error?
	) {
		MainActor.assumeIsolated {
			guard peripheral.identifier == self.peripheral?.identifier,
				  characteristic.uuid == notifyChannel?.uuid else { return }
			if let error {
				// No notifications means no replies: drop the link so the next attempt starts
				// clean instead of finding a channel and waiting out the timeout.
				writeChannel = nil
				notifyChannel = nil
				central?.cancelPeripheralConnection(peripheral)
				fail(error)
				return
			}
			guard let ready else { return }
			self.ready = nil
			ready.resume()
		}
	}

	nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
		MainActor.assumeIsolated {
			guard peripheral.identifier == self.peripheral?.identifier else { return }
			finishWrite(throwing: error)
		}
	}

	nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
		guard let value = characteristic.value else { return }
		MainActor.assumeIsolated {
			onReceive?([UInt8](value))
		}
	}

	private func fail(_ error: Error) {
		status = .failed(error.localizedDescription)
		if let ready {
			self.ready = nil
			ready.resume(throwing: error)
		}
	}
}
