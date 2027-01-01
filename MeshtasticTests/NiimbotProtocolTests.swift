//
//  NiimbotProtocolTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 11/25/26.
//

import CoreGraphics
import Foundation
import MeshtasticProtobufs
import Testing
@testable import Meshtastic

/// The expected bytes come from labeltastic's vendored niimprint encoder, which prints on a
/// D110, run over the same pattern.
@Suite("Niimbot protocol")
struct NiimbotProtocolTests {

	private func hex(_ bytes: [UInt8]) -> String {
		bytes.map { String(format: "%02x", $0) }.joined()
	}

	@Test("Packets frame and checksum as the printer expects")
	func framing() {
		#expect(hex(NiimbotPacket(0xC1, [0x01]).bytes) == "5555c10101c1aaaa")
		let dimension: [UInt8] = [0x00, 0xEC, 0x00, 0x60, 0x00, 0x01, 0, 0, 0, 0, 0, 0, 0]
		#expect(hex(NiimbotPacket(0x13, dimension).bytes) == "5555130d00ec006000010000000000000093aaaa")
		let start: [UInt8] = [0x00, 0x01, 0, 0, 0, 0, 0, 0, 0]
		#expect(hex(NiimbotPacket(0x01, start).bytes) == "5555010900010000000000000009aaaa")
	}

