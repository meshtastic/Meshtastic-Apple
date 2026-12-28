//
//  ImageComposeModel.swift
//  Meshtastic
//

import CoreGraphics
import CoreText
import Foundation
import Observation
import SwiftUI

enum ComposeTool: CaseIterable, Sendable {
	case select, pen, line, arrow, rectangle, ellipse, text

	var title: LocalizedStringKey {
		switch self {
		case .select: return "Select"
		case .pen: return "Pen"
		case .line: return "Line"
		case .arrow: return "Arrow"
		case .rectangle: return "Rectangle"
		case .ellipse: return "Ellipse"
		case .text: return "Text"
		}
	}

	var symbol: String {
		switch self {
		case .select: return "cursorarrow"
		case .pen: return "scribble"
		case .line: return "line.diagonal"
		case .arrow: return "arrow.up.right"
		case .rectangle: return "rectangle"
		case .ellipse: return "oval"
		case .text: return "textformat"
		}
	}
}

/// The image's proportions, as a size in sketch units with 320 on the long side.
enum ComposeShape: CaseIterable, Sendable {
	case square, landscape, portrait

	var size: CGSize {
		switch self {
		case .square: return CGSize(width: 320, height: 320)
		case .landscape: return CGSize(width: 320, height: 240)
		case .portrait: return CGSize(width: 240, height: 320)
		}
	}

	var title: LocalizedStringKey {
		switch self {
		case .square: return "Square"
		case .landscape: return "Landscape"
		case .portrait: return "Portrait"
		}
	}
}

enum ComposeLook: CaseIterable, Sendable {
	case auto, photo, graphic, lineArt, blackAndWhite, dithered

	var title: LocalizedStringKey {
		switch self {
		case .auto: return "Auto"
		case .photo: return "Photo"
		case .graphic: return "Graphic"
		case .lineArt: return "Line art"
		case .blackAndWhite: return "Black and white"
		case .dithered: return "Dithered"
		}
	}
}

enum ComposeAlignment: CaseIterable, Sendable {
	case left, center, right

	var title: LocalizedStringKey {
		switch self {
		case .left: return "Left"
		case .center: return "Center"
		case .right: return "Right"
		}
	}
}

enum ComposeLineWidth: CaseIterable, Sendable {
	case thin, medium, thick

	var units: CGFloat {
		switch self {
		case .thin: return 4
		case .medium: return 10
		case .thick: return 20
		}
	}

	var title: LocalizedStringKey {
		switch self {
		case .thin: return "Thin"
		case .medium: return "Medium"
		case .thick: return "Thick"
		}
	}
}

enum ComposeTextSize: CaseIterable, Sendable {
	case small, medium, large

	var units: CGFloat {
		switch self {
		case .small: return 24
		case .medium: return 36
		case .large: return 56
		}
	}

	var title: LocalizedStringKey {
		switch self {
		case .small: return "Small"
		case .medium: return "Medium"
		case .large: return "Large"
		}
	}
}

/// One thing drawn, in sketch units.
struct SketchItem: Equatable, Sendable {
	struct Label: Equatable, Sendable {
		var text: String
		var origin: CGPoint
		var fontSize: CGFloat
		/// 0 paints no box.
		var boxArgb: UInt32 = 0
		/// Nil lets the text run to the right edge.
		var boxWidth: CGFloat?
		var alignment: ComposeAlignment = .left
	}

	enum Shape: Equatable, Sendable {
		case stroke(points: [CGPoint], width: CGFloat, filled: Bool)
		case line(from: CGPoint, to: CGPoint, width: CGFloat, arrow: Bool)
		case box(CGRect, width: CGFloat, filled: Bool, ellipse: Bool)
		case label(Label)
	}

	var argb: UInt32
	var shape: Shape

