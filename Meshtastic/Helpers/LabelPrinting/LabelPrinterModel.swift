//
//  LabelPrinterModel.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/1/26.
//

import Foundation

/// The label printers the app lays labels out for, and what differs between them: the
/// head's width, the label stock, which way the label runs, and how to talk to it. Niimbot
/// values from meshtastic/labeltastic's printer profiles, the Nelko P21's from
/// merlinschumacher/nelko-p21-print.
enum LabelPrinterModel: String, CaseIterable {
	/// 12 mm head (96 dots), 30 or 40 x 15 mm die-cut labels read along the feed.
	case d110
	/// 48 mm head (384 dots), 50 x 30 mm die-cut labels read across the head, or 50 x 70 read
	/// along the feed.
	case b1
	/// Nelko P21: 12 mm head (96 dots) like the D110, 14 x 30 or 40 mm die-cut labels read
	/// along the feed. Speaks TSPL.
	case p21

	/// How the app talks to the printer.
	enum Language {
		/// Niimbot's binary packets.
		case niimbot
		/// TSPL text commands with a raw bitmap.
		case tspl
	}

	/// The model for a printer's advertised name, e.g. "B1-H12345678". Models the app has no
	/// layout of its own for get the D110's, as before.
	init(peripheralName: String?) {
		let name = peripheralName ?? ""
		if Self.isModel("B1", name) {
			self = .b1
		} else if Self.isModel("P21", name) || Self.isModel("P22", name) {
			self = .p21
		} else {
			self = .d110
		}
	}

	/// The model's name alone, or followed by "-" or "_" and a serial. "B18" is not a B1.
	private static func isModel(_ model: String, _ name: String) -> Bool {
		name == model || name.hasPrefix(model + "-") || name.hasPrefix(model + "_")
	}

	var language: Language {
		switch self {
		case .d110, .b1: return .niimbot
		case .p21: return .tspl
		}
	}

	/// Dots across the print head. Labels narrower than this are centered on it.
	var headDots: Int {
		switch self {
		case .d110, .p21: return 96
		case .b1: return 384
		}
	}

	/// Label lengths along the feed, in millimeters, that the picker offers.
	var lengthsMM: [Int] {
		switch self {
		case .d110, .p21: return [30, 40]
		case .b1: return [30, 70]
		}
	}

	/// Whether the label is drawn along the feed and turned a quarter to print. The B1's
	/// card is drawn across the head as it prints.
	var drawsAlongFeed: Bool { self != .b1 }

	/// Whether a label this long prints turned a quarter: every D110 label, and the B1's
	/// 50 × 70 badge, which is landscape like a stick-on name tag.
	func printsAlongFeed(lengthMM: Int) -> Bool {
		drawsAlongFeed || lengthMM >= BadgeRenderer.minimumLengthMM
	}

	/// The newest print sequence regardless of what the printer reports. The B1 accepts the
	/// older sequence and prints blank labels.
	var minimumProtocolVersion: Int {
		switch self {
		case .d110, .p21: return 0
		case .b1: return 3
		}
	}

	func stockDescription(lengthMM: Int) -> String {
		switch self {
		case .d110: return String(localized: "For 12 mm die-cut labels on a Niimbot D110.", comment: "Label printing sheet: footer under the label length")
		case .b1 where lengthMM >= BadgeRenderer.minimumLengthMM:
			return String(localized: "For 50 × 70 mm die-cut labels on a Niimbot B1.", comment: "Label printing sheet: footer under the label length")
		case .b1: return String(localized: "For 50 × 30 mm die-cut labels on a Niimbot B1.", comment: "Label printing sheet: footer under the label length")
		case .p21: return String(localized: "For 14 mm die-cut labels on a Nelko P21.", comment: "Label printing sheet: footer under the label length")
		}
	}
}
