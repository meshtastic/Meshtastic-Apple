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
		model.add(line(20))
		model.selected = 0
		let original = model.state.items[0]

		model.beginContinuousEdit()
		model.moveSelected(from: original, by: CGSize(width: 10, height: 0))
		model.moveSelected(from: original, by: CGSize(width: 30, height: 0))
		model.endContinuousEdit()
		#expect(model.state.items[0].shape == line(50))
		model.undo()

		#expect(model.state.items == [original])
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

		model.dragChanged()
		model.setDraft(line(20))
		model.commitDraft()
		model.liftDraft()
		#expect(model.state.items.map(\.shape) == [line(20)])

		model.dragChanged()
		model.setDraft(line(40))
		model.liftDraft()
		model.commitDraft()
		#expect(model.state.items.map(\.shape) == [line(20), line(40)])
	}

	/// Fails if a canceled drag stays on screen, or is committed by the next touch.
	@Test func aCanceledDragIsDiscarded() {
		let model = model()
		model.setDraft(line(20))

		model.liftDraft()
		#expect(model.visibleDraft == nil)
		model.dragChanged()
		model.commitDraft()

		#expect(model.state.items.isEmpty)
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
