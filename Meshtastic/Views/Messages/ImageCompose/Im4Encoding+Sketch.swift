//
//  Im4Encoding+Sketch.swift
//  Meshtastic
//
//  Every call into kim4's encoder.
//

import CoreGraphics
import Foundation
import Kim4

/// What one encode starts from.
struct ImageEncodeInput: Sendable {
	var items: [SketchItem]
	var canvas: CGSize
	var photo: PhotoPixels?
	/// The part of the photo that fills the canvas, in its pixels.
	var crop: CGRect
	var adjust: PhotoAdjust
	var look: ComposeLook
}

/// One encoding, as plain values.
struct EncodedImage: Sendable, Equatable {
	var data: Data
	var byteCount: Int
	var width: Int
	var height: Int
	/// How many colors the photo has, 0 without a photo.
	var colors: Int
	var look: ComposeLook
	var texts: [String] = []
}

/// How far an encode has got.
enum ImageEncodeUpdate: Sendable, Equatable {
	case pending
	case fits(EncodedImage, alternatives: [EncodedImage], refined: Bool)
	case tooBig(EncodedImage?)
}

enum ImageEncoder {
	static func maxBytes(direct: Bool, reply: Bool) -> Int {
		Int(Im4PacketBudget.shared.maxIm4Bytes(carrier: direct ? .authenticated : .signedbroadcast, reply: reply, base: false))
	}

