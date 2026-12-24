//
//  NiimbotPrinter.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 11/25/26.
//

import Foundation
import OSLog

/// The Niimbot print protocol, over a `LabelPrinterLink`. The printer takes the same
/// packets over BLE as over USB. The print sequences follow labeltastic's vendored
/// niimprint, including its notes on newer firmware. Made for one print: its packet parser
/// starts empty, so nothing half received from an earlier print carries over.
@MainActor
final class NiimbotPrinter {

	private let link: LabelPrinterLink
	private var parser = NiimbotPacketParser()
	private var received: [NiimbotPacket] = []

	init(link: LabelPrinterLink) {
		self.link = link
		link.onReceive = { [weak self] bytes in
			guard let self else { return }
			self.received += self.parser.append(bytes)
		}
	}

	// MARK: Printing

	/// Prints one label. `density` 1-3 on the D110. Runs the sequence the printer's
	/// protocol version calls for: v3 and later print blank on the older sequence.
	/// `minimumProtocolVersion` forces the newer sequence on models that need it whatever
	/// they report (the B1).
	func printLabel(_ bitmap: LabelBitmap, density: UInt8 = 3, minimumProtocolVersion: Int = 0) async throws {
		guard link.isConnected else { throw NiimbotPrinterError.noResponse(request: NiimbotRequest.connect.rawValue) }
		try await link.whilePrinting { try await runPrint(bitmap, density: density, minimumProtocolVersion: minimumProtocolVersion) }
	}

	private func runPrint(_ bitmap: LabelBitmap, density: UInt8, minimumProtocolVersion: Int) async throws {
		let name = link.printerName
		_ = try? await transceive(.heartbeat, [0x01])  // wakes a dozing printer
		let version = max(await protocolVersion(), minimumProtocolVersion)
		Logger.services.info("🏷️ [Label] \(name, privacy: .public) protocol v\(version)")
		let quantity: UInt16 = 1
		let height = UInt16(bitmap.height), width = UInt16(bitmap.width)

		if version >= 3 {
			_ = try? await transceive(.connect, [0x01])
		}
		_ = try await transceive(.setLabelDensity, [density], replyOffset: 16)
		_ = try await transceive(.setLabelType, [1], replyOffset: 16)  // 1 = die-cut with gaps
		if version >= 4 {
			_ = try await transceive(.startPrint, quantity.bigEndianBytes + [UInt8](repeating: 0, count: 7))
			// niimbluelib's fire-and-forget status query; its late reply is ignored.
			try await send(NiimbotPacket(NiimbotRequest.getPrintStatus.rawValue, [0x01]))
			_ = try await transceive(.setDimension, height.bigEndianBytes + width.bigEndianBytes
				+ quantity.bigEndianBytes + [0, 0, 0, 0, 0, 0, 0])
		} else if version == 3 {
			_ = try await transceive(.startPrint, quantity.bigEndianBytes + [0, 0, 0, 0, 0])
			_ = try await transceive(.startPagePrint, [0x01])
			_ = try await transceive(.setDimension, height.bigEndianBytes + width.bigEndianBytes + quantity.bigEndianBytes)
		} else {
			_ = try await transceive(.startPrint, [0x01])
			_ = try await transceive(.startPagePrint, [0x01])
			_ = try await transceive(.setDimension, height.bigEndianBytes + width.bigEndianBytes)
		}
		for packet in NiimbotImageEncoder.packets(for: bitmap) {
			try await send(packet)
			try await Task.sleep(for: .milliseconds(10))  // niimbluelib's pacing
		}
		_ = try await transceive(.endPagePrint, [0x01])
		try await waitForPage(quantity)
		_ = try? await transceive(.endPrint, [0x01])
		if version >= 4 {  // some models drop the next packet; give them a spare
			try? await send(NiimbotPacket(NiimbotRequest.heartbeat.rawValue, [0x01]))
		}
	}

	/// 0 for older printers, 3, 4 or 5 for newer firmware (niimbluelib's decoding).
	private func protocolVersion() async -> Int {
		guard let reply = try? await transceive(.printerStatusData, [0x01], replyOffset: 16),
			  reply.data.count > 12 else { return 0 }
		let number = Int(reply.data[11]) * 100 + Int(reply.data[12])
		switch number {
		case 204..<300: return 3
		case 300..<302: return 4
		case 302...: return 5
		default: return 0
		}
	}

	private func waitForPage(_ quantity: UInt16) async throws {
		for _ in 0..<200 {  // about a minute
			try await Task.sleep(for: .milliseconds(300))
			let reply: NiimbotPacket
			do {
				reply = try await transceive(.getPrintStatus, [0x01], replyOffset: 16)
			} catch let error as NiimbotPrinterError {
				// A fault the printer reports (cover open, labels out) is the answer; a
				// skipped poll from a busy printer is just retried.
				if case .printer = error { throw error }
				continue
			}
			if reply.data.count >= 2, UInt16(reply.data[0]) << 8 | UInt16(reply.data[1]) >= quantity {
				return
			}
		}
		throw NiimbotPrinterError.noResponse(request: NiimbotRequest.getPrintStatus.rawValue)
	}

	// MARK: Packets

	/// Sends a request and waits for its reply, whose type is the request's plus
	/// `replyOffset`. An error packet from the printer throws.
	@discardableResult
	private func transceive(
		_ request: NiimbotRequest,
		_ data: [UInt8],
		replyOffset: UInt8 = 1,
		timeout: Duration = .seconds(2)
	) async throws -> NiimbotPacket {
		let replyType = request.rawValue &+ replyOffset
		received.removeAll { $0.type == replyType }
		try await send(NiimbotPacket(request.rawValue, data))
		let deadline = ContinuousClock.now + timeout
		while ContinuousClock.now < deadline {
			if let error = received.firstIndex(where: { $0.type == 0xDB }) {
				let code = received.remove(at: error).data.first ?? 0
				throw NiimbotPrinterError.printer(code: code)
			}
			if received.contains(where: { $0.type == 0x00 }) {
				received.removeAll { $0.type == 0x00 }
				throw NiimbotPrinterError.unsupported(request: request.rawValue)
			}
			if let index = received.firstIndex(where: { $0.type == replyType }) {
				return received.remove(at: index)
			}
			try await Task.sleep(for: .milliseconds(20))
		}
		throw NiimbotPrinterError.noResponse(request: request.rawValue)
	}

	private func send(_ packet: NiimbotPacket) async throws {
		guard link.isConnected else { throw NiimbotPrinterError.noResponse(request: packet.type) }
		try await link.send(packet.bytes)
	}
}

private extension UInt16 {
	var bigEndianBytes: [UInt8] { [UInt8(self >> 8), UInt8(self & 0xFF)] }
}
