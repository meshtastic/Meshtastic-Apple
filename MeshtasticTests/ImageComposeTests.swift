//
//  ImageComposeTests.swift
//  MeshtasticTests
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Meshtastic

@Suite @MainActor struct ImageComposeTests {

	private func model() -> ImageComposeModel {
		ImageComposeModel(maxBytes: 163, encodes: false)
	}

	private func line(_ x: CGFloat) -> SketchItem.Shape {
		.line(from: CGPoint(x: x, y: 10), to: CGPoint(x: x, y: 200), width: 10, arrow: false)
	}

	private func box(_ rect: CGRect = CGRect(x: 100, y: 100, width: 100, height: 100)) -> SketchItem.Shape {
		.box(rect, width: 4, filled: false, ellipse: false)
	}

	/// A finger down at the first point and through the rest, with handles that reach 22 units.
	private func drag(_ model: ImageComposeModel, _ points: [CGPoint]) {
		for point in points {
			model.dragChanged(from: points[0], to: point, reach: 22)
		}
	}

	private func encoding(_ byte: UInt8, colors: Int = 0) -> EncodedImage {
		EncodedImage(data: Data([byte]), byteCount: 1, width: 32, height: 32, colors: colors, look: .photo)
	}

	private func photo() -> PhotoPixels {
		PhotoPixels(width: 2, height: 2, bgra: Data(repeating: 255, count: 16))
	}

	/// Fails if undo snapshots the drawing but not the photo.
	@Test func undoRestoresThePhotoAndTheDrawing() {
		let model = model()
		let photo = photo()
		model.setPhoto(photo)
		model.add(line(20))
		model.removePhoto()

		model.undo()

		#expect(model.state.photo == photo)
		#expect(model.state.items.count == 1)
	}

	/// Fails if redo can replay over a newer edit.
	@Test func redoIsDroppedByANewEdit() {
		let model = model()
		model.add(line(20))
		model.undo()
		model.add(line(40))

		#expect(!model.canRedo)
		model.redo()
		#expect(model.state.items.map(\.shape) == [line(40)])
	}

	/// Fails if Send stays enabled from an older result that fitted.
	@Test func aTooBigResultDisablesSend() {
		let model = model()
		model.add(line(20))
		model.apply(.fits(encoding(1), alternatives: [], refined: true), generation: model.generation)
		#expect(model.canSend)

		model.add(line(40))
		#expect(!model.canSend)
		model.apply(.tooBig(encoding(2)), generation: model.generation)

		#expect(!model.canSend)
		#expect(model.status == .tooBig)
	}

	/// Fails if an older, slower encode can overwrite a newer result.
	@Test func aStaleEncodeIsDropped() {
		let model = model()
		model.add(line(20))
		let older = model.generation
		model.add(line(40))
		model.apply(.fits(encoding(2), alternatives: [], refined: true), generation: model.generation)

		model.apply(.fits(encoding(1), alternatives: [], refined: true), generation: older)

		#expect(model.shown == encoding(2))
	}

	/// Fails if a drag records an undo step for every point it moves through.
	@Test func movingAnElementIsOneUndoStep() {
		let model = model()
		model.tool = .line
		model.add(line(20))
		let original = model.state.items

		drag(model, [CGPoint(x: 20, y: 100), CGPoint(x: 30, y: 100), CGPoint(x: 50, y: 100)])
		model.endDrag()
		#expect(model.state.items.map(\.shape) == [line(50)])
		model.undo()

		#expect(model.state.items == original)
	}

	/// Fails if a pick is lost on the next edit, narrows the row, starts an encode or moves the look chip.
	@Test func thePickedBandOutlivesAnEdit() {
		let model = model()
		model.setPhoto(photo())
		let best = encoding(1, colors: 4)
		let other = encoding(2, colors: 8)
		model.apply(.fits(best, alternatives: [other], refined: true), generation: model.generation)

		let generation = model.generation
		model.choose(other)
		#expect(model.generation == generation)
		model.add(line(20))
		#expect(model.alternatives == [best, other])
		// The search reaches the winner's band first.
		model.apply(.fits(encoding(3, colors: 3), alternatives: [], refined: false), generation: model.generation)
		#expect(model.alternatives == [encoding(3, colors: 3), other])
		model.apply(.fits(encoding(4, colors: 4), alternatives: [encoding(5, colors: 6)], refined: true), generation: model.generation)

		#expect(model.shown == encoding(5, colors: 6))
		#expect(model.marked == model.shown)
		#expect(model.state.look == .auto)
	}

