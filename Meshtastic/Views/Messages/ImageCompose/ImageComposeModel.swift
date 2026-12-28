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

/// The color counts an alternative stands for. A pick is remembered as its band, which outlives edits.
enum ComposeColorBand: CaseIterable, Sendable {
	case two, few, some, many

	init?(colors: Int) {
		switch colors {
		case 2: self = .two
		case 3...4: self = .few
		case 5...8: self = .some
		case 9...16: self = .many
		default: return nil
		}
	}
}

/// The gestures on the canvas, which can overlap.
enum ComposeCanvasGesture: Sendable {
	case drag, pinch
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
	var band: ComposeColorBand?

	var isEmpty: Bool { items.isEmpty && photo == nil }

	mutating func removePhoto() {
		photo = nil
		quarterTurns = 0
		transform = PhotoTransform()
		adjust = PhotoAdjust()
		look = .auto
		band = nil
	}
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
	/// The most source photos the undo history keeps decoded, besides the current one.
	static let photoDepth = 3
	/// How near a tap must be to an element, in sketch units.
	static let hitSlop: CGFloat = 12

	private(set) var state = ImageComposeSnapshot()
	private(set) var status = ImageComposeStatus.empty
	/// What the canvas shows: the latest encoding, which may be older than the latest edit.
	private(set) var shown: EncodedImage?
	/// The row of encodings to pick from, fewest colors first. It keeps the last choices while encoding.
	private(set) var alternatives: [EncodedImage] = []
	private(set) var isSending = false
	var hasSendFailed = false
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
	/// The shape a drag is drawing.
	private(set) var draft: SketchItem.Shape?
	/// Gesture state resets alike for a finished and a canceled drag, so a lifted draft is hidden and kept:
	/// only the drag's end commits it, whichever comes first.
	private(set) var isDraftLifted = false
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
	/// The latest result: the winner, then the best of each other band.
	private var offered: [EncodedImage] = []
	private var touches: Set<ComposeCanvasGesture> = []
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

