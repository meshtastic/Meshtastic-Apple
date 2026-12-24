//
//  TSPLJob.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/23/26.
//

import Foundation

/// The label stock and settings a TSPL print job states before its bitmap.
struct TSPLLabelSetup: Equatable {
	/// Label width across the head, in millimeters.
	var widthMM: Int
	/// Label length along the feed, in millimeters.
	var lengthMM: Int
	/// The gap between die-cut labels, in millimeters.
	var gapMM: Int = 5
	/// Darkness, 1-15.
	var density: Int = 15
	/// `DIRECTION`'s two values. The P21 sends 1,1 and ignores them.
	var direction = (1, 1)

	static func == (lhs: TSPLLabelSetup, rhs: TSPLLabelSetup) -> Bool {
		lhs.widthMM == rhs.widthMM && lhs.lengthMM == rhs.lengthMM && lhs.gapMM == rhs.gapMM
			&& lhs.density == rhs.density && lhs.direction == rhs.direction
	}
}

/// TSPL: text commands ending in CRLF, with the label's picture as a raw bitmap. Matches
/// nelko-p21-print's `build_job` byte for byte (see TSPLJobTests).
enum TSPLJob {
	/// The status query: one byte back, without a terminator. The P21 on firmware 4.2.14
	/// acts on it only once a line ends, so it's sent with CRLF as nelko-p21-print does.
	static let statusQuery: [UInt8] = [0x1B, 0x21, 0x3F, 0x0D, 0x0A]
	/// The loaded roll query on the Nelko P21: 16 bytes back from the roll's NFC tag.
	static let rollQuery: [UInt8] = [0x1B, 0x21, 0x6F, 0x0D, 0x0A]

	/// The whole job for one bitmap: stock, settings, the picture and `PRINT`.
	static func bytes(for bitmap: LabelBitmap, setup: TSPLLabelSetup, copies: Int = 1) -> [UInt8] {
		commands(for: bitmap, setup: setup, copies: copies).flatMap { $0 }
	}

	/// The job one command at a time, for printers that take commands sent back to back
	/// poorly: each setup line, the bitmap with its data, then `PRINT`.
	static func commands(for bitmap: LabelBitmap, setup: TSPLLabelSetup, copies: Int = 1) -> [[UInt8]] {
		let lines = [
			"\r\nSIZE \(setup.widthMM) mm,\(setup.lengthMM) mm\r\n",
			"GAP \(setup.gapMM) mm,0 mm\r\n",
			"DIRECTION \(setup.direction.0),\(setup.direction.1)\r\n",
			"DENSITY \(setup.density)\r\n",
			"CLS\r\n"
		].map { Array($0.utf8) }
		let bitmapCommand = Array("BITMAP 0,0,\(bitmap.bytesPerRow),\(bitmap.height),1,".utf8) + bitmapBytes(bitmap)
		return lines + [bitmapCommand, Array("\r\nPRINT \(copies)\r\n".utf8)]
	}

	/// The rows as TSPL takes them: a 0 bit prints black, so ink bits are inverted, and the
	/// padding past the last dot of a row stays white.
	static func bitmapBytes(_ bitmap: LabelBitmap) -> [UInt8] {
		let spare = bitmap.bytesPerRow * 8 - bitmap.width
		let lastMask: UInt8 = spare == 0 ? 0 : UInt8((1 << spare) - 1)
		var bytes: [UInt8] = []
		bytes.reserveCapacity(bitmap.bytesPerRow * bitmap.height)
		for row in bitmap.rows {
			for (index, byte) in row.enumerated() {
				bytes.append(index == row.count - 1 ? ~byte | lastMask : ~byte)
			}
		}
		return bytes
	}
}

/// The loaded roll as the Nelko P21 reads it from the roll's NFC tag (`ESC ! o`). Nil
/// fields when there's no tag, or a tag that doesn't say.
struct TSPLRoll: Equatable {
	var widthMM: Int?
	var lengthMM: Int?
	var gapMM: Int?

	/// From the 16-byte reply: label length in byte 11, width in byte 13, and the gap in byte
	/// 8 for tag format 2 and later (the format is byte 3's high nibble).
	init?(reply: [UInt8]) {
		guard reply.count >= 16, reply[1] == 0x0C else { return nil }
		let format = reply[3] >> 4
		widthMM = reply[13] == 0 ? nil : Int(reply[13])
		lengthMM = reply[11] == 0 ? nil : Int(reply[11])
		gapMM = format >= 2 && reply[8] != 0 ? Int(reply[8]) : nil
	}
}

/// What the status byte from `ESC ! ?` means. Zero is ready.
enum TSPLPrinterError: LocalizedError, Equatable {
	case status(UInt8)
	case noResponse

	/// Statuses that pass on their own: wait and ask again.
	static func isBusy(_ status: UInt8) -> Bool {
		status == 0x02 || status == 0x20
	}

	var errorDescription: String? {
		switch self {
		case .status(let code):
			switch code {
			case 0x01: return String(localized: "The printer stopped: its cover is open.", comment: "Label printer error")
			case 0x03: return String(localized: "The printer stopped: the labels are out or the lid isn't latched.", comment: "Label printer error")
			case 0x04, 0x24: return String(localized: "The printer stopped: it found no labels.", comment: "Label printer error")
			case 0x02, 0x20: return String(localized: "The printer is busy. Try again in a moment.", comment: "Label printer error")
			case 0x30, 0x90: return String(localized: "The printer stopped: its battery is low.", comment: "Label printer error")
			case 0x80: return String(localized: "The printer stopped: its print head is too hot.", comment: "Label printer error")
			default:
				let hex = String(code, radix: 16)
				return String(localized: "The printer stopped with error 0x\(hex).", comment: "Label printer error; the argument is a hex error code")
			}
		case .noResponse:
			return String(localized: "The printer didn't answer. Check that it's on and nearby.", comment: "Label printer error")
		}
	}
}