	/// Fails if a pinch that ends under a dragging finger splits the gesture into an undo step per event.
	@Test func aPinchThenADragIsOneUndoStep() {
		let model = model()
		model.setPhoto(photo())
		let original = model.state.transform

		model.touch(.drag)
		model.touch(.pinch)
		model.continuousEdit { $0.transform.zoom = 2 }
		model.lift(.pinch)
		model.continuousEdit { $0.transform.center.x = 0.6 }
		model.continuousEdit { $0.transform.center.x = 0.7 }
		model.lift(.drag)
		model.undo()

		#expect(model.state.transform == original)
	}

	/// Fails if undo keeps every replaced photo decoded.
	@Test func undoKeepsThreePhotos() {
		let model = model()
		let photos = [photo(), photo(), photo(), photo(), photo()]
		photos.forEach(model.setPhoto)

		model.undo()
		model.undo()
		model.undo()

		#expect(model.state.photo == photos[1])
		#expect(!model.canUndo)
	}

	/// Fails if the gesture's reset, arriving before or after its end, loses the stroke or adds it twice.
	@Test func aFinishedDragCommitsOnceInEitherOrder() {
		let model = model()

		drag(model, [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 20)])
		model.endDrag()
		model.liftDrag()
		#expect(model.state.items.count == 1)

