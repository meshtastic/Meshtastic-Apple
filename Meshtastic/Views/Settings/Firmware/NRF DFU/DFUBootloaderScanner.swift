//
//  DFUBootloaderScanner.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import CoreBluetooth
import OSLog

/// Looks for an nRF52 bootloader advertising its DFU service.
///
/// Used before restarting an update that never found the bootloader. The bootloader can
/// start advertising after NordicDFU's own scan has ended, at an identifier the app hasn't
/// seen, and a restart aimed at the radio's normal identifier would never reach it.
@MainActor
final class DFUBootloaderScanner: NSObject {
	/// Legacy (Adafruit) and Secure DFU services.
	static let dfuServices = [
		CBUUID(string: "00001530-1212-EFDE-1523-785FEABCD123"),
		CBUUID(string: "FE59")
	]

	private var central: CBCentralManager?
	private var continuation: CheckedContinuation<UUID?, Never>?
	private var timer: Task<Void, Never>?

	/// The identifier of the first bootloader seen within `timeout`, or nil.
	func find(within timeout: TimeInterval) async -> UUID? {
		await withTaskCancellationHandler {
			await withCheckedContinuation { continuation in
				self.continuation = continuation
				self.central = CBCentralManager(delegate: self, queue: nil)
				self.timer = Task { @MainActor [weak self] in
					try? await Task.sleep(for: .seconds(timeout))
					self?.finish(with: nil)
				}
			}
		} onCancel: {
			Task { @MainActor [weak self] in self?.finish(with: nil) }
		}
	}

	private func finish(with identifier: UUID?) {
		guard let continuation else { return }
		self.continuation = nil
		timer?.cancel()
		timer = nil
		if central?.state == .poweredOn {
			central?.stopScan()
		}
		central?.delegate = nil
		central = nil
		continuation.resume(returning: identifier)
	}
}

extension DFUBootloaderScanner: CBCentralManagerDelegate {
	nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
		MainActor.assumeIsolated {
			switch central.state {
			case .poweredOn:
				central.scanForPeripherals(withServices: Self.dfuServices, options: nil)
			case .poweredOff, .unauthorized, .unsupported:
				finish(with: nil)
			default:
				break
			}
		}
	}

	nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
	                                advertisementData: [String: Any], rssi RSSI: NSNumber) {
		MainActor.assumeIsolated {
			Logger.services.info("NRF DFU: found a bootloader advertising \(peripheral.name ?? "unnamed", privacy: .public)")
			finish(with: peripheral.identifier)
		}
	}
}
