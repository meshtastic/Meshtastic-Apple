//
//  ImageGeometry.swift
//  Meshtastic
//
//  Where an item is, and what moving its handles does to it. All in sketch units.
//

import CoreGraphics
import CoreText
import Foundation

extension SketchItem.Label {
	static let sizeRange: ClosedRange<CGFloat> = 12...72
	/// Where the Add text button puts a caption, in from the edge its alignment names.
	static let margin: CGFloat = 16

	private static func attributed(_ text: String, fontSize: CGFloat) -> NSAttributedString {
		let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil) ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
		return NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
	}

	static func width(of text: String, fontSize: CGFloat) -> CGFloat {
		CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed(text, fontSize: fontSize)), nil, nil, nil))
	}

	/// The height of `text` wrapped to `width`, with kim4's line height of 1.25 font sizes.
	static func height(of text: String, fontSize: CGFloat, width: CGFloat) -> CGFloat {
		let typesetter = CTTypesetterCreateWithAttributedString(attributed(text, fontSize: fontSize))
		var start = 0
		var lines = 0
		while start < text.utf16.count {
			start += max(CTTypesetterSuggestLineBreak(typesetter, start, Double(width)), 1)
			lines += 1
		}
		return CGFloat(max(lines, 1)) * fontSize * 1.25
	}

	/// How wide the text may run before it wraps.
	func wrapWidth(in canvas: CGSize) -> CGFloat {
		boxWidth ?? max(canvas.width - origin.x, 1)
	}

	func frame(in canvas: CGSize) -> CGRect {
		let wrap = wrapWidth(in: canvas)
		let width = boxWidth ?? min(Self.width(of: text, fontSize: fontSize).rounded(.up), wrap)
		return CGRect(origin: origin, size: CGSize(width: width, height: Self.height(of: text, fontSize: fontSize, width: wrap)))
	}

	/// The point of the box that `alignment` holds still: its top left, top middle or top right.
	func anchor(for alignment: ComposeAlignment, in canvas: CGSize) -> CGPoint {
		let width = frame(in: canvas).width
		switch alignment {
		case .left: return origin
		case .center: return CGPoint(x: origin.x + width / 2, y: origin.y)
		case .right: return CGPoint(x: origin.x + width, y: origin.y)
		}
	}

	static func isLight(_ argb: UInt32) -> Bool {
		let red = Double((argb >> 16) & 0xFF), green = Double((argb >> 8) & 0xFF), blue = Double(argb & 0xFF)
		return 0.299 * red + 0.587 * green + 0.114 * blue > 140
	}
}

extension SketchItem {
	/// Resizing by hand makes nothing smaller than this.
	static let minimumSize: CGFloat = 8

	var label: Label? {
		if case let .label(label) = shape { return label }
		return nil
	}

	var lineWidth: CGFloat? {
		switch shape {
		case let .stroke(_, width, _), let .line(_, _, width, _), let .box(_, width, _, _): return width
		case .label: return nil
		}
	}

	var isFilled: Bool? {
		switch shape {
		case let .stroke(_, _, filled), let .box(_, _, filled, _): return filled
		case .line, .label: return nil
		}
	}

	/// The rectangle the handles sit on.
	func frame(in canvas: CGSize) -> CGRect {
		switch shape {
		case let .stroke(points, _, _): return Self.bounds(points)
		case let .line(from, to, _, _): return Self.bounds([from, to])
		case let .box(rect, _, _, _): return rect
		case let .label(label): return label.frame(in: canvas)
		}
	}

	/// The rectangle around what is drawn: a shape with its stroke and arrow head, a caption with its background.
	func drawnFrame(in canvas: CGSize) -> CGRect {
		let half = (lineWidth ?? 0) / 2
		var frame = frame(in: canvas)
		if let label {
			// Glyphs reach below the lines' height once the encoder has moved the text to whole cells.
			// Not past the image, where the handle could not be taken hold of.
			frame.size.height = min(frame.height + label.fontSize * 0.25, max(frame.height, canvas.height - frame.minY))
		}
		if case let .line(from, to, width, arrow) = shape, arrow {
			// kim4's arrow head: two strokes 3 widths long, 150 degrees from the direction of travel.
			let angle = atan2(to.y - from.y, to.x - from.x)
			let head = [CGFloat.pi * 5 / 6, -CGFloat.pi * 5 / 6].map {
				CGPoint(x: to.x + 3 * width * cos(angle + $0), y: to.y + 3 * width * sin(angle + $0))
			}
			frame = Self.bounds([from, to] + head)
		}
		return frame.insetBy(dx: -half, dy: -half)
	}

	/// The ends of a line, the corners of a box or stroke, the bottom right corner of a caption.
	func handles(in canvas: CGSize) -> [CGPoint] {
		if case let .line(from, to, _, _) = shape { return [from, to] }
		return corners(of: drawnFrame(in: canvas))
	}

	/// Top left, top right, bottom left, bottom right; a caption has the last only.
	private func corners(of frame: CGRect) -> [CGPoint] {
		let bottomRight = CGPoint(x: frame.maxX, y: frame.maxY)
		if label != nil { return [bottomRight] }
		return [
			CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
			CGPoint(x: frame.minX, y: frame.maxY), bottomRight
		]
	}

