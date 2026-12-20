//
//  DeviceModelScreenColors.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/20/26.
//

import Foundation

/// What a model's screen looks like when the radio sends no colors: the color of a set pixel and of
/// a clear one. meshtastic/3d-assets writes it into each model as a `screen` string of
/// space-separated `key=value` pairs, e.g. `panel=eink light=#dbeeff on=#000000 off=#999999`, which
/// sits in the USD crate's token table (see `USDZTokens`). `light` and unknown keys are ignored.
struct DeviceModelScreenColors: Equatable {
	let on: DisplayFrameRenderer.RGB
	let off: DisplayFrameRenderer.RGB

	/// The colors in `screen`, or nil when `on` or `off` is missing or isn't `#rrggbb`.
	init?(screen: String) {
		var values: [Substring: Substring] = [:]
		for pair in screen.split(whereSeparator: \.isWhitespace) {
			let parts = pair.split(separator: "=", maxSplits: 1)
			if parts.count == 2 { values[parts[0]] = parts[1] }
		}
		guard let on = values["on"].flatMap(Self.color), let off = values["off"].flatMap(Self.color) else { return nil }
		self.on = on
		self.off = off
	}

	init(on: DisplayFrameRenderer.RGB, off: DisplayFrameRenderer.RGB) {
		self.on = on
		self.off = off
	}

	/// The colors a model carries, or nil when it has none or isn't a USDZ this can read.
	init?(inUSDZ url: URL) {
		guard let screen = USDZTokens.tokens(inUSDZ: url)?.first(where: { $0.hasPrefix("panel=") }) else { return nil }
		self.init(screen: screen)
	}

	private static func color(_ hex: Substring) -> DisplayFrameRenderer.RGB? {
		guard hex.count == 7, hex.first == "#", hex.dropFirst().allSatisfy(\.isHexDigit), let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
		return DisplayFrameRenderer.RGB(red: UInt8(value >> 16), green: UInt8((value >> 8) & 0xFF), blue: UInt8(value & 0xFF))
	}
}
