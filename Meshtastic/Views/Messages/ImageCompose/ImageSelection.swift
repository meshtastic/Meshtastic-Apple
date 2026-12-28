//
//  ImageSelection.swift
//  Meshtastic
//
//  The Select tool.
//

import SwiftUI

extension ImageComposeModel {
	/// Selects the topmost item at `point`, or nothing.
	func select(at point: CGPoint) {
		selected = ImageEncoder.itemIndex(at: point, in: state.items, canvas: canvasSize, slop: Self.hitSlop)
	}

	var selectionBounds: CGRect? {
		selected.flatMap { ImageEncoder.bounds(of: $0, in: state.items, canvas: canvasSize) }
	}

	/// Puts the selected item `offset` away from where `original` is.
	func moveSelected(from original: SketchItem, by offset: CGSize) {
		guard let selected, state.items.indices.contains(selected) else { return }
		continuousEdit { $0.items[selected] = original.moved(by: offset) }
	}

	func deleteSelected() {
		guard let index = selected, state.items.indices.contains(index) else { return }
		selected = nil
		edit { $0.items.remove(at: index) }
	}

	/// Selects the next or previous item, so that no element needs a precise tap.
	func selectNext(_ step: Int) {
		let count = state.items.count
		guard count > 0 else { return }
		let start = selected ?? (step > 0 ? -1 : 0)
		selected = ((start + step) % count + count) % count
	}
}

struct ImageSelectionControls: View {
	let model: ImageComposeModel

	var body: some View {
		HStack(spacing: 12) {
			button("Previous element", symbol: "chevron.backward") { model.selectNext(-1) }
				.disabled(model.state.items.isEmpty)
			button("Next element", symbol: "chevron.forward") { model.selectNext(1) }
				.disabled(model.state.items.isEmpty)
			if let selected = model.selected, selected < model.state.items.count {
				Text("Element \(selected + 1) of \(model.state.items.count)")
					.font(.footnote)
					.monospacedDigit()
			}
			Spacer()
			button("Delete", symbol: "trash", role: .destructive) { model.deleteSelected() }
				.disabled(model.selected == nil)
		}
	}

	private func button(_ title: LocalizedStringKey, symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
		Button(role: role, action: action) {
			Image(systemName: symbol)
				.frame(minWidth: 44, minHeight: 44)
		}
		.buttonStyle(.bordered)
		.accessibilityLabel(Text(title))
		.help(Text(title))
	}
}