		drag(model, [CGPoint(x: 20, y: 60), CGPoint(x: 80, y: 60)])
		model.liftDrag()
		model.endDrag()
		#expect(model.state.items.count == 2)
	}

	/// Fails if a canceled draw, resize or pinch changes the image, stays on screen or joins the next gesture.
	@Test func aCanceledGestureChangesNothing() {
		let model = model()
		model.tool = .rectangle
		model.add(box())
		let items = model.state.items

		drag(model, [CGPoint(x: 200, y: 200), CGPoint(x: 250, y: 260)])
		model.liftDrag()
		#expect(model.livePreview == nil)
		model.pinchChanged(2)
		model.liftPinch()
		#expect(model.livePreview == nil)
		drag(model, [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 80)])
		model.liftDrag()
		#expect(model.visibleDraft == nil)
		drag(model, [CGPoint(x: 300, y: 20)])
		model.endDrag()

		#expect(model.state.items == items)
	}

	/// Fails if a second finger leaves the shape the first had begun.
	@Test func aSecondFingerDropsTheUnfinishedShape() {
		let model = model()

		drag(model, [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 20)])
		model.pinchChanged(1.2)
		drag(model, [CGPoint(x: 20, y: 20), CGPoint(x: 90, y: 20)])
		model.pinchEnded()
		model.endDrag()

		#expect(model.state.items.isEmpty)
	}

	/// Fails if a new shape is not selected, a pen stroke is, or a tap on empty canvas does more than deselect.
	@Test func aNewShapeIsSelectedAndATapBesideItDeselects() {
		let model = model()
		model.tool = .line

		drag(model, [CGPoint(x: 20, y: 20), CGPoint(x: 100, y: 20)])
		model.endDrag()
		#expect(model.selected == 0)

		model.tool = .text
		drag(model, [CGPoint(x: 200, y: 200)])
		model.endDrag()
		#expect(model.selected == nil)
		#expect(model.captionEdit == nil)

		model.tool = .pen
		drag(model, [CGPoint(x: 20, y: 20), CGPoint(x: 100, y: 100)])
		model.endDrag()
		#expect(model.selected == nil)
		#expect(model.state.items.count == 2)
	}

	/// Fails if a handle is mistaken for the middle, or an item too small for its handles cannot be moved.
	@Test func handlesBodyAndOutsideAreToldApart() {
		let model = model()
		model.tool = .rectangle
		model.add(box())
		#expect(model.hit(at: CGPoint(x: 96, y: 96), reach: 22) == .handle(0))
		#expect(model.hit(at: CGPoint(x: 205, y: 196), reach: 22) == .handle(3))
		#expect(model.hit(at: CGPoint(x: 150, y: 150), reach: 22) == .body)
		#expect(model.hit(at: CGPoint(x: 250, y: 150), reach: 22) == .outside)

		model.add(box(CGRect(x: 40, y: 40, width: 10, height: 10)))
		#expect(model.hit(at: CGPoint(x: 45, y: 45), reach: 22) == .body)
		#expect(model.hit(at: CGPoint(x: 36, y: 36), reach: 22) == .handle(0))
	}

	/// Fails if a handle moves the wrong edges, a stroke distorts, or something shrinks or grows past its limit.
	@Test func resizingKeepsTheOppositeCornerAndTheLimits() throws {
		let canvas = CGSize(width: 320, height: 320)
		func item(_ shape: SketchItem.Shape) -> SketchItem { SketchItem(argb: 0xFF000000, shape: shape) }

		let wide = item(box()).movingHandle(3, by: CGSize(width: 50, height: -300), in: canvas)
		#expect(wide.shape == box(CGRect(x: 100, y: 100, width: 150, height: 8)))

		let short = item(.line(from: .zero, to: CGPoint(x: 100, y: 0), width: 4, arrow: false))
			.movingHandle(1, by: CGSize(width: -97, height: 0), in: canvas)
		#expect(short.shape == .line(from: .zero, to: CGPoint(x: 8, y: 0), width: 4, arrow: false))

		let stroke = item(.stroke(points: [.zero, CGPoint(x: 40, y: 20)], width: 4, filled: false))
		let doubled = stroke.movingHandle(3, by: CGSize(width: 40, height: 20), in: canvas)
		#expect(doubled.shape == .stroke(points: [.zero, CGPoint(x: 80, y: 40)], width: 4, filled: false))
		let smallest = stroke.movingHandle(3, by: CGSize(width: -200, height: -200), in: canvas)
		#expect(smallest.shape == .stroke(points: [.zero, CGPoint(x: 8, y: 4)], width: 4, filled: false))

		let style = CaptionStyle(text: "Hi", size: 36, background: true, alignment: .left, argb: 0xFF000000)
		let caption = item(.label(style.label(anchor: .zero, canvas: canvas)))
		let large = try #require(caption.movingHandle(0, by: CGSize(width: 900, height: 900), in: canvas).label)
		let small = try #require(caption.movingHandle(0, by: CGSize(width: -900, height: -900), in: canvas).label)
		#expect(large.fontSize == 72)
		#expect(small.fontSize == 12)
		#expect(large.boxWidth == caption.label?.boxWidth.map { $0 * 2 })
	}

	/// Fails if a new style misses the selected item, or takes more than one undo to take back.
	@Test func restylingTheSelectionIsOneUndoStep() {
		let model = model()
		model.add(box())
		let original = model.state.items

		model.setColor(0xFFDD2222)
		#expect(model.state.items[0].argb == 0xFFDD2222)
		model.undo()
		#expect(model.state.items == original)

		model.selected = 0
		model.setColor(0xFF110000, coalescing: true)
		model.setColor(0xFF220000, coalescing: true)
		model.undo()
		#expect(model.state.items == original)
	}

	/// Fails if typing does not change the caption, Cancel does, or empty text leaves one behind.
	@Test func editingACaptionAndEmptyingIt() {
		let model = model()

		model.beginCaption(at: CGPoint(x: 20, y: 20))
		model.finishCaption()
		#expect(model.state.items.isEmpty)
		#expect(!model.canUndo)

		model.beginCaption(at: CGPoint(x: 20, y: 20))
		model.setCaptionText("Here")
		model.finishCaption()
		model.editCaption(0)
		model.setCaptionText("There")
		model.finishCaption()
		#expect(model.state.items.first?.label?.text == "There")

		model.editCaption(0)
		model.setCaptionText("Nowhere")
		model.cancelCaption()
		#expect(model.state.items.first?.label?.text == "There")

		model.editCaption(0)
		model.setCaptionText("  ")
		model.finishCaption()
		#expect(model.state.items.isEmpty)
	}
}

