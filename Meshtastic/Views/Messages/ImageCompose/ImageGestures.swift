//
//  ImageGestures.swift
//  Meshtastic
//
//  What a finger on the canvas does in the Draw tab. Gesture state resets alike for a finished and a canceled
//  gesture, so a lifted one is hidden and kept: only its end commits it, whichever comes first.
//

import CoreGraphics
import Foundation

struct CanvasDrag {
	enum Kind: Equatable {
		case draw, move, pickColor, ignored
		case handle(Int)
	}

	var start: CGPoint
	var point: CGPoint
	var kind: Kind
	var hasMoved = false
	/// The drag started away from an item that was selected.
	var hadSelection = false
	/// The drag selected the item it is on, so a tap is not a second one.
	var didSelect = false
}

enum SelectionHit: Equatable {
	case handle(Int), body, outside
}

extension ImageComposeModel {
	/// A finger that moves less than this is a tap.
	static let tapSlop: CGFloat = 3

	/// What `point` is on the selected item. A handle reaches `reach` units, but not past halfway to the
	/// middle, so that an item too small for its handles can still be moved.
	func hit(at point: CGPoint, reach: CGFloat) -> SelectionHit {
		guard let item = selectedItem else { return .outside }
		let frame = hitFrame(item)
		let toMiddle = hypot(point.x - frame.midX, point.y - frame.midY)
		let nearest = item.handles(in: canvasSize).enumerated()
			.map { (index: $0.offset, distance: hypot(point.x - $0.element.x, point.y - $0.element.y)) }
			.min { $0.distance < $1.distance }
		if let nearest, nearest.distance <= reach, nearest.distance < toMiddle { return .handle(nearest.index) }
		return frame.contains(point) ? .body : .outside
	}

	/// The dashed frame, with a side too thin to take hold of widened to twice the slop.
	func hitFrame(_ item: SketchItem) -> CGRect {
		let frame = item.drawnFrame(in: canvasSize)
		return frame.insetBy(dx: min(0, frame.width / 2 - Self.hitSlop), dy: min(0, frame.height / 2 - Self.hitSlop))
	}

	/// The finger is down at `start` and now at `point`.
	func dragChanged(from start: CGPoint, to point: CGPoint, reach: CGFloat) {
		if drag == nil || isDragLifted || drag?.start != start {
			beginDrag(at: start, reach: reach)
		}
		guard var drag else { return }
		drag.point = point
		let offset = CGSize(width: point.x - start.x, height: point.y - start.y)
		drag.hasMoved = drag.hasMoved || hypot(offset.width, offset.height) > Self.tapSlop
		self.drag = drag
		switch drag.kind {
		case .draw:
			draw(from: start, to: point)
		case .move:
			if drag.hasMoved { preview = selectedItem?.moved(by: offset) }
		case let .handle(index):
			if drag.hasMoved { preview = selectedItem?.movingHandle(index, by: offset, in: canvasSize) }
		case .pickColor, .ignored:
			break
		}
	}

	/// The finger came up.
	func endDrag() {
		guard let drag else { return }
		let shape = draft
		let changed = preview
		discardDrag()
		// With the Text tool, a tap on a caption opens it rather than starting another on top.
		if tool == .text, !drag.hasMoved, drag.kind != .ignored, drag.kind != .pickColor, let index = captionIndex(at: drag.point) {
			editCaption(index)
			return
		}
		switch drag.kind {
		case .ignored:
			break
		case .pickColor:
			pickColor(at: drag.point)
		case .move, .handle:
			if let selected, let changed {
				edit { $0.items[selected] = changed }
			} else if !drag.hasMoved, !drag.didSelect, drag.kind == .move, selectedItem?.label != nil, let selected {
				editCaption(selected)
			}
		case .draw:
			if tool == .text {
				let onlyDeselects = drag.hadSelection && !drag.hasMoved && itemIndex(at: drag.point) == nil
				selected = nil
				if !onlyDeselects { beginCaption(at: drag.point) }
			} else if drag.hasMoved || tool == .pen {
				commit(shape)
			} else {
				selected = nil
			}
		}
	}

	/// The finger came up at `point`. SwiftUI may have reset the gesture's state first, which lifted this drag.
	func finishDrag(from start: CGPoint, to point: CGPoint, reach: CGFloat) {
		if drag?.start == start { isDragLifted = false }
		dragChanged(from: start, to: point, reach: reach)
		endDrag()
	}

	/// The drag's gesture reset, after it finished or because it was canceled.
	func liftDrag() {
		isDragLifted = true
	}

	var visibleDraft: SketchItem.Shape? { isDragLifted ? nil : draft }

	/// The selected item as a gesture under way would leave it.
	var livePreview: SketchItem? {
		(isPinchLifted ? nil : pinchPreview) ?? (isDragLifted ? nil : preview)
	}

	/// Two fingers: an unfinished shape or move is dropped, and the selected item is scaled.
	func pinchChanged(_ magnification: CGFloat) {
		if !isPinching || isPinchLifted {
			isPinching = true
			isPinchLifted = false
			// Where the move had it, so that the second finger does not send it back.
			pinchBase = (isDragLifted ? nil : preview) ?? selectedItem
			draft = nil
			preview = nil
			drag?.kind = .ignored
		}
		pinchPreview = pinchBase?.scaled(by: magnification, in: canvasSize)
	}

	func pinchEnded() {
		if let selected, let pinchPreview {
			edit { $0.items[selected] = pinchPreview }
		}
		pinchPreview = nil
		isPinching = false
		isPinchLifted = false
	}

	func liftPinch() {
		isPinchLifted = true
	}

	private func beginDrag(at start: CGPoint, reach: CGFloat) {
		discardDrag()
		var next = CanvasDrag(start: start, point: start, kind: .draw)
		if captionEdit != nil {
			// A tap outside the text field.
			finishCaption()
			next.kind = .ignored
		} else if isPinching && !isPinchLifted {
			next.kind = .ignored
		} else if isPickingColor {
			next.kind = .pickColor
		} else {
			switch tool == .pen ? .outside : hit(at: start, reach: reach) {
			case let .handle(index):
				next.kind = .handle(index)
			case .body:
				next.kind = .move
			case .outside:
				if tool == .select {
					select(at: start)
					next.kind = selected == nil ? .draw : .move
					next.didSelect = true
				} else {
					next.hadSelection = selected != nil
				}
			}
		}
		drag = next
	}

	private func discardDrag() {
		drag = nil
		draft = nil
		preview = nil
		isDragLifted = false
	}

	private func draw(from start: CGPoint, to point: CGPoint) {
		let width = lineWidth.units
		let rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
		switch tool {
		case .pen:
			if case let .stroke(points, _, _) = draft {
				draft = .stroke(points: points + [point], width: width, filled: fill)
			} else {
				draft = .stroke(points: [start], width: width, filled: fill)
			}
		case .line, .arrow:
			draft = .line(from: start, to: point, width: width, arrow: tool == .arrow)
		case .rectangle, .ellipse:
			draft = .box(rect, width: width, filled: fill, ellipse: tool == .ellipse)
		case .select, .text:
			break
		}
	}

	/// Adds what was drawn. A line or box under 4 units long is dropped.
	private func commit(_ shape: SketchItem.Shape?) {
		switch shape {
		case let .line(from, to, _, _) where hypot(to.x - from.x, to.y - from.y) < 4:
			break
		case let .box(rect, _, _, _) where max(rect.width, rect.height) < 4:
			break
		default:
			shape.map(add)
		}
	}
}
