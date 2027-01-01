//
//  BadgeRenderer.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/22/26.
//

import CoreGraphics
import Foundation

/// The B1's name tag for 50 x 70 mm die-cut labels, from meshtastic/labeltastic's
/// render_badge: landscape like a stick-on HELLO name tag, so it's drawn along the feed
/// (70 mm less 4 rows of slack, by the head's 384 dots) and turned a quarter to print. A
/// black band with a big word over a small line, the long name the full width under it, the
/// short name big beside the QR, and the node ID and the mark in a black strip along the
/// bottom.
enum BadgeRenderer {
	/// Labels from 60 mm long get the badge; shorter ones the landscape card.
	static let minimumLengthMM = 60
	static let height = 384

	/// The black band and strip are inset from the label's edges with rounded corners, so the
	/// white border around them stays even however the label sits on the head: 2 mm from the
	/// die-cut ends, where the gap sensor's slack lands, and 1 mm across, where the 48 mm head
	/// already leaves about 1 mm of the 50 mm stock blank.
	private static let endPx = 16
	private static let edgePx = 8
	private static let radiusPx: CGFloat = 14
	/// Text inside the black keeps this far from its rounded ends.
	private static let padPx = 12
	private static let bandPx = 84
	/// Largest size, and vertical center below the band's top.
	private static let headline = (size: 46, y: 30)
	/// White text on black fills in as the black spreads on thermal paper, so the small lines
	/// are set no smaller than 26 dots (about 3 mm), where the bold face's strokes stay open.
	private static let subline = (size: 26, y: 66)
	private static let stripTextPx = 28
	/// The full-width line under the band.
	private static let topLinePx = 50
	private static let topLineSize = (start: 42, minSize: 18)
	private static let stripPx = 38
	private static let logoPx = 22
	/// The QR fills the body between the top line and the strip less this above and below:
	/// 190 dots, which gives every QR version the same dots per module as the uninset badge's
	/// 194 (4 for a keyed contact, as on the 30 mm card).
	private static let qrInsetPx = 3
	private static let gapPx = 12
	static let qrSide = height - 2 * edgePx - bandPx - topLinePx - stripPx - 2 * qrInsetPx

	static func isBadge(lengthDots: Int) -> Bool {
		lengthDots >= NameTagRenderer.lengthDots(millimeters: minimumLengthMM)
	}

	/// The name tag: HELLO / MY NODE IS, the long name, the short name as big as it fits beside
	/// the contact QR, and the node ID.
	static func image(for content: NameTagContent, lengthDots: Int) -> CGImage? {
		guard let badge = Badge(
			width: lengthDots,
			headline: String(localized: "HELLO", comment: "Printed 50 × 70 badge header, the big word over MY NODE IS"),
			subline: String(localized: "MY NODE IS", comment: "Printed 50 × 70 badge header, the line under HELLO"),
			topLine: longName(content),
			strip: [content.nodeID]
		) else { return nil }
		// 4 dots per module, trimming the long name in the payload only, as labeltastic does.
		if let modules = NameTagRenderer.qrModules(for: content, maxSide: qrSide, minModule: 4) {
			badge.drawQR(modules)
		}
		badge.stack([badge.nameLines(shortName(content), start: 110, wrap: Wrap(below: 44, start: 64, minSize: 40))])
		return badge.canvas.image()
	}

	/// The connect label: SCAN / TO CONNECT, the long name, the short name with how scanning
	/// connects under it beside the connect link's QR, and the node ID.
	static func connectImage(for connect: ConnectLabelContent, includingPIN: Bool, lengthDots: Int) throws -> CGImage? {
		// 2 dots per module is the floor for scanning, as on the card; drawQR uses more when they fit.
		try connect.checkQRFits(side: qrSide, includingPIN: includingPIN)
		guard let modules = NameTagRenderer.qrMatrix(connect.urlString(includingPIN: includingPIN)) else { return nil }
		let content = connect.nameTag(includingPIN: includingPIN)
		guard let badge = Badge(
			width: lengthDots,
			headline: String(localized: "SCAN", comment: "Printed 50 × 70 connect badge header, the big word over TO CONNECT"),
			subline: String(localized: "TO CONNECT", comment: "Printed 50 × 70 connect badge header, the line under SCAN"),
			topLine: longName(content),
			strip: [content.nodeID]
		) else { return nil }
		badge.drawQR(modules)
		let how = badge.canvas.first(of: connect.transportLines(includingPIN: includingPIN), fitting: badge.room, size: 16) ?? ""
		badge.stack([
			badge.nameLines(shortName(content), start: 96, wrap: Wrap(below: 40, start: 56, minSize: 36)),
			badge.nameLines(how, start: 20, wrap: Wrap(below: 0, start: 20, minSize: 12))
		])
		return badge.canvas.image()
	}