	func moved(by offset: CGSize) -> SketchItem {
		func move(_ point: CGPoint) -> CGPoint {
			CGPoint(x: point.x + offset.width, y: point.y + offset.height)
		}
		var item = self
		switch shape {
		case let .stroke(points, width, filled):
			item.shape = .stroke(points: points.map(move), width: width, filled: filled)
		case let .line(from, to, width, arrow):
			item.shape = .line(from: move(from), to: move(to), width: width, arrow: arrow)
		case let .box(rect, width, filled, ellipse):
			item.shape = .box(rect.offsetBy(dx: offset.width, dy: offset.height), width: width, filled: filled, ellipse: ellipse)
		case var .label(label):
			label.origin = move(label.origin)
			item.shape = .label(label)
		}
		return item
	}
}

struct PhotoAdjust: Equatable, Sendable {
	var brightness: Float = 0
	var contrast: Float = 0
	var saturation: Float = 0
}

/// Where the photo sits under the canvas.
struct PhotoTransform: Equatable, Sendable {
	static let zoomRange: ClosedRange<CGFloat> = 1...4

	var zoom: CGFloat = 1
	/// The middle of the crop, as fractions of the photo.
	var center = CGPoint(x: 0.5, y: 0.5)

	/// The part of a `photo`-sized image that fills `canvas`, always inside the image.
	func crop(photo: CGSize, canvas: CGSize) -> CGRect {
		let aspect = canvas.width / canvas.height
		let width = min(photo.width, photo.height * aspect) / zoom
		let height = width / aspect
		let x = min(max(center.x * photo.width, width / 2), photo.width - width / 2)
		let y = min(max(center.y * photo.height, height / 2), photo.height - height / 2)
		return CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
	}
}

/// The alternative the user picked.
struct ComposeChoice: Equatable, Sendable {
	var look: ComposeLook
	var colors: Int

	func matches(_ image: EncodedImage) -> Bool {
		image.look == look && image.colors == colors
	}
}

/// Everything undo restores.
struct ImageComposeSnapshot: Equatable, Sendable {
	var items: [SketchItem] = []
	var photo: PhotoPixels?
	var quarterTurns = 0
	var transform = PhotoTransform()
	var adjust = PhotoAdjust()
	var shape = ComposeShape.square
	var look = ComposeLook.auto
	var choice: ComposeChoice?

	var isEmpty: Bool { items.isEmpty && photo == nil }
}

enum ImageComposeStatus: Equatable {
	case empty, encoding, fits, tooBig, tooMuch
}

private struct TurnedKey: Equatable {
	var id: UUID
	var turns: Int
}

@MainActor
@Observable
final class ImageComposeModel {
	static let undoDepth = 50
	/// How near a tap must be to an element, in sketch units.
	static let hitSlop: CGFloat = 12

	private(set) var state = ImageComposeSnapshot()
	private(set) var status = ImageComposeStatus.empty
	/// What the canvas shows: the latest encoding, which may be older than the latest edit.
	private(set) var shown: EncodedImage?
	/// The encodings to pick from.
	private(set) var alternatives: [EncodedImage] = []
	private(set) var isRefined = false

	var tool = ComposeTool.pen {
		didSet {
			selected = nil
			isPickingColor = false
		}
	}
	var argb: UInt32 = 0xFF000000
	var lineWidth = ComposeLineWidth.medium
	var fill = false
	var selected: Int?
	var isPickingColor = false
	private(set) var pickedArgb: UInt32?

	let maxBytes: Int

	private var undoStack: [ImageComposeSnapshot] = []
	private var redoStack: [ImageComposeSnapshot] = []
	/// The state before a drag or slider movement that has not yet changed anything.
	private var continuousBase: ImageComposeSnapshot?
	private var isContinuous = false

	private(set) var generation = 0
	private var shownGeneration = 0
	private var shownItems: [SketchItem] = []
	private var chosen: EncodedImage?
	private var encodeTask: Task<Void, Never>?
	private let encodes: Bool
	/// A cache that views fill while they draw, so it is not observed.
	@ObservationIgnored private var turned: (key: TurnedKey, photo: PhotoPixels)?

	/// `encodes: false` leaves the results to be passed to `apply`.
	init(maxBytes: Int, encodes: Bool = true) {
		self.maxBytes = maxBytes
		self.encodes = encodes
	}

