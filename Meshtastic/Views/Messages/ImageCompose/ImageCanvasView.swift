//
//  ImageCanvasView.swift
//  Meshtastic
//

import PhotosUI
import SwiftUI

/// An im4 packet, decoded again only when its bytes change.
struct Im4Preview: View, Equatable {
	let data: Data

	var body: some View {
		Im4ImageView(data: data)
	}
}

/// What a photo drag started from: the photo's middle, and how far the finger had already gone.
private struct DragStart {
	var center = CGPoint.zero
	var offset = CGSize.zero
}

/// What the receiver gets, with the gesture in progress drawn over it.
struct ImageCanvasView: View {
	let model: ImageComposeModel
	let movesPhoto: Bool
	@Binding var pickerItem: PhotosPickerItem?

	/// The handle's touch area is 44 points.
	private static let handleReach: CGFloat = 22

	@State private var dragged: DragStart?
	@State private var zoomStart: CGFloat?
	/// A pinch happened under the dragging finger, so the drag starts over from where the finger is.
	@State private var pinchedDuringDrag = false
	/// The photo has moved and no result since shows where it went.
	@State private var movedGeneration: Int?
	@State private var source: (id: UUID, image: CGImage)?
	@GestureState private var isTouching = false
	@GestureState private var isPinching = false
	/// For the hardware keyboard's Delete and arrow keys.
	@FocusState private var isFocused: Bool

