//
//  Im4ImageView.swift
//  Meshtastic
//

import CoreText
import Kim4
import SwiftUI

/// An im4 image, scaled to the width it is given.
struct Im4ImageView: View {
	private let result: Im4Result
	private let drawing: Im4Drawing?

	init(result: Im4Result) {
		self.result = result
		drawing = result.documentOrNull.map { Im4Drawing(document: $0) }
	}

	init(data: Data) {
		self.init(result: Im4.shared.decode(data: data))
	}

	var body: some View {
		if let drawing {
			image(drawing)
		} else if result is Im4ResultUnsupported {
			fallback("Unsupported image format")
		} else {
			fallback("Unable to display image")
		}
	}

	private func image(_ drawing: Im4Drawing) -> some View {
		let width = CGFloat(drawing.document.width)
		let texts = drawing.document.texts
		return Canvas { context, size in
			context.withCGContext { drawing.draw(in: $0, scale: size.width / width) }
		}
		.aspectRatio(width / CGFloat(drawing.document.height), contentMode: .fit)
		.accessibilityElement()
		.accessibilityLabel(texts.isEmpty ? Text("Image") : Text(verbatim: texts.joined(separator: ", ")))
		.accessibilityAddTraits(.isImage)
	}

	private func fallback(_ message: LocalizedStringKey) -> some View {
		Label(message, systemImage: "photo")
			.font(.footnote)
			.foregroundStyle(.secondary)
	}
}

/// Draws an im4 document with Core Graphics.
struct Im4Drawing {
	let document: Im4Document
	private let figures: [(figure: Im4Figure, image: CGImage?)]

	init(document: Im4Document) {
		self.document = document
		figures = document.figures.map { ($0, ($0 as? Im4Raster).flatMap { Self.image($0) }) }
	}

	/// Draws into `context`, whose origin is at the top left, with each cell `scale` units across.
	func draw(in context: CGContext, scale: CGFloat) {
		context.saveGState()
		defer { context.restoreGState() }
		context.scaleBy(x: scale, y: scale)
		let canvas = CGRect(x: 0, y: 0, width: Int(document.width), height: Int(document.height))
		context.clip(to: canvas)
		context.setLineCap(.square)
		context.setLineJoin(.miter)
		context.setMiterLimit(4)
		if document.backgroundArgb != 0 {
			context.setFillColor(Self.color(document.backgroundArgb))
			context.fill(canvas)
		}
		for (figure, image) in figures {
			switch figure {
			case let shape as Im4Shape:
				draw(shape, in: context)
			case let raster as Im4Raster:
				if let image { draw(image, of: raster, in: context) }
			case let text as Im4Text:
				draw(text, in: context)
			default:
				break
			}
		}
	}

	private func draw(_ shape: Im4Shape, in context: CGContext) {
		let sink = PathSink()
		shape.trace(sink: sink)
		if shape.fillArgb != 0 {
			context.setFillColor(Self.color(shape.fillArgb))
			context.addPath(sink.path)
			context.fillPath()
		}
		if shape.strokeArgb != 0 {
			context.setStrokeColor(Self.color(shape.strokeArgb))
			context.setLineWidth(CGFloat(shape.strokeWidth))
			context.addPath(sink.path)
			context.strokePath()
		}
	}

	private func draw(_ image: CGImage, of raster: Im4Raster, in context: CGContext) {
		context.saveGState()
		context.interpolationQuality = .none
		context.setShouldAntialias(false)
		// Core Graphics draws images bottom up.
		context.translateBy(x: CGFloat(raster.x), y: CGFloat(raster.y + raster.height))
		context.scaleBy(x: 1, y: -1)
		context.draw(image, in: CGRect(x: 0, y: 0, width: Int(raster.width), height: Int(raster.height)))
		context.restoreGState()
	}

	private func draw(_ text: Im4Text, in context: CGContext) {
		var attributes: [NSAttributedString.Key: Any] = [
			NSAttributedString.Key(kCTFontAttributeName as String): Self.font(text, size: Self.typesetSize)
		]
		if text.glyphArgb != 0 {
			attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = Self.color(text.glyphArgb)
		}
		func typeset(_ string: String) -> CTLine {
			CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
		}
		// The system font spaces small sizes wider, so a font a few cells tall would wrap lines that fit when composed.
		let shrink = CGFloat(text.fontSize) / Self.typesetSize
		let layout = text.layout { string in
			KotlinFloat(value: Float(CTLineGetTypographicBounds(typeset(string), nil, nil, nil) * Double(shrink)))
		}
		if text.boxArgb != 0 {
			context.setFillColor(Self.color(text.boxArgb))
			context.fill(CGRect(x: CGFloat(text.x), y: CGFloat(text.y), width: CGFloat(text.boxWidth), height: CGFloat(layout.boxHeight)))
		}
		guard text.glyphArgb != 0 else { return }
		for line in layout.lines {
			context.saveGState()
			context.translateBy(x: CGFloat(line.x), y: CGFloat(line.baseline))
			context.scaleBy(x: shrink, y: shrink)
			context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
			context.textPosition = .zero
			CTLineDraw(typeset(line.text), context)
			context.restoreGState()
		}
	}