	/// The results of encoding `input`, each better than the last. Ending the iteration abandons the encode.
	static func updates(for input: ImageEncodeInput, maxBytes: Int) -> AsyncStream<ImageEncodeUpdate> {
		AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
			let task = Task.detached(priority: .userInitiated) {
				await run(input, maxBytes: maxBytes) { continuation.yield($0) }
				continuation.finish()
			}
			continuation.onTermination = { _ in task.cancel() }
		}
	}

	private static func run(_ input: ImageEncodeInput, maxBytes: Int, publish: @Sendable (ImageEncodeUpdate) -> Void) async {
		let sketch = sketch(input.items, canvas: input.canvas, input: input)
		guard !sketch.isEmpty, !Task.isCancelled else { return }
		let options = Im4EncodeOptionsBuilder(maxBytes: Int32(maxBytes))
		options.look(look: input.look.im4)
		let handle = SessionHandle(Im4Encoder.shared.start(sketch: sketch, options: options.build()))
		await withTaskCancellationHandler {
			while !handle.session.isFinished && !Task.isCancelled {
				if handle.session.advance() { publish(update(handle.session)) }
				await Task.yield()
			}
		} onCancel: {
			handle.session.cancel()
		}
		// The last step can set isRefined without changing the result.
		if !Task.isCancelled { publish(update(handle.session)) }
	}

	/// The number of the topmost item within `slop` units of `point`.
	static func itemIndex(at point: CGPoint, in items: [SketchItem], canvas: CGSize, slop: CGFloat) -> Int? {
		let index = sketch(items, canvas: canvas).elementAt(x: Float(point.x), y: Float(point.y), slop: Float(slop))
		return index < 0 ? nil : Int(index)
	}

	static func bounds(of index: Int, in items: [SketchItem], canvas: CGSize) -> CGRect? {
		guard items.indices.contains(index) else { return nil }
		let bounds = sketch(items, canvas: canvas).boundsOf(index: Int32(index))
		return CGRect(
			x: CGFloat(bounds.left), y: CGFloat(bounds.top),
			width: CGFloat(bounds.right - bounds.left), height: CGFloat(bounds.bottom - bounds.top)
		)
	}

	/// Each item becomes one element, so an element's number is its item's index.
	private static func sketch(_ items: [SketchItem], canvas: CGSize, input: ImageEncodeInput? = nil) -> Im4Sketch {
		let builder = Im4SketchBuilder(width: Float(canvas.width), height: Float(canvas.height))
		if let input, let photo = input.photo {
			builder.photo(photo: photo.kept.value {
				Im4Photo.companion.fromData(data: photo.bgra, width: Int32(photo.width), height: Int32(photo.height))
			})
			builder.photoCrop(
				left: Float(input.crop.minX), top: Float(input.crop.minY),
				right: Float(input.crop.maxX), bottom: Float(input.crop.maxY)
			)
			builder.photoAdjust(brightness: input.adjust.brightness, contrast: input.adjust.contrast, saturation: input.adjust.saturation)
		}
		for item in items {
			add(item, to: builder)
		}
		return builder.build()
	}

	private static func add(_ item: SketchItem, to builder: Im4SketchBuilder) {
		let color = Int32(bitPattern: item.argb)
		switch item.shape {
		case let .stroke(points, width, filled):
			builder.beginStroke(argb: color, strokeWidth: Float(width))
			for point in points {
				builder.strokeTo(x: Float(point.x), y: Float(point.y))
			}
			if filled {
				builder.closeStroke(fillArgb: color)
			} else {
				builder.endStroke()
			}
		case let .line(from, to, width, arrow):
			if arrow {
				builder.arrow(x1: Float(from.x), y1: Float(from.y), x2: Float(to.x), y2: Float(to.y), argb: color, strokeWidth: Float(width))
			} else {
				builder.line(x1: Float(from.x), y1: Float(from.y), x2: Float(to.x), y2: Float(to.y), argb: color, strokeWidth: Float(width))
			}
		case let .box(rect, width, filled, ellipse):
			let fill = filled ? color : 0
			if ellipse {
				builder.ellipse(
					left: Float(rect.minX), top: Float(rect.minY), right: Float(rect.maxX), bottom: Float(rect.maxY),
					strokeArgb: color, fillArgb: fill, strokeWidth: Float(width)
				)
			} else {
				builder.rectangle(
					left: Float(rect.minX), top: Float(rect.minY), right: Float(rect.maxX), bottom: Float(rect.maxY),
					strokeArgb: color, fillArgb: fill, strokeWidth: Float(width)
				)
			}
		case let .label(label):
			if let boxWidth = label.boxWidth {
				builder.text(
					text: label.text, x: Float(label.origin.x), y: Float(label.origin.y), fontSize: Float(label.fontSize), argb: color,
					boxArgb: Int32(bitPattern: label.boxArgb), boxWidth: Float(boxWidth), align: label.alignment.im4
				)
			} else {
				builder.text(text: label.text, x: Float(label.origin.x), y: Float(label.origin.y), fontSize: Float(label.fontSize), argb: color)
			}
		}
	}

	private static func update(_ session: Im4EncodeSession) -> ImageEncodeUpdate {
		switch session.result {
		case let encoded as Im4EncodeResultEncoded:
			return .fits(image(encoded.encoding), alternatives: encoded.alternatives.map(image), refined: session.isRefined)
		case let tooBig as Im4EncodeResultTooBig:
			return .tooBig(tooBig.closest.map(image))
		default:
			return .pending
		}
	}

	private static func image(_ encoding: Im4Encoding) -> EncodedImage {
		EncodedImage(
			data: encoding.toData(),
			byteCount: Int(encoding.byteCount),
			width: Int(encoding.document.width),
			height: Int(encoding.document.height),
			colors: Int(encoding.photoColors),
			look: ComposeLook(encoding.look),
			texts: encoding.document.texts
		)
	}
}

/// kim4's own copy of a photo, made at the first encode that needs it, off the main actor.
/// `Im4Photo` is immutable and shareable between threads, and the lock covers making it.
final class EncoderPhoto: @unchecked Sendable {
	private let lock = NSLock()
	private var photo: Im4Photo?

	func value(_ make: () -> Im4Photo) -> Im4Photo {
		lock.lock()
		defer { lock.unlock() }
		if let photo { return photo }
		let made = make()
		photo = made
		return made
	}
}

/// Only `cancel()` is called from a second thread, which kim4 allows.
private final class SessionHandle: @unchecked Sendable {
	let session: Im4EncodeSession

	init(_ session: Im4EncodeSession) {
		self.session = session
	}
}

private extension ComposeLook {
	var im4: Im4Look {
		switch self {
		case .auto: return .automatic
		case .photo: return .photo
		case .graphic: return .graphic
		case .lineArt: return .lineArt
		case .blackAndWhite: return .blackAndWhite
		case .dithered: return .dithered
		}
	}

	init(_ look: Im4Look?) {
		self = ComposeLook.allCases.first { $0.im4 == look } ?? .auto
	}
}

private extension ComposeAlignment {
	var im4: Im4Align {
		switch self {
		case .left: return .left
		case .center: return .center
		case .right: return .right
		}
	}
}