/// The caption, gesture order and shared history cases.
extension ImageComposeTests {
	/// Fails if Send goes out without the caption still being typed.
	@Test func nothingIsSentWhileACaptionIsOpen() async {
		let model = model()
		model.add(line(20))
		model.apply(.fits(encoding(1), alternatives: [], refined: true), generation: model.generation)
		model.beginCaption(at: nil)

		let sent = await model.send { _ in }

		#expect(!sent)
		#expect(!model.canSend)
	}

	/// Fails if a tap with the Text tool puts a new caption on top of one, selected or not.
	@Test func theTextToolOpensTheCaptionUnderATap() {
		let model = model()
		model.tool = .text
		model.addText("Here", at: CGPoint(x: 100, y: 100), size: .medium, background: false, alignment: .left)
		model.selected = nil

		drag(model, [CGPoint(x: 120, y: 120)])
		model.endDrag()

		#expect(model.captionEdit?.index == 0)
	}

	/// Fails if a second finger sends an item being moved back to where it was.
	@Test func aSecondFingerKeepsTheMove() {
		let model = model()
		model.tool = .line
		model.add(line(20))

		drag(model, [CGPoint(x: 20, y: 100), CGPoint(x: 70, y: 100)])
		model.pinchChanged(1)
		model.endDrag()
		model.pinchEnded()

		#expect(model.state.items.map(\.shape) == [line(70)])
	}

	/// Fails if a stroke's width or a caption's box is left outside the frame that takes a drag.
	@Test func theFrameIsAroundWhatIsDrawn() {
		let canvas = CGSize(width: 320, height: 320)
		let thick = SketchItem(argb: 0xFF000000, shape: .box(CGRect(x: 100, y: 100, width: 50, height: 50), width: 20, filled: false, ellipse: false))
		let caption = CaptionStyle(text: "Hi", size: 36, background: true, alignment: .left, argb: 0xFF000000)
			.label(anchor: CGPoint(x: 10, y: 10), canvas: canvas)

		#expect(thick.drawnFrame(in: canvas) == CGRect(x: 90, y: 90, width: 70, height: 70))
		#expect(SketchItem(argb: 0xFF000000, shape: .label(caption)).drawnFrame(in: canvas).width == caption.boxWidth)
	}

	/// Fails if Undo while typing takes back an earlier step, or leaves the caption to be redone.
	@Test func undoWhileTypingOnlyCancelsTheTyping() {
		let model = model()
		let manager = UndoManager()
		manager.groupsByEvent = false
		model.undoManager = manager
		model.add(line(20))

		model.beginCaption(at: nil)
		model.setCaptionText("Hi")
		manager.undo()
		#expect(model.captionEdit == nil)
		#expect(!manager.canRedo)

		model.beginCaption(at: nil)
		model.undo()
		#expect(model.captionEdit == nil)

		#expect(model.state.items.count == 1)
		#expect(!model.canRedo)
	}

	/// Fails if a gesture state reset that comes before the end restarts the drag, leaving a dot.
	@Test(arguments: [true, false]) func aStrokeIsWholeInEitherCallbackOrder(liftsFirst: Bool) {
		let model = model()
		model.tool = .pen
		let points = [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 10), CGPoint(x: 60, y: 60)]

		drag(model, points)
		if liftsFirst { model.liftDrag() }
		model.finishDrag(from: points[0], to: points[2], reach: 22)
		model.liftDrag()

