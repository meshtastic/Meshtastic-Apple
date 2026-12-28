//
//  ImageComposeControls.swift
//  Meshtastic
//
//  The byte meter, the Draw tab and the text sheet.
//

import SwiftUI

struct ImageByteMeter: View {
	let model: ImageComposeModel
	@Environment(\.colorScheme) private var colorScheme

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			if model.status != .empty {
				meter
			}
		}
		.font(.footnote)
		.frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
		.accessibilityElement(children: .combine)
	}

	private var isError: Bool {
		model.status == .tooBig || model.status == .tooMuch
	}

	/// Error 600 in light mode, as the design standards ask for error text.
	private var errorColor: Color {
		Color(composeARGB: colorScheme == .dark ? 0xFFFFB4AB : 0xFFBA1A1A)
	}

	@ViewBuilder
	private var meter: some View {
		if model.status == .tooMuch {
			error("Too much to send. Clear some of the drawing.")
		} else {
			HStack(spacing: 6) {
				if isError {
					Image(systemName: "exclamationmark.triangle.fill")
						.accessibilityHidden(true)
				}
				if let shown = model.shown, model.status != .encoding {
					Text("\(shown.byteCount) of \(model.maxBytes) bytes")
						.monospacedDigit()
					if !model.isRefined {
						Text("Improving…")
							.foregroundStyle(.secondary)
					}
				} else {
					ProgressView()
						.controlSize(.small)
				}
			}
			.foregroundStyle(isError ? errorColor : .primary)
			Gauge(value: Double(min(model.shown?.byteCount ?? 0, model.maxBytes)), in: 0...Double(model.maxBytes)) {
				EmptyView()
			}
			.gaugeStyle(.accessoryLinearCapacity)
			.tint(isError ? errorColor : .accentColor)
			.accessibilityHidden(true)
			if model.status == .tooBig {
				error("Too big to send. Undo a few strokes or remove the photo.")
			} else if let shown = model.shown, model.state.photo != nil {
				Text("\(shown.width) x \(shown.height) cells, \(shown.colors) colors")
					.foregroundStyle(.secondary)
			}
		}
	}

	private func error(_ message: LocalizedStringKey) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 6) {
			if model.status == .tooMuch {
				Image(systemName: "exclamationmark.triangle.fill")
					.accessibilityHidden(true)
			}
			Text(message)
				.fixedSize(horizontal: false, vertical: true)
		}
		.foregroundStyle(errorColor)
	}
}

/// The drawing colors, which are the image's and not the app's palette.
@MainActor private let swatches: [(argb: UInt32, name: LocalizedStringKey)] = [
	(0xFF000000, "Black"), (0xFFFFFFFF, "White"), (0xFFDD2222, "Red"), (0xFF22AA44, "Green"),
	(0xFF2255DD, "Blue"), (0xFFFFCC00, "Yellow"), (0xFF888888, "Gray"), (0xFFFF8800, "Orange"),
	(0xFF8833CC, "Purple"), (0xFFFF66AA, "Pink"), (0xFF885522, "Brown"), (0xFF22CCDD, "Cyan")
]

