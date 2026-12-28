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

/// What a drag started from.
private struct DragStart {
	/// The selected item, for the Select tool.
	var item: SketchItem?
	/// The photo's middle, and how far the finger had already gone, for a photo move.
	var center = CGPoint.zero
	var offset = CGSize.zero
}

/// What the receiver gets, with the gesture in progress drawn over it.
struct ImageCanvasView: View {
	let model: ImageComposeModel
	let movesPhoto: Bool
	@Binding var pickerItem: PhotosPickerItem?
	let onText: (CGPoint) -> Void

	@State private var live: SketchItem.Shape?
	@State private var dragged: DragStart?
	@State private var zoomStart: CGFloat?
	/// A pinch happened under the dragging finger, so the drag starts over from where the finger is.
	@State private var pinchedDuringDrag = false
	/// The photo has moved and no result since shows where it went.
	@State private var movedGeneration: Int?
	@State private var source: (id: UUID, image: CGImage)?
	@GestureState private var isTouching = false
	@GestureState private var isPinching = false

	var body: some View {
		GeometryReader { geometry in
			let scale = geometry.size.width / model.canvasSize.width
			ZStack {
				Color.white
				if showsSource, let source {
					sourcePhoto(source.image, scale: scale)
				} else if let shown = model.shown {
					Im4Preview(data: shown.data)
						.equatable()
						.accessibilityHidden(true)
				}
				overlay(scale: scale)
			}
			.contentShape(Rectangle())
			.gesture(drag(scale: scale))
			.simultaneousGesture(magnify)
			// Outside the gestures, so that they do not take the button's tap.
			.overlay {
				if model.state.isEmpty && live == nil {
					emptyState
				}
			}
		}
		.aspectRatio(model.canvasSize.width / model.canvasSize.height, contentMode: .fit)
		.clipped()
		.border(Color.secondary.opacity(0.5))
		.accessibilityElement(children: .contain)
		.accessibilityLabel(accessibilityLabel)
		.onChange(of: isTouching) { _, touching in
			// A gesture the system cancels never ends.
			if !touching {
				endDrag()
			}
		}
		.onChange(of: isPinching) { _, pinching in
			if !pinching {
				endPinch()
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
		return Text("Image preview") + Text(verbatim: ", " + texts.joined(separator: ", "))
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
		var items = showsSource ? model.state.items : model.unencodedItems
		if let live {
			items.append(SketchItem(argb: model.argb, shape: live))
		}
		let selection = model.tool == .select ? model.selectionBounds : nil
		return Canvas { context, _ in
			context.scaleBy(x: scale, y: scale)
			for item in items {
				Self.draw(item, in: context)
			}
			if let selection {
				let outline = Path(selection.insetBy(dx: -3, dy: -3))
				context.stroke(outline, with: .color(.white), lineWidth: 4 / scale)
				context.stroke(outline, with: .color(.black), style: StrokeStyle(lineWidth: 2 / scale, dash: [6 / scale, 4 / scale]))
			}
		}
		.accessibilityHidden(true)
	}

	private static func draw(_ item: SketchItem, in context: GraphicsContext) {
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
			if label.boxArgb != 0, let boxWidth = label.boxWidth {
				let box = CGRect(x: label.origin.x, y: label.origin.y, width: boxWidth, height: label.fontSize * 1.25)
				context.fill(Path(box), with: .color(Color(composeARGB: label.boxArgb)))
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
			context.draw(text, at: origin, anchor: anchor)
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
				model.touch(.drag)
				if movesPhoto {
					movePhoto(by: offset)
				} else if !model.isPickingColor {
					draw(from: start, to: point, offset: offset)
				}
			}
			.onEnded { value in
				let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
				if !movesPhoto {
					finish(at: point)
				}
				endDrag()
			}
	}

	private func endDrag() {
		live = nil
		dragged = nil
		pinchedDuringDrag = false
		model.lift(.drag)
	}

	private func endPinch() {
		zoomStart = nil
		model.lift(.pinch)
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

	private func draw(from start: CGPoint, to point: CGPoint, offset: CGSize) {
		let width = model.lineWidth.units
		let rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(offset.width), height: abs(offset.height))
		switch model.tool {
		case .select:
			if dragged == nil {
				model.select(at: start)
				dragged = DragStart(item: model.selected.map { model.state.items[$0] })
			}
			if let item = dragged?.item, hypot(offset.width, offset.height) > 3 {
				model.moveSelected(from: item, by: offset)
			}
		case .pen:
			if case let .stroke(points, _, _) = live {
				live = .stroke(points: points + [point], width: width, filled: model.fill)
			} else {
				live = .stroke(points: [start], width: width, filled: model.fill)
			}
		case .line, .arrow:
			live = .line(from: start, to: point, width: width, arrow: model.tool == .arrow)
		case .rectangle, .ellipse:
			live = .box(rect, width: width, filled: model.fill, ellipse: model.tool == .ellipse)
		case .text:
			break
		}
	}

	private func finish(at point: CGPoint) {
		if model.isPickingColor {
			model.pickColor(at: point)
			return
		}
		if model.tool == .text {
			onText(point)
			return
		}
		switch live {
		case .stroke:
			live.map(model.add)
		case let .line(from, to, _, _) where hypot(to.x - from.x, to.y - from.y) >= 4:
			live.map(model.add)
		case let .box(rect, _, _, _) where max(rect.width, rect.height) >= 4:
			live.map(model.add)
		default:
			break
		}
	}

	private var magnify: some Gesture {
		MagnifyGesture()
			.updating($isPinching) { _, state, _ in state = true }
			.onChanged { value in
				guard movesPhoto, model.state.photo != nil else { return }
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
			.onEnded { _ in endPinch() }
	}
}