	/// The channel label: JOIN / MY MESH, region and preset, the channel's name big beside the
	/// QR, and what scanning does in the strip.
	static func channelImage(for content: ChannelLabelContent, lengthDots: Int) throws -> CGImage? {
		guard let modules = NameTagRenderer.qrMatrix(content.url) else { return nil }
		guard (modules.count + 2) * 2 <= qrSide else { throw ChannelLabelRenderer.Failure.qrTooBig }
		guard let badge = Badge(
			width: lengthDots,
			headline: String(localized: "JOIN", comment: "Printed 50 × 70 channel badge header, the big word over MY MESH"),
			subline: String(localized: "MY MESH", comment: "Printed 50 × 70 channel badge header, the line under JOIN"),
			topLine: content.radio,
			strip: [ChannelLabelRenderer.action(for: content)]
		) else { return nil }
		badge.drawQR(modules)
		badge.stack([badge.nameLines(NameTagCanvas.clean(content.title), start: 72, wrap: Wrap(below: 32, start: 44, minSize: 22))])
		return badge.canvas.image()
	}

	private static func shortName(_ content: NameTagContent) -> String {
		let short = NameTagCanvas.clean(content.shortName)
		return short.isEmpty ? String(content.nodeID.suffix(4)) : short
	}

	private static func longName(_ content: NameTagContent) -> String {
		let long = NameTagCanvas.clean(content.longName)
		return long.isEmpty ? "?" : long
	}

	/// When a name goes onto two lines: rather than shrink below `below`, it wraps, from
	/// `start` down to `minSize`.
	private struct Wrap {
		let below: Int
		let start: Int
		let minSize: Int
	}

	/// What every badge shares: the band, the full-width line under it, the strip with the
	/// mark, and the QR at the right of the body; the column left of it is for the big name.
	private final class Badge {
		let canvas: NameTagCanvas
		let bodyTop = edgePx + bandPx + topLinePx
		let bodyBottom = height - edgePx - stripPx
		let qrX: Int
		/// The width of the name column left of the QR.
		let room: Int

		init?(width: Int, headline: String, subline: String, topLine: String, strip: [String]) {
			guard let canvas = NameTagCanvas(width: width, height: height) else { return nil }
			self.canvas = canvas
			let right = width - endPx
			let fullRoom = right - endPx
			let innerRoom = fullRoom - 2 * padPx

			let bandBottom = edgePx + bandPx
			Self.fillRounded(canvas, CGRect(x: endPx, y: edgePx, width: fullRoom, height: bandPx))
			for (text, style) in [(headline, BadgeRenderer.headline), (subline, BadgeRenderer.subline)] {
				let (fitted, size) = canvas.fit(text, maxWidth: innerRoom, size: style.size, minSize: 12)
				canvas.drawCentered(fitted, centerX: width / 2, yCenter: edgePx + style.y, size: size, gray: 1)
			}

			let stripTop = height - edgePx - stripPx
			let stripY = stripTop + stripPx / 2
			Self.fillRounded(canvas, CGRect(x: endPx, y: stripTop, width: fullRoom, height: stripPx))
			let logoWidth = canvas.drawMark(height: logoPx, right: right - padPx, bottom: stripY - logoPx / 2 + logoPx, gray: 1)
			let stripRoom = innerRoom - logoWidth - 12
			if let text = canvas.first(of: strip, fitting: stripRoom, size: 16) {
				let (fitted, size) = canvas.fit(text, maxWidth: stripRoom, size: stripTextPx, minSize: 12)
				canvas.draw(fitted, x: endPx + padPx, yCenter: stripY, size: size, gray: 1)
			}

			let (top, topSize) = canvas.fit(topLine, maxWidth: fullRoom, size: topLineSize.start, minSize: topLineSize.minSize)
			canvas.drawCentered(top, centerX: width / 2, yCenter: bandBottom + topLinePx / 2 + 2, size: topSize)

			qrX = width - endPx - qrSide
			room = qrX - gapPx - endPx
		}

		private static func fillRounded(_ canvas: NameTagCanvas, _ rect: CGRect) {
			canvas.context.setFillColor(gray: 0, alpha: 1)
			canvas.context.addPath(CGPath(roundedRect: rect, cornerWidth: radiusPx, cornerHeight: radiusPx, transform: nil))
			canvas.context.fillPath()
		}

		/// A name's lines and size: one line, or two rather than one smaller than `wrap.below`.
		func nameLines(_ text: String, start: Int, wrap: Wrap) -> (lines: [String], size: Int) {
			let (fitted, size) = canvas.fit(text, maxWidth: room, size: start, minSize: wrap.minSize)
			if size < wrap.below, let (pair, lineSize) = canvas.wrapTwo(text, width: room, start: wrap.start, minSize: wrap.minSize) {
				return ([pair.0, pair.1], lineSize)
			}
			return ([fitted], size)
		}

		/// Blocks of lines centered as one in the name column: 4 dots between lines, 10
		/// between blocks.
		func stack(_ blocks: [(lines: [String], size: Int)]) {
			let heights = blocks.map { $0.lines.count * $0.size + ($0.lines.count - 1) * 4 }
			let total = heights.reduce(0, +) + 10 * (blocks.count - 1)
			var y = bodyTop + (bodyBottom - bodyTop - total) / 2
			for block in blocks {
				for line in block.lines {
					canvas.drawCentered(line, centerX: endPx + room / 2, yCenter: y + block.size / 2, size: block.size)
					y += block.size + 4
				}
				y += 6
			}
		}

		func drawQR(_ modules: [[Bool]]) {
			canvas.drawQR(modules, x: qrX, y: bodyTop + qrInsetPx, side: qrSide)
		}
	}
}