struct ImageDrawControls: View {
	@Bindable var model: ImageComposeModel
	let onAddText: () -> Void

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			tools
			colors
			options
		}
	}

	private var tools: some View {
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 4) {
				ForEach(ComposeTool.allCases, id: \.self) { tool in
					let isSelected = model.tool == tool
					Button {
						model.tool = tool
					} label: {
						Image(systemName: tool.symbol)
							.font(.title3)
							.frame(width: 44, height: 44)
							.background(RoundedRectangle(cornerRadius: 10).fill(isSelected ? Color.accentColor.opacity(0.2) : .clear))
							.overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? Color.primary : .clear, lineWidth: 2))
							.contentShape(Rectangle())
					}
					.buttonStyle(.plain)
					.accessibilityLabel(Text(tool.title))
					.accessibilityAddTraits(isSelected ? .isSelected : [])
					.help(Text(tool.title))
				}
			}
		}
	}

	private var colors: some View {
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 0) {
				ForEach(swatches, id: \.argb) { swatch($0.argb, name: Text($0.name)) }
				if let picked = model.pickedArgb, !swatches.contains(where: { $0.argb == picked }) {
					swatch(picked, name: Text("Color"))
				}
				if model.state.photo != nil {
					Button {
						model.isPickingColor.toggle()
					} label: {
						Image(systemName: "eyedropper")
							.frame(width: 44, height: 44)
							.background(Circle().fill(model.isPickingColor ? Color.accentColor.opacity(0.2) : .clear))
							.overlay(Circle().strokeBorder(model.isPickingColor ? Color.primary : .clear, lineWidth: 2))
							.contentShape(Rectangle())
					}
					.buttonStyle(.plain)
					.accessibilityLabel(Text("Pick a color from the photo"))
					.accessibilityAddTraits(model.isPickingColor ? .isSelected : [])
					.help(Text("Pick a color from the photo"))
				}
			}
		}
	}

	private func swatch(_ argb: UInt32, name: Text) -> some View {
		let isSelected = model.argb == argb
		let isLight = [0xFFFFFFFF, 0xFFFFCC00, 0xFF22CCDD].contains(argb)
		return Button {
			model.argb = argb
			model.isPickingColor = false
		} label: {
			Circle()
				.fill(Color(composeARGB: argb))
				.overlay(Circle().strokeBorder(Color.secondary, lineWidth: 1))
				.frame(width: 30, height: 30)
				.overlay {
					if isSelected {
						Image(systemName: "checkmark")
							.font(.footnote.bold())
							.foregroundStyle(isLight ? Color.black : Color.white)
					}
				}
				.frame(width: 44, height: 44)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.accessibilityLabel(name)
		.accessibilityAddTraits(isSelected ? .isSelected : [])
		.help(name)
	}

	@ViewBuilder
	private var options: some View {
		switch model.tool {
		case .select:
			ImageSelectionControls(model: model)
		case .pen, .rectangle, .ellipse:
			HStack(spacing: 12) {
				widthPicker
				Toggle(isOn: $model.fill) {
					Label("Fill", systemImage: model.fill ? "checkmark.square" : "square")
						.frame(minHeight: 32)
				}
				.toggleStyle(.button)
				.buttonStyle(.bordered)
			}
		case .line, .arrow:
			widthPicker
		case .text:
			Button(action: onAddText) {
				Label("Add text", systemImage: "plus")
					.frame(minHeight: 32)
			}
			.buttonStyle(.bordered)
		}
	}

	private var widthPicker: some View {
		ImageSegments(label: "Line width", options: ComposeLineWidth.allCases, title: \.title, selection: $model.lineWidth)
	}
}

/// A segmented choice 44 points tall, which the system's segmented control is not.
struct ImageSegments<Value: Hashable>: View {
	let label: LocalizedStringKey
	let options: [Value]
	let title: (Value) -> LocalizedStringKey
	@Binding var selection: Value

	var body: some View {
		HStack(spacing: 2) {
			ForEach(options, id: \.self) { option in
				let isSelected = selection == option
				Button {
					selection = option
				} label: {
					Text(title(option))
						.font(.subheadline.weight(isSelected ? .semibold : .regular))
						.lineLimit(1)
						.minimumScaleFactor(0.6)
						.frame(maxWidth: .infinity, minHeight: 44)
						.background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Color.accentColor.opacity(0.2) : .clear))
						.overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? Color.primary : .clear, lineWidth: 2))
						.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.accessibilityAddTraits(isSelected ? .isSelected : [])
			}
		}
		.padding(2)
		.background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.12)))
		.accessibilityElement(children: .contain)
		.accessibilityLabel(Text(label))
	}
}

/// Where new text goes. A nil point means the Add text button, which places it at the top.
struct ImageTextRequest: Identifiable {
	let id = UUID()
	var point: CGPoint?
}

struct ImageTextSheet: View {
	let model: ImageComposeModel
	let request: ImageTextRequest
	@Environment(\.dismiss) private var dismiss
	@State private var text = ""
	@State private var size = ComposeTextSize.medium
	@State private var background = false
	@State private var alignment = ComposeAlignment.left
	@FocusState private var isFocused: Bool

	var body: some View {
		NavigationStack {
			Form {
				TextField("Text", text: $text)
					.focused($isFocused)
					.onChange(of: text) { _, value in
						if value.count > 60 { text = String(value.prefix(60)) }
					}
					.onSubmit(add)
				ImageSegments(label: "Text size", options: ComposeTextSize.allCases, title: \.title, selection: $size)
				Toggle("Background", isOn: $background)
				ImageSegments(label: "Alignment", options: ComposeAlignment.allCases, title: \.title, selection: $alignment)
			}
			.navigationTitle("Add text")
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") { dismiss() }
				}
				ToolbarItem(placement: .confirmationAction) {
					Button("Add", action: add)
						.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
				}
			}
			.onAppear { isFocused = true }
		}
		.presentationDetents([.medium, .large])
	}

	private func add() {
		let edge: CGFloat
		switch alignment {
		case .left: edge = 16
		case .center: edge = model.canvasSize.width / 2
		case .right: edge = model.canvasSize.width - 16
		}
		model.addText(text, at: request.point ?? CGPoint(x: edge, y: 16), size: size, background: background, alignment: alignment)
		dismiss()
	}
}