	/// The offered encoding of the picked band, or the winner.
	var marked: EncodedImage? {
		offered.first { state.band != nil && ComposeColorBand(colors: $0.colors) == state.band } ?? offered.first
	}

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
		let previous = state
		remember(previous)
		state = next
		changed(from: previous)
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
		let previous = state
		state = next
		changed(from: previous)
	}

	func endContinuousEdit() {
		isContinuous = false
		continuousBase = nil
	}

	/// A canvas gesture is under way. Gestures that overlap share one undo step.
	func touch(_ gesture: ComposeCanvasGesture) {
		touches.insert(gesture)
		beginContinuousEdit()
	}

	/// The undo step closes only when nothing is touching.
	func lift(_ gesture: ComposeCanvasGesture) {
		guard touches.remove(gesture) != nil, touches.isEmpty else { return }
		endContinuousEdit()
	}

	var visibleDraft: SketchItem.Shape? { isDraftLifted ? nil : draft }

	/// The finger is down or has moved. A draft still lifted belonged to a canceled drag.
	func dragChanged() {
		if isDraftLifted { discardDraft() }
	}

	func setDraft(_ shape: SketchItem.Shape) {
		draft = shape
	}

	func liftDraft() {
		isDraftLifted = true
	}

	/// The drag finished. A line or box under 4 units long is dropped.
	func commitDraft() {
		let shape = draft
		discardDraft()
		switch shape {
		case let .line(from, to, _, _) where hypot(to.x - from.x, to.y - from.y) < 4:
			break
		case let .box(rect, _, _, _) where max(rect.width, rect.height) < 4:
			break
		default:
			shape.map(add)
		}
	}

	private func discardDraft() {
		draft = nil
		isDraftLifted = false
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
			$0.removePhoto()
		}
		selected = nil
	}

	func add(_ shape: SketchItem.Shape) {
		edit { $0.items.append(SketchItem(argb: argb, shape: shape)) }
	}

	/// Adds text placed by `point`, which is its top left, top middle or top right as `alignment` says,
	/// moved as far as it takes to be inside the image.
	func addText(_ text: String, at point: CGPoint, size: ComposeTextSize, background: Bool, alignment: ComposeAlignment) {
		let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
		guard !text.isEmpty else { return }
		var label = SketchItem.Label(text: text, origin: point, fontSize: size.units, alignment: alignment)
		if background || alignment != .left {
			// Room to spare: kim4 rounds the font size to whole cells, and a receiver's font may be wider.
			let width = min((Self.width(of: text, fontSize: size.units) * 1.2).rounded(.up), canvasSize.width)
			let left: CGFloat
			switch alignment {
			case .left: left = point.x
			case .center: left = point.x - width / 2
			case .right: left = point.x - width
			}
			label.origin.x = left
			label.boxWidth = width
			if background {
				label.boxArgb = Self.isLight(argb) ? 0xFF000000 : 0xFFFFFFFF
			}
		}
		let width = label.boxWidth ?? min(Self.width(of: text, fontSize: size.units).rounded(.up), canvasSize.width)
		let height = Self.height(of: text, fontSize: size.units, width: width)
		label.origin.x = max(min(label.origin.x, canvasSize.width - width), 0)
		label.origin.y = max(min(label.origin.y, canvasSize.height - height), 0)
		add(.label(label))
	}

	func setPhoto(_ photo: PhotoPixels) {
		edit {
			$0.photo = photo
			$0.quarterTurns = 0
			$0.transform = PhotoTransform()
			$0.adjust = PhotoAdjust()
			$0.look = .auto
		}
	}

	func removePhoto() {
		isPickingColor = false
		edit { $0.removePhoto() }
	}

	func rotatePhoto() {
		edit {
			$0.quarterTurns = ($0.quarterTurns + 1) % 4
			$0.transform.center = PhotoTransform().center
		}
	}

	/// Changes the proportions, keeping the drawing in the middle.
	func setShape(_ shape: ComposeShape) {
		edit {
			let offset = CGSize(
				width: (shape.size.width - $0.shape.size.width) / 2,
				height: (shape.size.height - $0.shape.size.height) / 2
			)
			$0.items = $0.items.map { $0.moved(by: offset) }
			$0.shape = shape
		}
	}

	func setLook(_ look: ComposeLook) {
		edit {
			$0.look = look
			$0.band = nil
		}
	}

	/// Picks an alternative's color band. The one already marked does nothing.
	func choose(_ image: EncodedImage) {
		guard image != marked, let band = ComposeColorBand(colors: image.colors) else { return }
		edit { $0.band = band }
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
			offered = [best] + others
			alternatives = Self.row(offered, after: refined ? [] : alternatives)
			show(marked ?? best)
			status = .fits
			isRefined = refined
		case let .tooBig(closest):
			offered = []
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

	/// The offered encodings by band. Until the search is over, a band it has not reached keeps its last thumbnail.
	private static func row(_ offered: [EncodedImage], after last: [EncodedImage]) -> [EncodedImage] {
		let bands = ComposeColorBand.allCases.compactMap { band in
			offered.first { ComposeColorBand(colors: $0.colors) == band } ?? last.first { ComposeColorBand(colors: $0.colors) == band }
		}
		return bands.isEmpty ? offered : bands
	}

	/// Sends what is shown. False when nothing was sent, with the image kept as it was.
	func send(using sender: @MainActor (Data) async throws -> Void) async -> Bool {
		guard canSend, !isSending, let shown else { return false }
		isSending = true
		defer { isSending = false }
		do {
			try await sender(shown.data)
			return true
		} catch {
			hasSendFailed = true
			return false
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

	/// Drops the oldest undo steps until the history holds no more than `photoDepth` photos.
	private func limitPhotos() {
		while true {
			var photos: [UUID] = []
			for id in undoStack.compactMap(\.photo?.id) where !photos.contains(id) {
				photos.append(id)
			}
			guard photos.count > Self.photoDepth,
				  let last = undoStack.lastIndex(where: { $0.photo?.id == photos[0] })
			else { return }
			undoStack.removeFirst(last + 1)
		}
	}

	private func restore(_ snapshot: ImageComposeSnapshot) {
		endContinuousEdit()
		selected = nil
		let previous = state
		state = snapshot
		changed(from: previous)
	}

	private func changed(from previous: ImageComposeSnapshot) {
		limitPhotos()
		var sameImage = previous
		sameImage.band = state.band
		// A pick only chooses among encodings already made, or being made.
		if sameImage == state {
			if status == .fits, let marked { shown = marked }
			return
		}
		generation += 1
		isRefined = false
		encodeTask?.cancel()
		if state.photo?.id != previous.photo?.id {
			offered = []
			alternatives = []
		}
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
			look: state.look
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

	/// The height of `text` wrapped to `width`, with kim4's line height of 1.25 font sizes.
	private static func height(of text: String, fontSize: CGFloat, width: CGFloat) -> CGFloat {
		let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil) ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
		let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
		let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
		var start = 0
		var lines = 0
		while start < text.utf16.count {
			start += max(CTTypesetterSuggestLineBreak(typesetter, start, Double(width)), 1)
			lines += 1
		}
		return CGFloat(lines) * fontSize * 1.25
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