	var canUndo: Bool { !undoStack.isEmpty }
	var canRedo: Bool { !redoStack.isEmpty }
	var canSend: Bool { status == .fits && shown != nil }
	var canvasSize: CGSize { state.shape.size }
	var effectiveLook: ComposeLook { state.choice?.look ?? state.look }

	/// The items the preview does not have yet.
	var unencodedItems: [SketchItem] {
		if shown == nil { return state.items }
		return shownGeneration == generation ? [] : state.items.filter { !shownItems.contains($0) }
	}

	/// The photo with its rotation applied.
	var photo: PhotoPixels? {
		guard let source = state.photo else { return nil }
		let turns = state.quarterTurns % 4
		if turns == 0 { return source }
		let key = TurnedKey(id: source.id, turns: turns)
		if let turned, turned.key == key { return turned.photo }
		var photo = source
		for _ in 0..<turns { photo = photo.rotated() }
		turned = (key, photo)
		return photo
	}

	var crop: CGRect {
		guard let photo else { return .zero }
		return state.transform.crop(photo: CGSize(width: photo.width, height: photo.height), canvas: canvasSize)
	}

	// MARK: Editing

	/// Changes the image as one undo step.
	func edit(_ change: (inout ImageComposeSnapshot) -> Void) {
		var next = state
		change(&next)
		guard next != state else { return }
		remember(state)
		state = next
		changed()
	}

	/// Until `endContinuousEdit`, every `continuousEdit` is part of one undo step.
	func beginContinuousEdit() {
		guard !isContinuous else { return }
		isContinuous = true
		continuousBase = state
	}

	func continuousEdit(_ change: (inout ImageComposeSnapshot) -> Void) {
		guard isContinuous else { return edit(change) }
		var next = state
		change(&next)
		guard next != state else { return }
		if let continuousBase {
			remember(continuousBase)
			self.continuousBase = nil
		}
		state = next
		changed()
	}

	func endContinuousEdit() {
		isContinuous = false
		continuousBase = nil
	}

	func undo() {
		guard let previous = undoStack.popLast() else { return }
		redoStack.append(state)
		restore(previous)
	}

	func redo() {
		guard let next = redoStack.popLast() else { return }
		undoStack.append(state)
		restore(next)
	}

	func clear() {
		edit {
			$0.items = []
			$0.photo = nil
			$0.choice = nil
		}
		selected = nil
	}

	func add(_ shape: SketchItem.Shape) {
		edit { $0.items.append(SketchItem(argb: argb, shape: shape)) }
	}

	/// Adds text placed by `point`, which is its top left, top middle or top right as `alignment` says.
	func addText(_ text: String, at point: CGPoint, size: ComposeTextSize, background: Bool, alignment: ComposeAlignment) {
		let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
		guard !text.isEmpty else { return }
		var label = SketchItem.Label(text: text, origin: point, fontSize: size.units, alignment: alignment)
		if background || alignment != .left {
			// Room to spare, so that a receiver with a wider font does not wrap the line.
			let width = min((Self.width(of: text, fontSize: size.units) * 1.1).rounded(.up), canvasSize.width)
			let left: CGFloat
			switch alignment {
			case .left: left = point.x
			case .center: left = point.x - width / 2
			case .right: left = point.x - width
			}
			label.origin.x = min(max(left, 0), canvasSize.width - width)
			label.boxWidth = width
			if background {
				label.boxArgb = Self.isLight(argb) ? 0xFF000000 : 0xFFFFFFFF
			}
		}
		add(.label(label))
	}

	func setPhoto(_ photo: PhotoPixels) {
		edit {
			$0.photo = photo
			$0.quarterTurns = 0
			$0.transform = PhotoTransform()
			$0.adjust = PhotoAdjust()
			$0.choice = nil
		}
	}

	func removePhoto() {
		isPickingColor = false
		edit {
			$0.photo = nil
			$0.choice = nil
		}
	}

	func rotatePhoto() {
		edit {
			$0.quarterTurns = ($0.quarterTurns + 1) % 4
			$0.transform.center = CGPoint(x: 1 - $0.transform.center.y, y: $0.transform.center.x)
		}
	}

