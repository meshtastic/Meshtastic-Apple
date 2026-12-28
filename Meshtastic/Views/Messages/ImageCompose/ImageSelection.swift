//
//  ImageSelection.swift
//  Meshtastic
//
//  The selected item: picking it, restyling it, and changing it without dragging.
//

import SwiftUI

extension ImageComposeModel {
	/// How far the buttons move and resize.
	static let nudge: CGFloat = 8

	var selectedItem: SketchItem? {
		selected.flatMap { state.items.indices.contains($0) ? state.items[$0] : nil }
	}

	/// The topmost item at `point`. A caption is found by the box the editor draws, the rest by kim4.
	func itemIndex(at point: CGPoint) -> Int? {
		state.items.indices.reversed().first { index in
			let item = state.items[index]
			if item.label != nil { return hitFrame(item).contains(point) }
			return ImageEncoder.itemIndex(at: point, in: [item], canvas: canvasSize, slop: Self.hitSlop) != nil
		}
	}

	/// Delete and the arrow keys, for the selected item. Whether the key was used.
	func handleKey(_ key: KeyEquivalent) -> Bool {
		guard selectedItem != nil, captionEdit == nil else { return false }
		let step = Self.nudge
		switch key {
		case .delete, .deleteForward: deleteSelected()
		case .upArrow: moveSelected(by: CGSize(width: 0, height: -step))
		case .downArrow: moveSelected(by: CGSize(width: 0, height: step))
		case .leftArrow: moveSelected(by: CGSize(width: -step, height: 0))
		case .rightArrow: moveSelected(by: CGSize(width: step, height: 0))
		default: return false
		}
		return true
	}

	func captionIndex(at point: CGPoint) -> Int? {
		state.items.indices.reversed().first { state.items[$0].label != nil && hitFrame(state.items[$0]).contains(point) }
	}

	func select(at point: CGPoint) {
		selected = itemIndex(at: point)
	}

	/// Selects the next or previous item, so that no element needs a precise tap.
	func selectNext(_ step: Int) {
		let count = state.items.count
		guard count > 0 else { return }
		let start = selected ?? (step > 0 ? -1 : 0)
		selected = ((start + step) % count + count) % count
	}

	func deleteSelected() {
		guard let index = selected, state.items.indices.contains(index) else { return }
		selected = nil
		edit { $0.items.remove(at: index) }
	}

	func duplicateSelected() {
		guard let item = selectedItem else { return }
		edit { $0.items.append(item.moved(by: CGSize(width: 2 * Self.nudge, height: 2 * Self.nudge))) }
		selected = state.items.count - 1
	}

	func moveSelected(by offset: CGSize) {
		guard let selected, let item = selectedItem else { return }
		edit { $0.items[selected] = item.moved(by: offset) }
	}

	/// Makes the selected item's longer side, or a caption's font, a step larger or smaller.
	func resizeSelected(larger: Bool) {
		guard let selected, let item = selectedItem else { return }
		let size: CGFloat
		if let label = item.label {
			size = label.fontSize
		} else {
			let frame = item.frame(in: canvasSize)
			size = max(frame.width, frame.height)
		}
		guard size > 0 else { return }
		let step = item.label == nil ? Self.nudge : Self.nudge / 2
		let resized = item.scaled(by: (size + (larger ? step : -step)) / size, in: canvasSize)
		edit { $0.items[selected] = resized }
	}

	// MARK: Style, the selected item's or else the next one's

	var styledArgb: UInt32 { captionEdit?.style.argb ?? selectedItem?.argb ?? argb }
	var styledFill: Bool { selectedItem?.isFilled ?? fill }

	var styledWidth: ComposeLineWidth? {
		guard let width = selectedItem?.lineWidth else { return lineWidth }
		return ComposeLineWidth.allCases.first { $0.units == width }
	}

	var styledTextSize: ComposeTextSize? {
		guard let size = captionEdit?.style.size ?? selectedItem?.label?.fontSize else { return textSize }
		return ComposeTextSize.allCases.first { $0.units == size }
	}

	var styledBackground: Bool {
		captionEdit?.style.background ?? selectedItem?.label.map { $0.boxArgb != 0 } ?? textBackground
	}

	var styledAlignment: ComposeAlignment {
		captionEdit?.style.alignment ?? selectedItem?.label?.alignment ?? textAlignment
	}

	/// `coalescing` joins a run of colors for one item, as a color picker sends them, into one undo step.
	func setColor(_ color: UInt32, coalescing: Bool = false) {
		argb = color
		isPickingColor = false
		if captionEdit != nil {
			captionEdit?.style.argb = color
			return
		}
		guard let selected, var item = selectedItem, item.argb != color else { return }
		item.argb = color
		if case var .label(label) = item.shape, label.boxArgb != 0 {
			label.boxArgb = SketchItem.Label.isLight(color) ? 0xFF000000 : 0xFFFFFFFF
			item.shape = .label(label)
		}
		let change: (inout ImageComposeSnapshot) -> Void = { $0.items[selected] = item }
		if coalescing && colorRun == selected {
			amend(change)
		} else {
			edit(change)
		}
		colorRun = coalescing ? selected : nil
	}