	/// The item with handle `index` moved by `offset`.
	func movingHandle(_ index: Int, by offset: CGSize, in canvas: CGSize) -> SketchItem {
		// The points that move, which a shape's handles sit half a stroke outside.
		let handles: [CGPoint]
		if case let .line(from, to, _, _) = shape {
			handles = [from, to]
		} else {
			handles = corners(of: frame(in: canvas))
		}
		guard handles.indices.contains(index) else { return self }
		let corner = handles[index]
		let point = CGPoint(x: corner.x + offset.width, y: corner.y + offset.height)
		var item = self
		switch shape {
		case let .line(from, to, width, arrow):
			let fixed = index == 0 ? to : from
			var end = point
			let length = hypot(end.x - fixed.x, end.y - fixed.y)
			if length < Self.minimumSize {
				let along = length > 0 ? end : corner
				let distance = max(hypot(along.x - fixed.x, along.y - fixed.y), .ulpOfOne)
				end = CGPoint(
					x: fixed.x + (along.x - fixed.x) / distance * Self.minimumSize,
					y: fixed.y + (along.y - fixed.y) / distance * Self.minimumSize
				)
			}
			item.shape = .line(from: index == 0 ? end : from, to: index == 0 ? to : end, width: width, arrow: arrow)
		case let .box(_, width, filled, ellipse):
			let fixed = handles[3 - index]
			let right: CGFloat = index % 2 == 0 ? -1 : 1
			let down: CGFloat = index < 2 ? -1 : 1
			let size = CGSize(
				width: max((point.x - fixed.x) * right, Self.minimumSize),
				height: max((point.y - fixed.y) * down, Self.minimumSize)
			)
			let rect = CGRect(
				x: right > 0 ? fixed.x : fixed.x - size.width, y: down > 0 ? fixed.y : fixed.y - size.height,
				width: size.width, height: size.height
			)
			item.shape = .box(rect, width: width, filled: filled, ellipse: ellipse)
		case let .stroke(points, width, filled):
			let fixed = handles[3 - index]
			let factor = smallestAllowed(Self.along(point, from: fixed, to: corner), in: canvas)
			item.shape = .stroke(points: points.map { Self.scale($0, by: factor, about: fixed) }, width: width, filled: filled)
		case var .label(label):
			let factor = Self.along(point, from: label.origin, to: corner)
			let size = min(max(label.fontSize * factor, Label.sizeRange.lowerBound), Label.sizeRange.upperBound)
			label.boxWidth = label.boxWidth.map { $0 * size / label.fontSize }
			label.fontSize = size
			item.shape = .label(label)
		}
		return item
	}

	/// The item made `factor` times the size, about its middle.
	func scaled(by factor: CGFloat, in canvas: CGSize) -> SketchItem {
		guard factor != 1 else { return self }
		let frame = frame(in: canvas)
		let middle = CGPoint(x: frame.midX, y: frame.midY)
		var item = self
		switch shape {
		case let .line(from, to, width, arrow):
			let length = hypot(to.x - from.x, to.y - from.y)
			let factor = max(factor, min(1, Self.minimumSize / max(length, .ulpOfOne)))
			item.shape = .line(
				from: Self.scale(from, by: factor, about: middle), to: Self.scale(to, by: factor, about: middle),
				width: width, arrow: arrow
			)
		case let .box(rect, width, filled, ellipse):
			let size = CGSize(
				width: max(rect.width * factor, Self.minimumSize), height: max(rect.height * factor, Self.minimumSize)
			)
			let scaled = CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height)
			item.shape = .box(scaled, width: width, filled: filled, ellipse: ellipse)
		case let .stroke(points, width, filled):
			let factor = smallestAllowed(factor, in: canvas)
			item.shape = .stroke(points: points.map { Self.scale($0, by: factor, about: middle) }, width: width, filled: filled)
		case var .label(label):
			let size = min(max(label.fontSize * factor, Label.sizeRange.lowerBound), Label.sizeRange.upperBound)
			label.boxWidth = label.boxWidth.map { $0 * size / label.fontSize }
			label.fontSize = size
			let after = label.frame(in: canvas)
			label.origin.x += middle.x - after.midX
			label.origin.y += middle.y - after.midY
			item.shape = .label(label)
		}
		return item
	}

	/// A stroke scales evenly, so its longer side is what may not go under the minimum.
	private func smallestAllowed(_ factor: CGFloat, in canvas: CGSize) -> CGFloat {
		let frame = frame(in: canvas)
		let longer = max(frame.width, frame.height)
		guard longer > 0 else { return 1 }
		return max(factor, min(1, Self.minimumSize / longer))
	}

	/// How far `point` is along the way from `start` to `end`, 1 being at `end`.
	private static func along(_ point: CGPoint, from start: CGPoint, to end: CGPoint) -> CGFloat {
		let way = CGSize(width: end.x - start.x, height: end.y - start.y)
		let squared = way.width * way.width + way.height * way.height
		guard squared > 0 else { return 1 }
		return ((point.x - start.x) * way.width + (point.y - start.y) * way.height) / squared
	}

	private static func scale(_ point: CGPoint, by factor: CGFloat, about center: CGPoint) -> CGPoint {
		CGPoint(x: center.x + (point.x - center.x) * factor, y: center.y + (point.y - center.y) * factor)
	}

	private static func bounds(_ points: [CGPoint]) -> CGRect {
		guard let first = points.first else { return .zero }
		var minimum = first
		var maximum = first
		for point in points {
			minimum = CGPoint(x: min(minimum.x, point.x), y: min(minimum.y, point.y))
			maximum = CGPoint(x: max(maximum.x, point.x), y: max(maximum.y, point.y))
		}
		return CGRect(x: minimum.x, y: minimum.y, width: maximum.x - minimum.x, height: maximum.y - minimum.y)
	}
}
