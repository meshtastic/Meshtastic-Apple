//
//  ImageComposeModel.swift
//  Meshtastic
//

import CoreGraphics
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
enum ComposeShape: CaseIterable, Codable, Sendable {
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

enum ComposeLook: CaseIterable, Codable, Sendable {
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

enum ComposeAlignment: CaseIterable, Codable, Sendable {
	case left, center, right

	var title: LocalizedStringKey {
		switch self {
		case .left: return "Left"
		case .center: return "Center"
		case .right: return "Right"
		}
	}
}

enum ComposeLineWidth: CaseIterable, Codable, Sendable {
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

enum ComposeTextSize: CaseIterable, Codable, Sendable {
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
struct SketchItem: Equatable, Sendable, Codable {
	struct Label: Equatable, Sendable, Codable {
		var text: String
		var origin: CGPoint
		var fontSize: CGFloat
		/// 0 paints no box.
		var boxArgb: UInt32 = 0
		/// Nil lets the text run to the right edge.
		var boxWidth: CGFloat?
		var alignment: ComposeAlignment = .left
	}

	enum Shape: Equatable, Sendable, Codable {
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

struct PhotoAdjust: Equatable, Sendable, Codable {
	var brightness: Float = 0
	var contrast: Float = 0
	var saturation: Float = 0
}

/// Where the photo sits under the canvas.
struct PhotoTransform: Equatable, Sendable, Codable {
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
enum ComposeColorBand: CaseIterable, Codable, Sendable {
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

/// The group of photo controls on show.
enum ComposePhotoGroup: CaseIterable, Sendable {
	case look, crop, adjust