	/// The point size text is shaped at, before it is scaled to its size in cells.
	private static let typesetSize: CGFloat = 100

	private static func font(_ text: Im4Text, size: CGFloat) -> CTFont {
		let base: CTFont
		if text.fontFamily == .serif {
			base = CTFontCreateWithName("Times New Roman" as CFString, size, nil)
		} else if text.fontFamily == .monospace {
			base = CTFontCreateWithName("Menlo" as CFString, size, nil)
		} else {
			base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
		}
		var traits: CTFontSymbolicTraits = []
		if text.bold { traits.insert(.traitBold) }
		if text.italic { traits.insert(.traitItalic) }
		return CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, [.traitBold, .traitItalic]) ?? base
	}

	private static func image(_ raster: Im4Raster) -> CGImage? {
		let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
		guard let provider = CGDataProvider(data: raster.argbData() as CFData),
			  let space = CGColorSpace(name: CGColorSpace.sRGB)
		else { return nil }
		return CGImage(
			width: Int(raster.width), height: Int(raster.height), bitsPerComponent: 8, bitsPerPixel: 32,
			bytesPerRow: Int(raster.width) * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
			provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
		)
	}

	private static func color(_ argb: Int32) -> CGColor {
		let value = UInt32(bitPattern: argb)
		return CGColor(
			srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
			green: CGFloat((value >> 8) & 0xFF) / 255,
			blue: CGFloat(value & 0xFF) / 255,
			alpha: CGFloat(value >> 24) / 255
		)
	}
}

/// Collects a kim4 outline as a Core Graphics path.
private final class PathSink: Im4PathSink {
	let path = CGMutablePath()

	func moveTo(x: Float, y: Float) {
		path.move(to: point(x, y))
	}

	func lineTo(x: Float, y: Float) {
		path.addLine(to: point(x, y))
	}

	func quadTo(controlX: Float, controlY: Float, x: Float, y: Float) {
		path.addQuadCurve(to: point(x, y), control: point(controlX, controlY))
	}

	// The signature is kim4's.
	// swiftlint:disable:next function_parameter_count
	func cubicTo(control1X: Float, control1Y: Float, control2X: Float, control2Y: Float, x: Float, y: Float) {
		path.addCurve(to: point(x, y), control1: point(control1X, control1Y), control2: point(control2X, control2Y))
	}

	func close() {
		path.closeSubpath()
	}

	private func point(_ x: Float, _ y: Float) -> CGPoint {
		CGPoint(x: CGFloat(x), y: CGFloat(y))
	}
}

// MARK: - Previews

// Packets from kim4: two recorded from real storms, two made to show every kind of figure, and two that cannot be drawn.

#Preview("Warning outline") {
	Im4ImageView(data: Data(im4Preview: """
		83fd25413fd3464ec56baca5ae698b0b
		"""))
		.padding()
}

#Preview("Radar") {
	Im4ImageView(data: Data(im4Preview: """
		07bede090207c9270a0000d094021a000100c01ff0011a812933111416b2a06b2cc598013204c854\
		3a82d940800a5000d04836940490907034fbc49b47e663707ad9c3bdccf502d2c5250eecc079d8e5\
		98cba59d4eefbc3a5ef54a3d79f1e055efb244640890a974043309a0aae81c624968b2010488b789\
		17000e631024601078de2be74b731782000101dacfefd77e1010a0000227070408400820080202c1\
		833f3f5f44bb5dd2ed5b00
		"""))
		.padding()
}

#Preview("Shapes") {
	Im4ImageView(data: Data(im4Preview: """
		07ffd7bb0dc1be210a1e5ef1f00030fd5c2229221d14309084204e3f5e281aeaf725a5480706525c\
		148cf97d2e0900c031380f3929a3486ba9ca305af67040067f2f97084ada201c71311a94223dc162\
		b81e17f1fbd31f00804d72656ee2f74a8af0cdba9944598af410948325008cf091e009090003fca1\
		0d4a
		"""))
		.padding()
}

#Preview("Text") {
	Im4ImageView(data: Data(im4Preview: """
		833ffdf80746a231c30409e499c9c22159c66266c017952ba43ebf23e1ffa07f0026b007427f102b\
		fd07fe0370825d10fe4bb899294eff7fc03f30405b360622979ba320b9e43fe41f18aa2d5d1191c7\
		2d550aeebfb00b5a4d29d2ff01ffc080adc3a008fc554bc59857f0a820135408
		"""))
		.padding()
}

#Preview("Unsupported and invalid") {
	VStack(alignment: .leading) {
		Im4ImageView(data: Data([0x02]))
		Im4ImageView(data: Data())
	}
	.padding()
}

private extension Data {
	init(im4Preview hex: String) {
		let digits = Array(hex)
		self.init(stride(from: 0, to: digits.count - 1, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) })
	}
}