		guard case let .stroke(drawn, _, _) = model.state.items.first?.shape else {
			Issue.record("no stroke")
			return
		}
		#expect(Array(drawn.prefix(3)) == points)
	}

	/// Fails if the buttons undo another view's step in a manager they share.
	@Test func theButtonsLeaveOthersStepsAlone() {
		final class Other { var isUndone = false }
		let model = model()
		let other = Other()
		let manager = UndoManager()
		manager.groupsByEvent = false
		model.undoManager = manager
		model.add(line(20))
		manager.beginUndoGrouping()
		manager.registerUndo(withTarget: other) { $0.isUndone = true }
		manager.setActionName("Typing")
		manager.endUndoGrouping()

		model.undo()

		#expect(model.state.items.isEmpty)
		#expect(!other.isUndone)
	}

	/// Fails if the system's undo gestures and the buttons walk different histories.
	@Test func theSystemAndTheButtonsShareOneHistory() {
		let model = model()
		let manager = UndoManager()
		manager.groupsByEvent = false
		model.add(line(20))
		model.undoManager = manager
		model.add(line(40))
		// The first step is older than the manager, so only the buttons can take it back.

		manager.undo()
		#expect(model.state.items.count == 1)
		model.undo()
		#expect(model.state.items.isEmpty)
		manager.redo()
		#expect(model.state.items.count == 1)
		model.redo()
		#expect(model.state.items.count == 2)
		#expect(!manager.canRedo)
	}

	/// Fails if a caption placed by a tap near an edge starts partly off the image.
	@Test func aNewCaptionIsInsideTheImage() throws {
		let model = model()
		func place(_ text: String, size: ComposeTextSize) throws -> CGPoint {
			model.addText(text, at: CGPoint(x: 310, y: 310), size: size, background: false, alignment: .left)
			guard case let .label(label) = try #require(model.state.items.last).shape else { throw CancellationError() }
			return label.origin
		}

		let short = try place("On my way", size: .medium)
		#expect(short.x > 0 && short.x < 200)
		#expect(short.y == CGFloat(275))

		model.setShape(.landscape)
		let tall = try place(String(repeating: "Meet at the trailhead ", count: 3), size: .large)
		#expect(tall == .zero)
	}

	/// Fails if the drawing keeps its old coordinates, and so drifts to a side, when the shape changes.
	@Test func aShapeChangeKeepsTheDrawingCentered() {
		let model = model()
		model.add(line(160))

		model.setShape(.portrait)

		#expect(model.state.items.map(\.shape) == [line(120)])
	}

	/// Fails if a send that throws loses the image, or leaves Send stuck.
	@Test func aFailedSendKeepsTheImage() async {
		let model = model()
		model.add(line(20))
		model.apply(.fits(encoding(1), alternatives: [], refined: true), generation: model.generation)

		let sent = await model.send { _ in throw CancellationError() }

		#expect(!sent)
		#expect(model.hasSendFailed)
		#expect(!model.isSending)
		#expect(model.canSend)
		#expect(model.shown == encoding(1))
	}

	/// Fails if Send waits for the thorough search, or sends something other than the preview.
	@Test func sendBeforeRefinedSendsWhatIsShown() {
		let model = model()
		model.setPhoto(photo())
		let best = encoding(1, colors: 4)
		let other = encoding(2, colors: 8)
		model.apply(.fits(best, alternatives: [other], refined: false), generation: model.generation)
		#expect(model.canSend)

		model.choose(other)

		#expect(model.shown == other)
		#expect(model.canSend)
	}

	/// Fails if a look chosen for one photo is applied to the next, or the picked band is forgotten with it.
	@Test func replacingThePhotoResetsTheLookAndKeepsTheBand() {
		let model = model()
		model.setPhoto(photo())
		model.setLook(.dithered)
		let other = encoding(2, colors: 8)
		model.apply(.fits(encoding(1, colors: 4), alternatives: [other], refined: true), generation: model.generation)
		model.choose(other)

		model.setPhoto(photo())

		#expect(model.state.look == .auto)
		#expect(model.state.band == ComposeColorBand.some)
	}

	/// A 2 x 1 image, red then blue, tagged "rotate 90 degrees clockwise to view": fails if a photo comes out sideways.
	@Test func aPhotoKeepsItsOrientation() throws {
		let pixels: [UInt8] = [255, 0, 0, 255, 0, 0, 255, 255]
		let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
		let image = try #require(CGImage(
			width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
			space: CGColorSpace(name: CGColorSpace.sRGB)!,
			bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
			provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
		))
		let file = NSMutableData()
		let destination = try #require(CGImageDestinationCreateWithData(file, UTType.tiff.identifier as CFString, 1, nil))
		CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
		#expect(CGImageDestinationFinalize(destination))

		let photo = try #require(PhotoPixels.decode(file as Data))

		#expect(photo.width == 1)
		#expect(photo.height == 2)
		#expect(photo.argb(x: 0, y: 0) == 0xFFFF0000)
		#expect(photo.argb(x: 0, y: 1) == 0xFF0000FF)
	}
}

