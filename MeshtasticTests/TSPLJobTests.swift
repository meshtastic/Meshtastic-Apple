//
//  TSPLJobTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/23/26.
//

import CryptoKit
import Foundation
import Testing
@testable import Meshtastic

/// The expected job comes from nelko-p21-print's `build_job`, which prints on a Nelko P21,
/// run over the same pattern.
@Suite("TSPL job")
struct TSPLJobTests {

	/// 96 × 320 dots: a diagonal pattern, the first column and the last row.
	private func pattern() -> LabelBitmap {
		var bitmap = LabelBitmap(width: 96, height: 320)
		for y in 0..<320 {
			for x in 0..<96 where (x * 3 + y * 5) % 11 == 0 || x == 0 || y == 319 {
				bitmap.setInk(x: x, y: y)
			}
		}
		return bitmap
	}

	@Test("A 14 × 40 mm job matches nelko-p21-print byte for byte")
	func p21Job() {
		let job = TSPLJob.bytes(for: pattern(), setup: TSPLLabelSetup(widthMM: 14, lengthMM: 40))
		let header = "\r\nSIZE 14 mm,40 mm\r\nGAP 5 mm,0 mm\r\nDIRECTION 1,1\r\nDENSITY 15\r\nCLS\r\nBITMAP 0,0,12,320,1,"
		#expect(job.starts(with: Array(header.utf8)))
		#expect(job.count == 3938)
		let digest = SHA256.hash(data: Data(job)).map { String(format: "%02x", $0) }.joined()
		#expect(digest == "4522dff77ae360bcb5b8aa36b9f3a753db37dfd44ce59a5dab74b25aaa7f9cfc")
	}

	@Test("The job goes one command at a time, and queries end their line")
	func commands() {
		let setup = TSPLLabelSetup(widthMM: 14, lengthMM: 40)
		let commands = TSPLJob.commands(for: pattern(), setup: setup)
		#expect(commands.count == 7)
		#expect(commands.flatMap { $0 } == TSPLJob.bytes(for: pattern(), setup: setup))
		#expect(commands[5].starts(with: Array("BITMAP 0,0,12,320,1,".utf8)))
		#expect(commands[6] == Array("\r\nPRINT 1\r\n".utf8))
		// Firmware 4.2.14 answers ESC ! ? and ESC ! o only once the line ends.
		#expect(TSPLJob.statusQuery == [0x1B, 0x21, 0x3F, 0x0D, 0x0A])
		#expect(TSPLJob.rollQuery == [0x1B, 0x21, 0x6F, 0x0D, 0x0A])
	}

	@Test("Ink is a 0 bit, and the padding past the last dot stays white")
	func polarity() {
		var bitmap = LabelBitmap(width: 10, height: 1)
		bitmap.setInk(x: 0, y: 0)
		bitmap.setInk(x: 9, y: 0)
		#expect(TSPLJob.bitmapBytes(bitmap) == [0x7F, 0xBF])
	}

	@Test("The roll's size comes from its NFC tag, and the gap only from newer tags")
	func roll() throws {
		let stock: [UInt8] = [0x00, 0x0C, 0x01, 0x12, 0x03, 0x00, 0x03, 0x01, 0x12, 0x12, 0x15, 0x28, 0x0F, 0x0E, 0xED, 0x03]
		let roll = try #require(TSPLRoll(reply: stock))
		#expect(roll.widthMM == 14)
		#expect(roll.lengthMM == 40)
		#expect(roll.gapMM == nil)  // format 1: byte 8 isn't the gap

		var newer = stock
		newer[3] = 0x22
		newer[8] = 3
		#expect(TSPLRoll(reply: newer)?.gapMM == 3)

		let noTag: [UInt8] = [0x00, 0x0C] + [UInt8](repeating: 0, count: 12) + [0x00, 0x00]
		#expect(TSPLRoll(reply: noTag)?.lengthMM == nil)
		#expect(TSPLRoll(reply: [0x00]) == nil)
	}

	@Test("Status bytes: busy waits, faults explain themselves")
	func status() {
		#expect(TSPLPrinterError.isBusy(0x20))
		#expect(TSPLPrinterError.isBusy(0x02))
		#expect(!TSPLPrinterError.isBusy(0x04))
		#expect(TSPLPrinterError.status(0x01).errorDescription?.contains("cover") == true)
		#expect(TSPLPrinterError.status(0x04).errorDescription?.contains("no labels") == true)
		#expect(TSPLPrinterError.status(0x42).errorDescription?.contains("0x42") == true)
	}

	@Test("The Nelko P21 is told apart by its name and uses the D110's head")
	func model() {
		#expect(LabelPrinterModel(peripheralName: "P21") == .p21)
		#expect(LabelPrinterModel(peripheralName: "P22") == .p21)
		#expect(LabelPrinterModel(peripheralName: "P21-1234") == .p21)
		#expect(LabelPrinterModel(peripheralName: "P210") == .d110)
		#expect(LabelPrinterModel.p21.language == .tspl)
		#expect(LabelPrinterModel.d110.language == .niimbot)
		#expect(LabelPrinterModel.p21.headDots == 96)
		#expect(LabelPrinterModel.p21.drawsAlongFeed)
		#expect(LabelPrinterModel.p21.printsAlongFeed(lengthMM: 40))
	}
}
