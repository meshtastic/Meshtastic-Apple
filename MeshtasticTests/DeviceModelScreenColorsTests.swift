//
//  DeviceModelScreenColorsTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/20/26.
//

import Foundation
import Testing
@testable import Meshtastic

private final class ScreenColorsBundleMarker {}

/// The `screen` string format comes from meshtastic/3d-assets: space-separated `key=value`, `on` and
/// `off` as `#rrggbb`, `light` optional.
@Suite("Model screen colors")
struct DeviceModelScreenColorsTests {

	private typealias RGB = DisplayFrameRenderer.RGB

	@Test("An OLED string gives its on and off colors and ignores light and panel")
	func parsesOLED() throws {
		let colors = try #require(DeviceModelScreenColors(screen: "panel=oled light=#4da6ff on=#4da6ff off=#000000"))
		#expect(colors.on == RGB(red: 0x4D, green: 0xA6, blue: 0xFF))
		#expect(colors.off == RGB(red: 0, green: 0, blue: 0))
	}

	@Test("The order of keys and unknown keys don't matter")
	func keyOrderAndUnknownKeys() throws {
		let colors = try #require(DeviceModelScreenColors(screen: "future=1 off=#cbcccb panel=eink on=#000000"))
		#expect(colors.on == .black)
		#expect(colors.off == RGB(red: 0xCB, green: 0xCC, blue: 0xCB))
	}

	@Test("A string without on or off gives no colors, as a TFT's does")
	func missingColor() {
		#expect(DeviceModelScreenColors(screen: "panel=tft light=#ffffff") == nil)
		#expect(DeviceModelScreenColors(screen: "panel=eink on=#000000") == nil)
		#expect(DeviceModelScreenColors(screen: "panel=eink off=#999999") == nil)
	}

	@Test("A malformed color gives no colors rather than a guess")
	func malformedColor() {
		#expect(DeviceModelScreenColors(screen: "on=#000000 off=#00000g") == nil)
		#expect(DeviceModelScreenColors(screen: "on=#000000 off=#fff") == nil)
		#expect(DeviceModelScreenColors(screen: "on=#000000 off=999999") == nil)
		// UInt32(radix:) would accept a sign.
		#expect(DeviceModelScreenColors(screen: "on=#000000 off=#+00000") == nil)
	}

	@Test("A real USDZ with a screen string yields its colors")
	func readsFixture() throws {
		let url = try #require(Bundle(for: ScreenColorsBundleMarker.self).url(forResource: "ScreenColorsEink", withExtension: "usdz"))
		// Built by 3d-assets with: panel=eink light=#dbeeff on=#000000 off=#999999
		let colors = try #require(DeviceModelScreenColors(inUSDZ: url))
		#expect(colors.on == .black)
		#expect(colors.off == RGB(red: 0x99, green: 0x99, blue: 0x99))
	}

	@Test("A model without a screen string, or a file that isn't a model, yields nil")
	func noColors() throws {
		let banana = try #require(Bundle.main.url(forResource: "banana_for_scale", withExtension: "usdz"))
		#expect(DeviceModelScreenColors(inUSDZ: banana) == nil)
		#expect(DeviceModelScreenColors(inUSDZ: URL(fileURLWithPath: "/nonexistent/model.usdz")) == nil)
	}
}