	func setLook(_ look: ComposeLook) {
		edit {
			$0.look = look
			$0.choice = nil
		}
	}

	/// Shows one of the alternatives, and asks for its look and colors from now on.
	func choose(_ image: EncodedImage) {
		var next = state
		if image.colors >= 2 {
			next.choice = ComposeChoice(look: image.look, colors: image.colors)
		}
		if next != state {
			remember(state)
			state = next
		}
		// An alternative from before the latest edit is only a choice; the encode under way will show it.
		if status == .fits {
			chosen = image
			shown = image
		}
	}

	/// Takes the photo's color under `point` as the drawing color.
	func pickColor(at point: CGPoint) {
		isPickingColor = false
		guard let photo else { return }
		let crop = crop
		let x = crop.minX + point.x / canvasSize.width * crop.width
		let y = crop.minY + point.y / canvasSize.height * crop.height
		let color = photo.argb(x: Int(x.rounded(.down)), y: Int(y.rounded(.down)))
		pickedArgb = color
		argb = color
	}

	// MARK: Encoding

	/// Takes a result of the encode numbered `generation`.
	func apply(_ update: ImageEncodeUpdate, generation: Int) {
		guard generation == self.generation, !state.isEmpty else { return }
		switch update {
		case .pending:
			break
		case let .fits(best, others, refined):
			let all = [best] + others
			var next = best
			if let choice = state.choice {
				next = all.first(where: choice.matches) ?? chosen ?? best
			}
			alternatives = all.contains(next) ? all : [next] + all
			show(next)
			status = .fits
			isRefined = refined
		case let .tooBig(closest):
			alternatives = []
			if let closest {
				show(closest)
				status = .tooBig
			} else {
				status = .tooMuch
			}
			isRefined = true
		}
	}

	private func show(_ image: EncodedImage) {
		shown = image
		shownGeneration = generation
		shownItems = state.items
	}

	private func remember(_ snapshot: ImageComposeSnapshot) {
		undoStack.append(snapshot)
		if undoStack.count > Self.undoDepth { undoStack.removeFirst() }
		redoStack = []
	}

	private func restore(_ snapshot: ImageComposeSnapshot) {
		endContinuousEdit()
		selected = nil
		state = snapshot
		changed()
	}

	private func changed() {
		generation += 1
		chosen = nil
		isRefined = false
		encodeTask?.cancel()
		if state.photo == nil { alternatives = [] }
		if state.isEmpty {
			status = .empty
			shown = nil
			shownItems = []
			return
		}
		status = .encoding
		guard encodes else { return }
		let generation = generation
		encodeTask = Task { [weak self] in
			try? await Task.sleep(for: .milliseconds(150))
			guard !Task.isCancelled, let input = self?.encodeInput else { return }
			guard let maxBytes = self?.maxBytes else { return }
			for await update in ImageEncoder.updates(for: input, maxBytes: maxBytes) {
				self?.apply(update, generation: generation)
			}
		}
	}

	var encodeInput: ImageEncodeInput {
		ImageEncodeInput(
			items: state.items, canvas: canvasSize, photo: photo, crop: crop, adjust: state.adjust,
			look: effectiveLook, colors: state.choice?.colors ?? 0
		)
	}

	func stopEncoding() {
		encodeTask?.cancel()
	}

	// MARK: Helpers

	private static func width(of text: String, fontSize: CGFloat) -> CGFloat {
		let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil) ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
		let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
		let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
		return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
	}

	private static func isLight(_ argb: UInt32) -> Bool {
		let red = Double((argb >> 16) & 0xFF), green = Double((argb >> 8) & 0xFF), blue = Double(argb & 0xFF)
		return 0.299 * red + 0.587 * green + 0.114 * blue > 140
	}
}

extension Color {
	init(composeARGB argb: UInt32) {
		self.init(
			.sRGB,
			red: Double((argb >> 16) & 0xFF) / 255,
			green: Double((argb >> 8) & 0xFF) / 255,
			blue: Double(argb & 0xFF) / 255,
			opacity: Double(argb >> 24) / 255
		)
	}
}