/// The photo tab.
extension ImageComposeTests {
	/// Fails if the warning starts early or late, or shows for a photo, which always fills the packet.
	@Test(arguments: [(89, false), (90, true)]) func aDrawingIsAlmostFullFromNinetyPercent(bytes: Int, expected: Bool) {
		let model = ImageComposeModel(maxBytes: 100, encodes: false)
		var image = encoding(1)
		image.byteCount = bytes

		model.add(line(20))
		model.apply(.fits(image, alternatives: [], refined: true), generation: model.generation)
		#expect(model.isAlmostFull == expected)

		model.setPhoto(PhotoPixels(width: 2, height: 2, bgra: Data(count: 16)))
		model.apply(.fits(image, alternatives: [], refined: true), generation: model.generation)
		#expect(!model.isAlmostFull)
	}

	/// Fails if previews are made before the image is refined, run past their first result, or outlive a change.
	@Test func lookPreviewsWaitForTheImageAndAreDroppedByAChange() async {
		let model = model()
		model.setPhoto(PhotoPixels(width: 2, height: 2, bgra: Data(count: 16)))
		var encodes = 0
		let encode: (ImageEncodeInput, Int) -> AsyncStream<ImageEncodeUpdate> = { _, _ in
			encodes += 1
			return AsyncStream { continuation in
				continuation.yield(.pending)
				continuation.yield(.fits(self.encoding(7), alternatives: [], refined: false))
				continuation.yield(.fits(self.encoding(8), alternatives: [], refined: true))
				continuation.finish()
			}
		}

		await model.makeLookPreviews(encode)
		#expect(encodes == 0)

		model.apply(.fits(encoding(1), alternatives: [], refined: true), generation: model.generation)
		await model.makeLookPreviews(encode)
		#expect(encodes == ComposeLook.allCases.count)
		#expect(model.lookPreviews[.graphic] == encoding(7))

		// A look or something drawn leaves the photo as it was.
		model.setLook(.graphic)
		model.add(line(20))
		#expect(model.lookPreviews.count == ComposeLook.allCases.count)

		model.rotatePhoto()
		#expect(model.lookPreviews.isEmpty)
	}
}