	var title: LocalizedStringKey {
		switch self {
		case .look: return "Look"
		case .crop: return "Crop"
		case .adjust: return "Adjust"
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
	var photoGroup = ComposePhotoGroup.look
	/// The photo in each look, for the looks made since the last change.
	private(set) var lookPreviews: [ComposeLook: EncodedImage] = [:]

	var tool = ComposeTool.pen {
		didSet {
			if tool == .pen { selected = nil }
			isPickingColor = false
		}
	}
	var argb: UInt32 = 0xFF000000
	var lineWidth = ComposeLineWidth.medium
	var fill = false
	var selected: Int? {
		didSet { colorRun = nil }
	}
	var isPickingColor = false
	var textSize = ComposeTextSize.medium
	var textBackground = false
	var textAlignment = ComposeAlignment.left
	var captionEdit: CaptionEdit? {
		didSet { captionEditChanged(from: oldValue) }
	}
	/// The shape a drag is drawing.
	var draft: SketchItem.Shape?
	var drag: CanvasDrag?
	var isDragLifted = false
	/// The selected item as the drag would leave it.
	var preview: SketchItem?
	var isPinching = false
	var isPinchLifted = false
	var pinchPreview: SketchItem?
	/// What the pinch scales: the selected item where an unfinished move or resize had it.
	var pinchBase: SketchItem?
	/// The item whose color the last undo step changed, while more of the same can join it.
	@ObservationIgnored var colorRun: Int?
	/// The target of the step that undoes typing, apart from the history's so that it can be removed alone.
	@ObservationIgnored private let typing = NSObject()
	/// The window's, so that the system's undo gestures share this history. It gets a step for each edit, and
	/// one that `undoDepth` or `photoDepth` has since dropped does nothing.
	@ObservationIgnored var undoManager: UndoManager? {
		didSet {
			if undoManager !== oldValue { oldValue?.removeAllActions(withTarget: self) }
		}
	}
	var pickedArgb: UInt32?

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
	/// Not while a caption is being typed: what is shown does not have it yet.
	var canSend: Bool { status == .fits && shown != nil && captionEdit == nil }
	var canvasSize: CGSize { state.shape.size }
	var isImproving: Bool { status == .encoding || (status == .fits && !isRefined) }

	/// A drawing that fits with less than a tenth of the packet to spare.
	var isAlmostFull: Bool {
		guard state.photo == nil, status == .fits || status == .encoding, let shown else { return false }
		return shown.byteCount * 10 >= maxBytes * 9
	}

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

	/// Names the model's steps, to tell them from a text field's in the same manager.
	private static let actionName = String(localized: "Image edit", comment: "Image composer: what the system's undo prompt names")

	func undo() {
		if captionEdit != nil {
			cancelCaption()
		} else if let undoManager, undoManager.canUndo, undoManager.undoActionName == Self.actionName {
			undoManager.undo()
		} else {
			performUndo()
		}
	}

	func redo() {
		if let undoManager, undoManager.canRedo, undoManager.redoActionName == Self.actionName {
			undoManager.redo()
		} else {
			performRedo()
		}
	}

	private func performUndo() {
		guard let previous = undoStack.popLast() else { return }
		redoStack.append(state)
		// The manager makes its redo step only while it is the one undoing.
		if undoManager?.isUndoing == true { register { $0.performRedo() } }
		restore(previous)
	}

	private func performRedo() {
		guard let next = redoStack.popLast() else { return }
		undoStack.append(state)
		if undoManager?.isRedoing == true { register { $0.performUndo() } }
		restore(next)
	}

	private func register(_ action: @escaping @MainActor (ImageComposeModel) -> Void) {
		grouped { undoManager in
			undoManager.registerUndo(withTarget: self) { model in
				MainActor.assumeIsolated { action(model) }
			}
			undoManager.setActionName(Self.actionName)
		}
	}

	private func grouped(_ register: (UndoManager) -> Void) {
		guard let undoManager else { return }
		let groups = !undoManager.groupsByEvent && !undoManager.isUndoing && !undoManager.isRedoing
		if groups { undoManager.beginUndoGrouping() }
		register(undoManager)
		if groups { undoManager.endUndoGrouping() }
	}

	/// The system's undo, while typing, cancels the typing. It registers nothing, so there is no redo.
	private func captionEditChanged(from previous: CaptionEdit?) {
		if previous == nil && captionEdit != nil {
			grouped { undoManager in
				undoManager.registerUndo(withTarget: typing) { [weak self] _ in
					MainActor.assumeIsolated { self?.cancelCaption() }
				}
			}
		} else if previous != nil && captionEdit == nil {
			undoManager?.removeAllActions(withTarget: typing)
		}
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
		if case .stroke = shape {
			selected = nil
		} else {
			selected = state.items.count - 1
		}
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

	/// A change that joins the last undo step.
	func amend(_ change: (inout ImageComposeSnapshot) -> Void) {
		var next = state
		change(&next)
		guard next != state else { return }
		let previous = state
		redoStack = []
		state = next
		changed(from: previous)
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
		setColor(color)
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
		colorRun = nil
		undoStack.append(snapshot)
		redoStack = []
		if undoStack.count > Self.undoDepth { undoStack.removeFirst() }
		register { $0.performUndo() }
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
		colorRun = nil
		captionEdit = nil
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
		// The previews are the photo alone, so only what changes the photo drops them.
		if state.photo?.id != previous.photo?.id || state.transform != previous.transform
			|| state.quarterTurns != previous.quarterTurns || state.adjust != previous.adjust || state.shape != previous.shape {
			lookPreviews = [:]
		}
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

	/// Something the preview shows has since moved, changed or gone, so it is drawn from the items instead.
	var isPreviewStale: Bool {
		if livePreview != nil || captionEdit?.index != nil { return true }
		return shownGeneration != generation && shownItems.contains { !state.items.contains($0) }
	}

	func stopEncoding() {
		encodeTask?.cancel()
	}

}

extension ImageComposeModel {
	// MARK: Drafts

	/// The image as it would be left, with a caption being typed as it would be added.
	var imageDraft: ImageDraft {
		get throws {
			var items = state.items
			if let captionEdit {
				let text = captionEdit.style.text.trimmingCharacters(in: .whitespacesAndNewlines)
				let item = text.isEmpty ? nil : captionLabel.map { SketchItem(argb: captionEdit.style.argb, shape: .label($0)) }
				if let index = captionEdit.index, items.indices.contains(index) {
					items.replaceSubrange(index...index, with: [item].compactMap { $0 })
				} else if let item {
					items.append(item)
				}
			}
			let photo = state.photo?.pngData()
			// Without this the draft would be one with no photo, which may delete the stored one.
			if state.photo != nil && photo == nil { throw CocoaError(.fileWriteUnknown) }
			return ImageDraft(
				items: items, photo: photo, quarterTurns: state.quarterTurns, transform: state.transform,
				adjust: state.adjust, shape: state.shape, look: state.look, band: state.band, argb: argb,
				lineWidth: lineWidth, fill: fill, textSize: textSize, textBackground: textBackground, textAlignment: textAlignment
			)
		}
	}

	/// Opens a saved draft in an editor nothing has been done in yet. There is nothing to undo it to.
	func open(_ draft: ImageDraft, photo: PhotoPixels?) {
		guard state.isEmpty, undoStack.isEmpty, redoStack.isEmpty, captionEdit == nil, self.draft == nil else { return }
		argb = draft.argb
		lineWidth = draft.lineWidth
		fill = draft.fill
		textSize = draft.textSize
		textBackground = draft.textBackground
		textAlignment = draft.textAlignment
		let previous = state
		state = ImageComposeSnapshot(
			items: draft.items, photo: photo, quarterTurns: draft.quarterTurns, transform: draft.transform,
			adjust: draft.adjust, shape: draft.shape, look: draft.look, band: draft.band
		)
		changed(from: previous)
	}

	// MARK: Photo

	func resetCrop() {
		edit {
			$0.transform = PhotoTransform()
			$0.quarterTurns = 0
		}
	}

	func resetAdjust() {
		edit { $0.adjust = PhotoAdjust() }
	}

	/// The missing look previews, one encode at a time, each dropped at its first result. Nothing until the
	/// image itself is refined, and a change or a canceled task stops it.
	func makeLookPreviews(
		_ encode: (ImageEncodeInput, Int) -> AsyncStream<ImageEncodeUpdate> = { ImageEncoder.updates(for: $0, maxBytes: $1) }
	) async {
		guard isRefined, state.photo != nil else { return }
		let generation = generation
		var input = encodeInput
		input.items = []
		for look in ComposeLook.allCases where lookPreviews[look] == nil {
			input.look = look
			for await update in encode(input, maxBytes) {
				guard generation == self.generation, !Task.isCancelled else { return }
				if case let .fits(image, _, _) = update {
					lookPreviews[look] = image
				} else if case let .tooBig(image) = update {
					lookPreviews[look] = image
				} else {
					continue
				}
				break
			}
			guard generation == self.generation, !Task.isCancelled else { return }
		}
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
