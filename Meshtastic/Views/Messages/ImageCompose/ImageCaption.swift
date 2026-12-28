//
//  ImageCaption.swift
//  Meshtastic
//
//  Typing a caption on the canvas.
//

import SwiftUI

/// What a caption says and how it looks.
struct CaptionStyle: Equatable, Sendable {
	var text = ""
	var size: CGFloat
	var background: Bool
	var alignment: ComposeAlignment
	var argb: UInt32

	func label(anchor: CGPoint, canvas: CGSize) -> SketchItem.Label {
		.placed(text, anchor: anchor, fontSize: size, color: argb, background: background, alignment: alignment, canvas: canvas)
	}
}

extension CaptionStyle {
	init(_ label: SketchItem.Label, argb: UInt32) {
		self.init(text: label.text, size: label.fontSize, background: label.boxArgb != 0, alignment: label.alignment, argb: argb)
	}
}

/// The caption being typed.
struct CaptionEdit: Equatable, Sendable {
	/// The item being changed, or nil for a new one.
	var index: Int?
	/// Where the caption goes. Nil follows the alignment, at the top.
	var anchor: CGPoint?
	var style: CaptionStyle
	var original: CaptionStyle?
}

extension ImageComposeModel {
	static let captionLength = 60

	func beginCaption(at point: CGPoint?) {
		finishCaption()
		selected = nil
		let style = CaptionStyle(size: textSize.units, background: textBackground, alignment: textAlignment, argb: argb)
		captionEdit = CaptionEdit(anchor: point, style: style)
	}

	func editCaption(_ index: Int) {
		guard state.items.indices.contains(index), let label = state.items[index].label else { return }
		let style = CaptionStyle(label, argb: state.items[index].argb)
		selected = nil
		captionEdit = CaptionEdit(index: index, anchor: label.anchor(for: label.alignment, in: canvasSize), style: style, original: style)
	}

	/// The caption as it would be added now, which is where the text field goes.
	var captionLabel: SketchItem.Label? {
		guard let captionEdit else { return nil }
		let edge = SketchItem.Label.margin
		let x: CGFloat
		switch captionEdit.style.alignment {
		case .left: x = edge
		case .center: x = canvasSize.width / 2
		case .right: x = canvasSize.width - edge
		}
		var label = captionEdit.style.label(anchor: captionEdit.anchor ?? CGPoint(x: x, y: edge), canvas: canvasSize)
		// An existing caption that nothing has changed stays where it is, even off the edge.
		if captionEdit.style == captionEdit.original, let index = captionEdit.index, let kept = state.items[index].label {
			label = kept
		}
		return label
	}

	func setCaptionText(_ text: String) {
		captionEdit?.style.text = String(text.prefix(Self.captionLength))
	}

	/// Adds or changes the caption. Empty text adds nothing, and deletes a caption that was there.
	func finishCaption() {
		guard var edited = captionEdit else { return }
		edited.style.text = edited.style.text.trimmingCharacters(in: .whitespacesAndNewlines)
		captionEdit = edited
		let label = captionLabel
		captionEdit = nil
		if edited.style.text.isEmpty {
			guard let index = edited.index else { return }
			edit { $0.items.remove(at: index) }
		} else if let label {
			let item = SketchItem(argb: edited.style.argb, shape: .label(label))
			if let index = edited.index {
				edit { $0.items[index] = item }
				selected = index
			} else {
				edit { $0.items.append(item) }
				selected = state.items.count - 1
			}
		}
	}

	func cancelCaption() {
		captionEdit = nil
	}

	/// Adds a caption placed by `point`, which is its top left, top middle or top right as `alignment` says.
	func addText(_ text: String, at point: CGPoint, size: ComposeTextSize, background: Bool, alignment: ComposeAlignment) {
		let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.captionLength))
		guard !text.isEmpty else { return }
		let style = CaptionStyle(text: text, size: size.units, background: background, alignment: alignment, argb: argb)
		add(.label(style.label(anchor: point, canvas: canvasSize)))
	}
}

/// The text field on the canvas, in the caption's own size and colors.
struct ImageCaptionField: View {
	let model: ImageComposeModel
	/// View points to a sketch unit.
	let scale: CGFloat
	@FocusState private var isFocused: Bool

	var body: some View {
		if let label = model.captionLabel, let style = model.captionEdit?.style {
			let empty = style.text.isEmpty
			// An empty caption has no width of its own.
			let width = empty ? max(label.fontSize * 4, label.boxWidth ?? 0) : label.wrapWidth(in: model.canvasSize)
			let x = max(min(label.origin.x, model.canvasSize.width - width), 0)
			TextField("Text", text: Binding(get: { style.text }, set: { type($0) }), axis: .vertical)
				.textFieldStyle(.plain)
				.font(.system(size: label.fontSize * scale))
				.foregroundStyle(Color(composeARGB: style.argb))
				.multilineTextAlignment(alignment(style.alignment))
				.submitLabel(.done)
				.focused($isFocused)
				// A little over, so that the field does not wrap a line that fits the result.
				.frame(width: width * scale + 4, alignment: .topLeading)
				.background(Color(composeARGB: label.boxArgb))
				.overlay(Rectangle().strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [4])))
				.environment(\.colorScheme, .light)
				.offset(x: x * scale, y: label.origin.y * scale)
				.onAppear { isFocused = true }
		}
	}

	/// The return key of a field that wraps types a line break, so it is taken as Done.
	private func type(_ text: String) {
		if text.contains("\n") {
			model.setCaptionText(text.replacingOccurrences(of: "\n", with: ""))
			model.finishCaption()
		} else {
			model.setCaptionText(text)
		}
	}

	private func alignment(_ alignment: ComposeAlignment) -> TextAlignment {
		switch alignment {
		case .left: return .leading
		case .center: return .center
		case .right: return .trailing
		}
	}
}

/// Size, background and alignment, for the caption being typed or the one selected.
struct ImageCaptionStyleControls: View {
	let model: ImageComposeModel

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			Picker("Text size", selection: Binding(get: { model.styledTextSize }, set: { $0.map(model.setTextSize) })) {
				ForEach(ComposeTextSize.allCases, id: \.self) { size in
					Text(size.title).tag(Optional(size))
				}
			}
			.pickerStyle(.segmented)
			.labelsHidden()
			Picker("Alignment", selection: Binding(get: { model.styledAlignment }, set: { model.setTextAlignment($0) })) {
				ForEach(ComposeAlignment.allCases, id: \.self) { alignment in
					Text(alignment.title).tag(alignment)
				}
			}
			.pickerStyle(.segmented)
			.labelsHidden()
			Toggle("Background", isOn: Binding(get: { model.styledBackground }, set: { model.setTextBackground($0) }))
				.toggleStyle(.button)
				.buttonStyle(.bordered)
		}
	}
}