	@Test("Rows encode byte for byte as labeltastic's encoder does")
	func rows() {
		var bitmap = LabelBitmap(width: 96, height: 8)
		for x in 0..<96 { bitmap.setInk(x: x, y: 0) }  // a full row: 32 dots per third
		bitmap.setInk(x: 0, y: 4)  // one dot in the first third
		for y in 5...6 {  // two identical rows: dots in the second and third thirds
			for x in [40, 41, 95] { bitmap.setInk(x: x, y: y) }
		}
		let packets = NiimbotImageEncoder.packets(for: bitmap).map { hex($0.bytes) }
		#expect(packets == [
			"55558512000020202001ffffffffffffffffffffffffb6aaaa",
			"5555840300010385aaaa",
			"5555851200040100000180000000000000000000000013aaaa",
			"555585120005000201020000000000c000000000000152aaaa",
			"5555840300070181aaaa"
		])
	}

	@Test("The parser splits, joins and skips noise between packets")
	func parsing() {
		var parser = NiimbotPacketParser()
		let a = NiimbotPacket(0xC2, [0x01]).bytes, b = NiimbotPacket(0xDD, [1, 2, 3]).bytes
		#expect(parser.append([0x00, 0x13] + Array(a.prefix(3))).isEmpty)  // noise, then half a packet
		let joined = parser.append(Array(a.dropFirst(3)) + b)
		#expect(joined == [NiimbotPacket(0xC2, [0x01]), NiimbotPacket(0xDD, [1, 2, 3])])
		var corrupt = NiimbotPacket(0xC2, [0x01]).bytes
		corrupt[5] ^= 0xFF  // bad checksum: dropped
		#expect(parser.append(corrupt).isEmpty)
	}

	@Test("A reading-orientation picture turns a quarter clockwise onto the head")
	func rotation() throws {
		// 4 wide x 2 tall, ink only at the top-left pixel.
		var pixels: [UInt8] = [0, 255, 255, 255, 255, 255, 255, 255]
		let context = try #require(CGContext(
			data: &pixels, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 4,
			space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
		let image = try #require(context.makeImage())
		let bitmap = try #require(LabelBitmap(readingOrientation: image, headDots: 8))
		#expect(bitmap.width == 8 && bitmap.height == 4)
		// Top-left of the picture lands at the first row, at the far side of the centred
		// 2-dot strip: x = inset (3) + height - 1 - 0 = 4.
		var inked: [(Int, Int)] = []
		for y in 0..<bitmap.height { for x in 0..<bitmap.width where bitmap.isInk(x: x, y: y) { inked.append((x, y)) } }
		#expect(inked.count == 1)
		#expect(inked.first?.0 == 4 && inked.first?.1 == 0)
	}

	@Test("An across-the-head picture prints as drawn, centered on the head")
	func acrossHead() throws {
		var pixels: [UInt8] = [0, 255, 255, 255, 255, 255, 255, 255]
		let context = try #require(CGContext(
			data: &pixels, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 4,
			space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
		let image = try #require(context.makeImage())
		let bitmap = try #require(LabelBitmap(acrossHead: image, headDots: 8))
		#expect(bitmap.width == 8 && bitmap.height == 2)
		var inked: [(Int, Int)] = []
		for y in 0..<bitmap.height { for x in 0..<bitmap.width where bitmap.isInk(x: x, y: y) { inked.append((x, y)) } }
		// Top-left of the picture, 2 dots in from the head's edge.
		#expect(inked.count == 1)
		#expect(inked.first?.0 == 2 && inked.first?.1 == 0)
		#expect(LabelBitmap(acrossHead: image, headDots: 2) == nil)
	}

	@Test("Printers are told apart by their advertised names")
	func models() {
		#expect(LabelPrinterModel(peripheralName: "B1-H123456789") == .b1)
		#expect(LabelPrinterModel(peripheralName: "D110-H12345678") == .d110)
		#expect(LabelPrinterModel(peripheralName: "B18-1234") == .d110)
		#expect(LabelPrinterModel(peripheralName: nil) == .d110)
		#expect(LabelPrinterModel.b1.minimumProtocolVersion == 3)
	}

	@Test("The B1 card fills the head and a 30 mm label, and its rows carry dot counts")
	func card() throws {
		let content = NameTagContent(shortName: "2a80", longName: "Meshtastic 2a80", nodeID: "!ae024fd7") { _ in
			"https://meshtastic.org/v/#CgkNt__24FPGlRIRTWVzaHRhc3RpYyAyYTgwGgQyYTgw"
		}
		let image = try #require(NameTagRenderer.cardImage(for: content))
		#expect(image.width == 384 && image.height == 236)
		let bitmap = try #require(LabelBitmap(acrossHead: image, headDots: LabelPrinterModel.b1.headDots))
		let inked = NiimbotImageEncoder.packets(for: bitmap).filter { $0.bytes[2] == 0x85 }
		#expect(!inked.isEmpty)
		// Every inked row reports its dots in thirds of the head; all zeros would print blank.
		#expect(inked.allSatisfy { $0.bytes[6] != 0 || $0.bytes[7] != 0 || $0.bytes[8] != 0 })
	}

	@Test("50 × 70 B1 labels get the upright badge, 30 mm the card")
	func badgeLength() {
		#expect(LabelPrinterModel.b1.lengthsMM == [30, 70])
		#expect(BadgeRenderer.isBadge(lengthDots: NameTagRenderer.lengthDots(millimeters: 70)))
		#expect(LabelPrinterModel.b1.printsAlongFeed(lengthMM: 70))
		#expect(!LabelPrinterModel.b1.printsAlongFeed(lengthMM: 30))
		#expect(!BadgeRenderer.isBadge(lengthDots: NameTagRenderer.lengthDots(millimeters: 30)))
	}

	@Test("The 50 × 70 badge is landscape, turns onto the head, and its rows carry dot counts")
	func badge() throws {
		let content = NameTagContent(shortName: "2a80", longName: "Mount Washington Packet Gateway Relay", nodeID: "!ae024fd7") { _ in
			"https://meshtastic.org/v/#CgkNt__24FPGlRIRTWVzaHRhc3RpYyAyYTgwGgQyYTgw"
		}
		let length = NameTagRenderer.lengthDots(millimeters: 70)
		let image = try #require(BadgeRenderer.image(for: content, lengthDots: length))
		#expect(image.width == 556 && image.height == 384)
		let bitmap = try #require(LabelBitmap(readingOrientation: image, headDots: LabelPrinterModel.b1.headDots))
		#expect(bitmap.width == 384 && bitmap.height == 556)
		// No ink, black band and strip included, within 2 mm of either die-cut end or 1 mm of
		// the label's long edges, so the white border is even however the label sits. Turned a
		// quarter clockwise, the label's row y is head column 383 - y and its column x feed row x.
		var inkOutside = 0
		for x in 0..<bitmap.width {
			for y in 0..<bitmap.height where bitmap.isInk(x: x, y: y) && !((8..<376).contains(x) && (16..<540).contains(y)) {
				inkOutside += 1
			}
		}
		#expect(inkOutside == 0)
		// The band is black inside it.
		#expect(bitmap.isInk(x: 383 - 50, y: 20))
		let inked = NiimbotImageEncoder.packets(for: bitmap).filter { $0.bytes[2] == 0x85 }
		#expect(!inked.isEmpty)
		#expect(inked.allSatisfy { $0.bytes[6] != 0 || $0.bytes[7] != 0 || $0.bytes[8] != 0 })
	}

	@Test("The connect and channel badges render on 50 × 70")
	func otherBadges() throws {
		let length = NameTagRenderer.lengthDots(millimeters: 70)
		var channelSet = ChannelSet()
		var settings = ChannelSettings()
		settings.name = "Seattle"
		channelSet.settings = [settings]
		let channel = ChannelLabelContent(url: "https://meshtastic.org/e/#CgcSAQE6AggNEg4IARAEOAFAA0gBUBVoAQ", channelSet: channelSet, replaces: false)
		let channelImage = try #require(try BadgeRenderer.channelImage(for: channel, lengthDots: length))
		#expect(channelImage.width == 556 && channelImage.height == 384)
		let connect = ConnectLabelContent(
			shortName: "🐛", longName: "Wandering Packet Goblin", nodeID: "!deadbeef",
			link: ConnectLink(address: .bluetooth("AA:BB:CC:DD:EE:FF"), pin: "123456"), network: .bluetooth
		)
		let connectImage = try #require(try BadgeRenderer.connectImage(for: connect, includingPIN: true, lengthDots: length))
		#expect(connectImage.width == 556 && connectImage.height == 384)
	}

	@Test("The largest contact a node can share still gets 3 dots per module on the B1 card")
	func cardQRWorstCase() throws {
		var node = NodeInfo()
		node.num = UInt32.max
		node.user.id = "!ffffffff"
		node.user.longName = String(repeating: "🛰️", count: 10)
		node.user.shortName = "🛰️"
		node.user.publicKey = Data(repeating: 0xff, count: 32)
		node.user.macaddr = Data(repeating: 0xff, count: 6)
		node.user.hwModel = .privateHw
		node.user.role = .routerLate
		node.user.isLicensed = true
		let content = NameTagContent(node: node)
		let modules = try #require(NameTagRenderer.qrModules(for: content, maxSide: NameTagRenderer.cardQRPx, minModule: 3))
		#expect(NameTagRenderer.cardQRPx / (modules.count + 2) >= 3)
	}
}