/// Drafts.
extension ImageComposeTests {
	private func store() -> ImageDraftStore {
		ImageDraftStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory))
	}

	/// Fails if a saved image comes back without its items, photo, settings or the caption being typed.
	@Test func aDraftComesBackAsItWasLeft() throws {
		let store = store()
		defer { try? FileManager.default.removeItem(at: store.directory) }
		let left = model()
		left.argb = 0xFF2255DD
		left.add(line(20))
		left.setPhoto(PhotoPixels(width: 2, height: 3, bgra: Data(repeating: 255, count: 24)))
		left.rotatePhoto()
		left.beginCaption(at: CGPoint(x: 40, y: 40))
		left.setCaptionText("Half typed")

		try store.save(try left.imageDraft, for: "user-1")
		let opened = model()
		let saved = try #require(store.load("user-1"))
		opened.open(saved.draft, photo: saved.photo)

		#expect(opened.state.items.count == 2)
		#expect(opened.state.items.first == left.state.items.first)
		#expect(opened.state.items.last?.label?.text == "Half typed")
		#expect(opened.state.photo?.width == 2 && opened.state.photo?.height == 3)
		#expect(opened.state.quarterTurns == 1)
		#expect(opened.argb == 0xFF2255DD)
		#expect(!opened.canUndo)
		#expect(try store.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
	}

	private func draft() -> ImageDraft {
		ImageDraft(items: [SketchItem(argb: 0xFF000000, shape: line(20))])
	}

	/// Fails if an image that was sent or discarded is written back, as on going to the background.
	@Test func nothingIsSavedOnceTheEditorClosed() async throws {
		let store = store()
		defer { try? FileManager.default.removeItem(at: store.directory) }
		let slot = ImageDraftSlot(key: "1-user-5", store: store)
		_ = await slot.open()
		try slot.save(draft())

		slot.close(deletingDraft: true)
		try slot.save(draft())

		#expect(store.load("1-user-5") == nil)
	}

	/// Fails if an editor that has not read the stored draft yet deletes it.
	@Test func anEditorStillOpeningKeepsTheStoredDraft() throws {
		let store = store()
		defer { try? FileManager.default.removeItem(at: store.directory) }
		try store.save(draft(), for: "1-user-5")
		let slot = ImageDraftSlot(key: "1-user-5", store: store)

		try slot.save(ImageDraft())
		slot.close(deletingDraft: true)

		#expect(store.load("1-user-5") != nil)
	}

	/// Fails if the sweep takes the draft being opened, or one saved within 30 days.
	@Test func theSweepKeepsTheDraftBeingOpened() throws {
		let store = store()
		defer { try? FileManager.default.removeItem(at: store.directory) }
		for key in ["1-user-5", "1-user-6", "1-user-7"] {
			try store.save(draft(), for: key)
		}
		for key in ["1-user-5", "1-user-6"] {
			try FileManager.default.setAttributes(
				[.modificationDate: Date.now - 31 * 86_400], ofItemAtPath: store.directory.appending(path: "\(key).json").path
			)
		}

		store.sweep(keeping: "1-user-5")

		#expect(store.load("1-user-5") != nil)
		#expect(store.load("1-user-6") == nil)
		#expect(store.load("1-user-7") != nil)
	}

	/// Fails if a reset of one radio's data takes another's drafts.
	@Test func deletingARadiosDraftsLeavesTheOthers() throws {
		let store = store()
		defer { try? FileManager.default.removeItem(at: store.directory) }
		let mine = [ImageDraft.key(radio: 1, user: 5), ImageDraft.key(radio: 1, channel: 0)]
		let other = ImageDraft.key(radio: 12, user: 5)
		for key in mine + [other] {
			try store.save(draft(), for: key)
		}

		store.deleteAll(radio: 1)

		#expect(mine.allSatisfy { store.load($0) == nil })
		#expect(store.load(other) != nil)
	}

	/// Fails if a photo that cannot be written leaves a draft without it, which would replace the stored one.
	@Test func aPhotoThatCannotBeWrittenFailsTheSave() {
		let model = model()
		model.setPhoto(PhotoPixels(width: 0, height: 0, bgra: Data()))

		#expect(throws: CocoaError.self) { try model.imageDraft }
	}

	/// Fails if a damaged draft, or another version's, is opened, kept or crashes the editor.
	@Test(arguments: ["not json", "version", "numbers", "photo"]) func aDraftThatCannotBeReadIsDeleted(damage: String) throws {
		let store = store()
		defer { try? FileManager.default.removeItem(at: store.directory) }
		var draft = ImageDraft(items: [SketchItem(argb: 0xFF000000, shape: line(20))])
		switch damage {
		case "version": draft.version = ImageDraft.currentVersion + 1
		case "numbers": draft.quarterTurns = -1
		case "photo": draft.photo = Data([1, 2, 3])
		default: break
		}
		try store.save(draft, for: "user-1")
		let file = store.directory.appending(path: "user-1.json")
		if damage == "not json" { try Data("{".utf8).write(to: file) }

		#expect(store.load("user-1") == nil)
		#expect(!FileManager.default.fileExists(atPath: file.path))
	}
}