	var body: some View {
		GeometryReader { geometry in
			let scale = geometry.size.width / model.canvasSize.width
			ZStack {
				Color.white
				if drawsItems {
					if model.state.photo != nil, let source {
						sourcePhoto(source.image, scale: scale)
					}
				} else if let shown = model.shown {
					Im4Preview(data: shown.data)
						.equatable()
						.accessibilityHidden(true)
				}
				overlay(scale: scale)
			}
			// A real element, since everything it is made of is hidden.
			.accessibilityElement(children: .ignore)
			.accessibilityLabel(accessibilityLabel)
			.accessibilityAddTraits(.isImage)
			.accessibilityActions { selectionActions }
			.focusable(model.captionEdit == nil)
			.focused($isFocused)
			.focusEffectDisabled()
			.onKeyPress(keys: [.delete, .deleteForward, .upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
				model.handleKey(press.key) ? .handled : .ignored
			}
			.onChange(of: model.selected) { _, selected in
				if selected != nil { isFocused = true }
			}
			.contentShape(Rectangle())
			.gesture(drag(scale: scale))
			.simultaneousGesture(magnify)
			// Outside the gestures, so that they do not take the button's tap.
			.overlay {
				if model.state.isEmpty && model.visibleDraft == nil && model.captionEdit == nil {
					emptyState
				}
			}
			.overlay(alignment: .topLeading) {
				ImageCaptionField(model: model, scale: scale)
			}
		}
		.aspectRatio(model.canvasSize.width / model.canvasSize.height, contentMode: .fit)
		.clipped()
		.border(Color.secondary.opacity(0.5))
		.onChange(of: isTouching) { _, touching in
			// A gesture the system cancels never ends.
			if !touching {
				endDrag()
			}
		}
		.onChange(of: isPinching) { _, pinching in
			if !pinching {
				zoomStart = nil
				model.lift(.pinch)
				model.liftPinch()
			}
		}
		.task(id: model.photo?.id) {
			guard let photo = model.photo, let image = photo.cgImage() else {
				source = nil
				return
			}
			source = (photo.id, image)
		}
	}

	private var accessibilityLabel: Text {
		let texts = model.shown?.texts ?? []
		guard !texts.isEmpty else { return Text("Image preview") }
		return Text(verbatim: ([String(localized: "Image preview")] + texts).joined(separator: ", "))
	}

	@ViewBuilder
	private var selectionActions: some View {
		if model.selectedItem != nil && model.captionEdit == nil {
			Button("Delete") { model.deleteSelected() }
			Button("Duplicate") { model.duplicateSelected() }
			Button("Move up") { model.moveSelected(by: CGSize(width: 0, height: -ImageComposeModel.nudge)) }
			Button("Move down") { model.moveSelected(by: CGSize(width: 0, height: ImageComposeModel.nudge)) }
			Button("Move left") { model.moveSelected(by: CGSize(width: -ImageComposeModel.nudge, height: 0)) }
			Button("Move right") { model.moveSelected(by: CGSize(width: ImageComposeModel.nudge, height: 0)) }
			Button("Smaller") { model.resizeSelected(larger: false) }
			Button("Larger") { model.resizeSelected(larger: true) }
		}
	}

	/// The items are drawn here, and not taken from the encoded preview.
	private var drawsItems: Bool {
		showsSource || model.isPreviewStale
	}

	private var showsSource: Bool {
		guard model.state.photo != nil else { return false }
		if model.shown == nil { return true }
		return movedGeneration == model.generation && model.status == .encoding
	}

	private var emptyState: some View {
		VStack(spacing: 12) {
			Text("Draw here, or add a photo")
				.foregroundStyle(Color(composeARGB: 0xFF44465F))
				.multilineTextAlignment(.center)
				.allowsHitTesting(false)
			PhotosPicker(selection: $pickerItem, matching: .images) {
				Label("Add photo", systemImage: "photo.badge.plus")
					.frame(minHeight: 32)
			}
			.buttonStyle(.borderedProminent)
		}
		.padding()
		.environment(\.colorScheme, .light)
	}

	private func sourcePhoto(_ image: CGImage, scale: CGFloat) -> some View {
		let crop = model.crop
		return Canvas { context, size in
			guard crop.width > 0 else { return }
			let factor = size.width / crop.width
			context.draw(
				Image(decorative: image, scale: 1),
				in: CGRect(
					x: -crop.minX * factor, y: -crop.minY * factor,
					width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor
				)
			)
		}
		.accessibilityHidden(true)
	}

	private func overlay(scale: CGFloat) -> some View {
		var items = drawsItems ? model.state.items : model.unencodedItems
		if drawsItems, let selected = model.selected, let preview = model.livePreview, items.indices.contains(selected) {
			items[selected] = preview
		}
		if let index = model.captionEdit?.index, items.indices.contains(index) {
			items.remove(at: index)
		}
		if let live = model.visibleDraft {
			items.append(SketchItem(argb: model.argb, shape: live))
		}
		let selection = model.captionEdit == nil && !movesPhoto ? model.livePreview ?? model.selectedItem : nil
		let canvas = model.canvasSize
		let frame = selection.map { model.hitFrame($0) }
		return Canvas { context, _ in
			var sketch = context
			sketch.scaleBy(x: scale, y: scale)
			for item in items {
				Self.draw(item, in: sketch, canvas: canvas)
			}
			if let selection, let frame {
				Self.drawSelection(selection, frame: frame, in: context, scale: scale, canvas: canvas)
			}
		}
		.accessibilityHidden(true)
	}

	/// An outline and 12 point handles, in view points.
	private static func drawSelection(_ item: SketchItem, frame: CGRect, in context: GraphicsContext, scale: CGFloat, canvas: CGSize) {
		let outline = Path(CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale))
		context.stroke(outline, with: .color(.white), lineWidth: 3)
		context.stroke(outline, with: .color(.black), style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
		for handle in item.handles(in: canvas) {
			let circle = Path(ellipseIn: CGRect(x: handle.x * scale - 6, y: handle.y * scale - 6, width: 12, height: 12))
			context.fill(circle, with: .color(.white))
			context.stroke(circle, with: .color(.black), lineWidth: 2)
		}
	}

	private static func draw(_ item: SketchItem, in context: GraphicsContext, canvas: CGSize) {
		let shading = GraphicsContext.Shading.color(Color(composeARGB: item.argb))
		func stroke(_ path: Path, _ width: CGFloat) {
			context.stroke(path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: .square, lineJoin: .miter, miterLimit: 4))
		}
		switch item.shape {
		case let .stroke(points, width, filled):
			guard let first = points.first else { return }
			if points.allSatisfy({ $0 == first }) {
				context.fill(Path(ellipseIn: CGRect(x: first.x - width / 2, y: first.y - width / 2, width: width, height: width)), with: shading)
				return
			}
			var path = Path()
			path.addLines(points)
			if filled {
				path.closeSubpath()
				context.fill(path, with: shading)
			}
			stroke(path, width)
		case let .line(from, to, width, arrow):
			var path = Path()
			path.addLines([from, to])
			if arrow {
				// kim4's arrow head: two strokes 3 widths long, 150 degrees from the direction of travel.
				let angle = atan2(to.y - from.y, to.x - from.x)
				for turn in [CGFloat.pi * 5 / 6, -CGFloat.pi * 5 / 6] {
					path.move(to: to)
					path.addLine(to: CGPoint(x: to.x + 3 * width * cos(angle + turn), y: to.y + 3 * width * sin(angle + turn)))
				}
			}
			stroke(path, width)
		case let .box(rect, width, filled, ellipse):
			let path = ellipse ? Path(ellipseIn: rect) : Path(rect)
			if filled {
				context.fill(path, with: shading)
			}
			stroke(path, width)
		case let .label(label):
			let frame = label.frame(in: canvas)
			if label.boxArgb != 0 {
				context.fill(Path(frame), with: .color(Color(composeARGB: label.boxArgb)))
			}
			var origin = label.origin
			var anchor = UnitPoint.topLeading
			if let boxWidth = label.boxWidth, label.alignment != .left {
				origin.x += label.alignment == .center ? boxWidth / 2 : boxWidth
				anchor = label.alignment == .center ? .top : .topTrailing
			}
			let text = Text(verbatim: label.text)
				.font(.system(size: label.fontSize))
				.foregroundColor(Color(composeARGB: item.argb))
			if frame.height > label.fontSize * 1.5 {
				context.draw(text, in: frame.insetBy(dx: -1, dy: 0))
			} else {
				context.draw(text, at: origin, anchor: anchor)
			}
		}
	}

