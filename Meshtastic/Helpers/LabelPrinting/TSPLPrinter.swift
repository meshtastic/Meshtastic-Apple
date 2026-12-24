//
//  TSPLPrinter.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/23/26.
//

import Foundation
import OSLog

/// A TSPL label printer over a `LabelPrinterLink`, such as the Nelko P21. The print
/// commands get no reply; the one-byte status query (`ESC ! ?`) says whether the printer
/// is ready, busy or stopped. A printer that never answers it still gets the job.
@MainActor
final class TSPLPrinter {

	private let link: LabelPrinterLink
	private var received: [UInt8] = []

	/// The P21 takes 20 bytes a write sent about 12 ms apart, without its flow-control
	/// credits (nelko-p21-print's notes; firmware 4.2.14 sends none). Between commands it
	/// gets a 50 ms pause: it takes commands sent back to back poorly.
	private static let maxChunk = 20
	private static let pause = Duration.milliseconds(12)

	init(link: LabelPrinterLink) {
		self.link = link
		link.onReceive = { [weak self] bytes in
			self?.received += bytes
		}
	}

	/// The roll loaded in the printer, from its NFC tag. Nil when the printer doesn't say.
	func loadedRoll() async -> TSPLRoll? {
		guard let reply = try? await query(TSPLJob.rollQuery, replyLength: 16) else {
			Logger.services.info("🏷️ [Label] TSPL roll: no answer")
			return nil
		}
		let roll = TSPLRoll(reply: reply)
		Logger.services.info("🏷️ [Label] TSPL roll \(reply.map { String(format: "%02x", $0) }.joined(), privacy: .public): \(roll?.widthMM ?? 0)x\(roll?.lengthMM ?? 0) mm")
		return roll
	}

	/// Prints one label. Waits out a busy printer and stops with the reason when it reports a
	/// fault (cover open, no labels). Returns once the printer is ready again, or about 30
	/// seconds after sending when it reports nothing.
	func printLabel(_ bitmap: LabelBitmap, setup: TSPLLabelSetup) async throws {
		guard link.isConnected else { throw TSPLPrinterError.noResponse }
		try await link.whilePrinting {
			let answers = try await waitUntilReady(seconds: 10)
			let commands = TSPLJob.commands(for: bitmap, setup: setup)
			Logger.services.info("🏷️ [Label] \(self.link.printerName, privacy: .public) TSPL \(setup.widthMM)x\(setup.lengthMM) mm, bitmap \(bitmap.width)x\(bitmap.height)")
			for command in commands {
				try await link.send(command, maxChunk: Self.maxChunk, pause: Self.pause)
				try await Task.sleep(for: .milliseconds(50))
			}
			if answers {
				try await Task.sleep(for: .milliseconds(500))
				_ = try await waitUntilReady(seconds: 30)
			}
			Logger.services.info("🏷️ [Label] TSPL job sent\(answers ? ", printer ready again" : ", printer never answered status", privacy: .public)")
		}
	}

	/// Asks for the status until it's ready. Throws the fault it reports, or that it stayed
	/// busy. False when the printer doesn't answer the query at all.
	private func waitUntilReady(seconds: Int) async throws -> Bool {
		let deadline = ContinuousClock.now + .seconds(seconds)
		var answered = false
		while true {
			guard let reply = try? await query(TSPLJob.statusQuery, replyLength: 1) else {
				Logger.services.info("🏷️ [Label] TSPL status: no answer")
				return answered
			}
			answered = true
			let status = reply[0]
			Logger.services.debug("🏷️ [Label] TSPL status 0x\(String(status, radix: 16), privacy: .public)")
			if status == 0 { return true }
			guard TSPLPrinterError.isBusy(status), ContinuousClock.now < deadline else {
				throw TSPLPrinterError.status(status)
			}
			try await Task.sleep(for: .milliseconds(500))
		}
	}

	/// Sends a query and waits for `replyLength` bytes.
	private func query(_ command: [UInt8], replyLength: Int, timeout: Duration = .seconds(2)) async throws -> [UInt8] {
		received = []
		try await link.send(command, maxChunk: Self.maxChunk)
		let deadline = ContinuousClock.now + timeout
		while ContinuousClock.now < deadline {
			if received.count >= replyLength {
				let reply = Array(received.prefix(replyLength))
				received.removeFirst(replyLength)
				return reply
			}
			try await Task.sleep(for: .milliseconds(20))
		}
		throw TSPLPrinterError.noResponse
	}
}
