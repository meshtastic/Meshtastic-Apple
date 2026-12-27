//
//  Im4ImageTests.swift
//  MeshtasticTests
//

import CoreGraphics
import Foundation
import Kim4
import Testing

@testable import Meshtastic

@Suite struct Im4ImageTests {

	/// A radar picture from kim4's tests: transparent at (0, 0), green at (11, 0), yellow at (11, 31).
	/// Fails if the raster draws upside down, swaps red and blue, or paints its transparent cells.
	@Test func rasterDrawsUprightInItsOwnColors() throws {
		let digits = Array(Self.radar)
		let data = Data(stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) })
		let document = try #require(Im4.shared.decode(data: data).documentOrNull)
		var bytes = [UInt8](repeating: 0, count: 32 * 32 * 4)
		try bytes.withUnsafeMutableBytes { buffer in
			let context = try #require(CGContext(
				data: buffer.baseAddress, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32 * 4,
				space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
			))
			context.translateBy(x: 0, y: 32)
			context.scaleBy(x: 1, y: -1)
			Im4Drawing(document: document).draw(in: context, scale: 1)
		}
		func rgba(_ x: Int, _ y: Int) -> [UInt8] {
			Array(bytes[(y * 32 + x) * 4..<(y * 32 + x) * 4 + 4])
		}
		#expect(rgba(0, 0) == [0, 0, 0, 0])
		#expect(rgba(11, 0) == [0, 221, 0, 255])
		#expect(rgba(11, 31) == [255, 238, 0, 255])
	}

	private static let radar = """
		07bede090207c9270a0000d094021a000100c01ff0011a812933111416b2a06b2cc598013204c854\
		3a82d940800a5000d04836940490907034fbc49b47e663707ad9c3bdccf502d2c5250eecc079d8e5\
		98cba59d4eefbc3a5ef54a3d79f1e055efb244640890a974043309a0aae81c624968b2010488b789\
		17000e631024601078de2be74b731782000101dacfefd77e1010a0000227070408400820080202c1\
		833f3f5f44bb5dd2ed5b00
		"""
}