	// MARK: Gestures

	private func drag(scale: CGFloat) -> some Gesture {
		DragGesture(minimumDistance: 0)
			.updating($isTouching) { _, state, _ in state = true }
			.onChanged { value in
				let start = CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale)
				let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
				let offset = CGSize(width: point.x - start.x, height: point.y - start.y)
				if movesPhoto {
					model.touch(.drag)
					movePhoto(by: offset)
				} else {
					model.dragChanged(from: start, to: point, reach: Self.handleReach / scale)
				}
			}
			.onEnded { value in
				if !movesPhoto {
					let start = CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale)
					let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
					model.finishDrag(from: start, to: point, reach: Self.handleReach / scale)
					isFocused = true
				}
				endDrag()
			}
	}

	private func endDrag() {
		model.liftDrag()
		dragged = nil
		pinchedDuringDrag = false
		model.lift(.drag)
	}

	private func movePhoto(by offset: CGSize) {
		// A second finger means a pinch.
		guard model.state.photo != nil, zoomStart == nil, offset != .zero, let photo = model.photo else { return }
		let size = CGSize(width: photo.width, height: photo.height)
		let crop = model.crop
		if dragged == nil {
			let center = CGPoint(x: crop.midX / size.width, y: crop.midY / size.height)
			dragged = DragStart(center: center, offset: pinchedDuringDrag ? offset : .zero)
		}
		guard let dragged else { return }
		let start = dragged.center
		let offset = CGSize(width: offset.width - dragged.offset.width, height: offset.height - dragged.offset.height)
		let perUnit = crop.width / model.canvasSize.width
		var moved = model.state.transform
		moved.center = CGPoint(
			x: start.x - offset.width * perUnit / size.width,
			y: start.y - offset.height * perUnit / size.height
		)
		// Kept inside the photo, so that dragging back moves at once.
		let inside = moved.crop(photo: size, canvas: model.canvasSize)
		moved.center = CGPoint(x: inside.midX / size.width, y: inside.midY / size.height)
		model.continuousEdit { $0.transform = moved }
		movedGeneration = model.generation
	}

	private var magnify: some Gesture {
		MagnifyGesture(minimumScaleDelta: 0)
			.updating($isPinching) { _, state, _ in state = true }
			.onChanged { value in
				guard movesPhoto else { return model.pinchChanged(value.magnification) }
				guard model.state.photo != nil else { return }
				if zoomStart == nil {
					zoomStart = model.state.transform.zoom
					model.touch(.pinch)
				}
				dragged = nil
				pinchedDuringDrag = true
				let zoom = (zoomStart ?? 1) * value.magnification
				model.continuousEdit {
					$0.transform.zoom = min(max(zoom, PhotoTransform.zoomRange.lowerBound), PhotoTransform.zoomRange.upperBound)
				}
				movedGeneration = model.generation
			}
			.onEnded { _ in
				zoomStart = nil
				model.lift(.pinch)
				if !movesPhoto { model.pinchEnded() }
			}
	}
}