	func setLineWidth(_ width: ComposeLineWidth) {
		lineWidth = width
		restyle { item in
			switch item.shape {
			case let .stroke(points, _, filled):
				item.shape = .stroke(points: points, width: width.units, filled: filled)
			case let .line(from, to, _, arrow):
				item.shape = .line(from: from, to: to, width: width.units, arrow: arrow)
			case let .box(rect, _, filled, ellipse):
				item.shape = .box(rect, width: width.units, filled: filled, ellipse: ellipse)
			case .label:
				break
			}
		}
	}

	func setFill(_ filled: Bool) {
		fill = filled
		restyle { item in
			switch item.shape {
			case let .stroke(points, width, _):
				item.shape = .stroke(points: points, width: width, filled: filled)
			case let .box(rect, width, _, ellipse):
				item.shape = .box(rect, width: width, filled: filled, ellipse: ellipse)
			case .line, .label:
				break
			}
		}
	}

	func setTextSize(_ size: ComposeTextSize) {
		textSize = size
		restyleCaption { $0.size = size.units }
	}

	func setTextBackground(_ background: Bool) {
		textBackground = background
		restyleCaption { $0.background = background }
	}

	func setTextAlignment(_ alignment: ComposeAlignment) {
		textAlignment = alignment
		restyleCaption { $0.alignment = alignment }
	}

	private func restyle(_ change: (inout SketchItem) -> Void) {
		guard captionEdit == nil, let selected, var item = selectedItem else { return }
		change(&item)
		edit { $0.items[selected] = item }
	}

	private func restyleCaption(_ change: (inout CaptionStyle) -> Void) {
		if captionEdit != nil {
			if var style = captionEdit?.style {
				change(&style)
				captionEdit?.style = style
			}
			return
		}
		restyle { item in
			guard let label = item.label else { return }
			var style = CaptionStyle(label, argb: item.argb)
			change(&style)
			item.shape = .label(style.label(anchor: label.anchor(for: style.alignment, in: canvasSize), canvas: canvasSize))
		}
	}
}

/// Previous and next, for the Select tool.
struct ImageElementStepper: View {
	let model: ImageComposeModel

	var body: some View {
		HStack(spacing: 12) {
			ImageIconButton(title: "Previous element", symbol: "chevron.backward") { model.selectNext(-1) }
				.disabled(model.state.items.isEmpty)
			ImageIconButton(title: "Next element", symbol: "chevron.forward") { model.selectNext(1) }
				.disabled(model.state.items.isEmpty)
			if let selected = model.selected, selected < model.state.items.count {
				Text("Element \(selected + 1) of \(model.state.items.count)")
					.font(.footnote)
					.monospacedDigit()
			}
		}
	}
}

/// What can be done to the selected item without dragging.
struct ImageSelectionRow: View {
	let model: ImageComposeModel
	@State private var isAdjusting = false

	var body: some View {
		HStack(spacing: 8) {
			if model.selectedItem?.label != nil {
				ImageIconButton(title: "Edit text", symbol: "character.cursor.ibeam") {
					if let selected = model.selected { model.editCaption(selected) }
				}
			}
			ImageIconButton(title: "Duplicate", symbol: "plus.square.on.square") { model.duplicateSelected() }
			ImageIconButton(title: "Move and resize", symbol: "arrow.up.and.down.and.arrow.left.and.right") { isAdjusting = true }
				.popover(isPresented: $isAdjusting) {
					adjust
						.padding()
						.presentationCompactAdaptation(.popover)
				}
			Spacer()
			ImageIconButton(title: "Delete", symbol: "trash", role: .destructive) { model.deleteSelected() }
		}
	}

	private var adjust: some View {
		VStack(spacing: 8) {
			ImageIconButton(title: "Move up", symbol: "arrow.up") { model.moveSelected(by: CGSize(width: 0, height: -ImageComposeModel.nudge)) }
			HStack(spacing: 8) {
				ImageIconButton(title: "Move left", symbol: "arrow.left") { model.moveSelected(by: CGSize(width: -ImageComposeModel.nudge, height: 0)) }
				ImageIconButton(title: "Move down", symbol: "arrow.down") { model.moveSelected(by: CGSize(width: 0, height: ImageComposeModel.nudge)) }
				ImageIconButton(title: "Move right", symbol: "arrow.right") { model.moveSelected(by: CGSize(width: ImageComposeModel.nudge, height: 0)) }
			}
			HStack(spacing: 8) {
				ImageIconButton(title: "Smaller", symbol: "minus") { model.resizeSelected(larger: false) }
				ImageIconButton(title: "Larger", symbol: "plus") { model.resizeSelected(larger: true) }
			}
		}
	}
}

struct ImageIconButton: View {
	let title: LocalizedStringKey
	let symbol: String
	var role: ButtonRole?
	let action: () -> Void

	var body: some View {
		Button(role: role, action: action) {
			Image(systemName: symbol)
				.frame(minWidth: 28, minHeight: 32)
		}
		.buttonStyle(.bordered)
		.accessibilityLabel(Text(title))
		.help(Text(title))
	}
}
