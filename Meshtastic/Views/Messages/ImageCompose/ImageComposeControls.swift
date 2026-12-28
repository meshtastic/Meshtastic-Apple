//
//  ImageComposeControls.swift
//  Meshtastic
//
//  The meter and the Draw tab.
//

import SwiftUI

/// How full a drawing is. A photo always fills the space, so it has no bar, only whether it is still improving.
struct ImageByteMeter: View {
	let model: ImageComposeModel
	@Environment(\.colorScheme) private var colorScheme

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			switch model.status {
			case .empty:
				EmptyView()
			case .tooMuch:
				error("Too much to send. Clear some of the drawing.")
			default:
				if model.state.photo == nil {
					bar
				} else if model.isImproving {
					Text("Improving…")
						.foregroundStyle(.secondary)
				}
				if model.status == .tooBig {
					error("Too big to send. Undo a few strokes or remove the photo.")
				} else if model.isAlmostFull {
					Text("Almost full")
				}
			}
		}
		.font(.footnote)
		.frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(accessibilityLabel)
	}

	/// Error 600 in light mode, as the design standards ask for error text.
	private var errorColor: Color {
		Color(composeARGB: colorScheme == .dark ? 0xFFFFB4AB : 0xFFBA1A1A)
	}

	private var bar: some View {
		Gauge(value: Double(min(model.shown?.byteCount ?? 0, model.maxBytes)), in: 0...Double(model.maxBytes)) {
			EmptyView()
		}
		.gaugeStyle(.accessoryLinearCapacity)
		.tint(model.status == .tooBig ? errorColor : .accentColor)
	}

	/// The bytes, which are not on screen, then whatever is.
	private var accessibilityLabel: Text {
		var parts: [String] = []
		if let shown = model.shown, model.status != .empty {
			parts.append(String(localized: "\(shown.byteCount) of \(model.maxBytes) bytes"))
		}
		switch model.status {
		case .tooMuch: parts.append(String(localized: "Too much to send. Clear some of the drawing."))
		case .tooBig: parts.append(String(localized: "Too big to send. Undo a few strokes or remove the photo."))
		case .empty: break
		default:
			if model.state.photo != nil && model.isImproving { parts.append(String(localized: "Improving…")) }
			if model.isAlmostFull { parts.append(String(localized: "Almost full")) }
		}
		return Text(verbatim: parts.joined(separator: ", "))
	}

	private func error(_ message: LocalizedStringKey) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 6) {
			Image(systemName: "exclamationmark.triangle.fill")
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
	let model: ImageComposeModel
	@Environment(\.self) private var environment

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			if model.captionEdit != nil {
				HStack {
					Button("Cancel") { model.cancelCaption() }
						.buttonStyle(.bordered)
						.keyboardShortcut(.cancelAction)
					Spacer()
					Button("Done") { model.finishCaption() }
						.buttonStyle(.borderedProminent)
				}
				ImageCaptionStyleControls(model: model)
				colors
			} else {
				if model.selectedItem != nil {
					ImageSelectionRow(model: model)
				}
				tools
				if model.tool == .select {
					ImageElementStepper(model: model)
				}
				colors
				options
			}
		}
	}

	/// One row where it fits, else two, so that no tool is cut off.
	private var tools: some View {
		ViewThatFits(in: .horizontal) {
			HStack(spacing: 4) {
				toolButtons(ComposeTool.allCases)
			}
			VStack(alignment: .leading, spacing: 4) {
				HStack(spacing: 4) {
					toolButtons(Array(ComposeTool.allCases.prefix(4)))
				}
				HStack(spacing: 4) {
					toolButtons(Array(ComposeTool.allCases.dropFirst(4)))
				}
			}
		}
	}

	private func toolButtons(_ tools: [ComposeTool]) -> some View {
		ForEach(tools, id: \.self) { tool in
			Toggle(isOn: Binding(get: { model.tool == tool }, set: { _ in model.tool = tool })) {
				Image(systemName: tool.symbol)
					.font(.title3)
					.frame(minWidth: 24, minHeight: 32)
			}
			.toggleStyle(.button)
			.accessibilityLabel(Text(tool.title))
			.help(Text(tool.title))
		}
	}

	private var colors: some View {
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 0) {
				ForEach(swatches, id: \.argb) { swatch($0.argb, name: Text($0.name)) }
				if let picked = model.pickedArgb, !swatches.contains(where: { $0.argb == picked }) {
					swatch(picked, name: Text("Color"))
				}
				ColorPicker("Custom color", selection: customColor, supportsOpacity: false)
					.labelsHidden()
					.frame(width: 44, height: 44)
				if model.state.photo != nil && model.captionEdit == nil {
					Toggle(isOn: Binding(get: { model.isPickingColor }, set: { model.isPickingColor = $0 })) {
						Image(systemName: "eyedropper")
							.frame(minWidth: 24, minHeight: 32)
					}
					.toggleStyle(.button)
					.accessibilityLabel(Text("Pick a color from the photo"))
					.help(Text("Pick a color from the photo"))
				}
			}
		}
	}

	/// The system's picker, with its color rounded to what an im4 image can hold.
	private var customColor: Binding<Color> {
		Binding(
			get: { Color(composeARGB: model.styledArgb) },
			set: { color in
				let argb = imageColor(color.resolve(in: environment))
				guard argb != model.styledArgb else { return }
				model.pickedArgb = argb
				model.setColor(argb, coalescing: true)
			}
		)
	}

	private func swatch(_ argb: UInt32, name: Text) -> some View {
		let isSelected = model.styledArgb == argb
		let isLight = SketchItem.Label.isLight(argb)
		return Button {
			model.setColor(argb)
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

	/// The selected item's options, or else the tool's.
	@ViewBuilder
	private var options: some View {
		if let item = model.selectedItem {
			if item.label != nil {
				ImageCaptionStyleControls(model: model)
			} else {
				strokeOptions(fills: item.isFilled != nil)
			}
		} else {
			switch model.tool {
			case .select:
				EmptyView()
			case .pen, .rectangle, .ellipse:
				strokeOptions(fills: true)
			case .line, .arrow:
				strokeOptions(fills: false)
			case .text:
				Button {
					model.beginCaption(at: nil)
				} label: {
					Label("Add text", systemImage: "plus")
						.frame(minHeight: 32)
				}
				.buttonStyle(.bordered)
				ImageCaptionStyleControls(model: model)
			}
		}
	}

	private func strokeOptions(fills: Bool) -> some View {
		HStack(spacing: 12) {
			Picker("Line width", selection: Binding(get: { model.styledWidth }, set: { $0.map(model.setLineWidth) })) {
				ForEach(ComposeLineWidth.allCases, id: \.self) { width in
					Text(width.title).tag(Optional(width))
				}
			}
			.pickerStyle(.segmented)
			.labelsHidden()
			if fills {
				Toggle(isOn: Binding(get: { model.styledFill }, set: { model.setFill($0) })) {
					Label("Fill", systemImage: model.styledFill ? "checkmark.square" : "square")
				}
				.toggleStyle(.button)
				.buttonStyle(.bordered)
			}
		}
	}
}

/// A color as 0xAARRGGBB with the 4 bits a channel an im4 image holds.
func imageColor(_ color: Color.Resolved) -> UInt32 {
	func channel(_ value: Float) -> UInt32 { UInt32((min(max(value, 0), 1) * 15).rounded()) * 17 }
	return 0xFF000000 | channel(color.red) << 16 | channel(color.green) << 8 | channel(color.blue)
}
