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

	/// A caption with `anchor` as its top left, top middle or top right as `alignment` says, moved as far as
	/// it takes to be inside the image. `argb` is the glyphs', which the background contrasts with.
	func label(anchor: CGPoint, canvas: CGSize) -> SketchItem.Label {
		var label = SketchItem.Label(text: text, origin: anchor, fontSize: size, alignment: alignment)
		let measured = SketchItem.Label.width(of: text, fontSize: size)
		if background || alignment != .left {
			// Room to spare: kim4 rounds the font size to whole cells, and a receiver's font may be wider.
			let width = min((measured * 1.2).rounded(.up), canvas.width)
			switch alignment {
			case .left: break
			case .center: label.origin.x -= width / 2
			case .right: label.origin.x -= width
			}
			label.boxWidth = width
			if background {
				label.boxArgb = SketchItem.Label.isLight(argb) ? 0xFF000000 : 0xFFFFFFFF
			}
		}
		let width = label.boxWidth ?? min(measured.rounded(.up), canvas.width)
		let height = SketchItem.Label.height(of: text, fontSize: size, width: width)
		label.origin.x = max(min(label.origin.x, canvas.width - width), 0)
		label.origin.y = max(min(label.origin.y, canvas.height - height), 0)
		return label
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

	/// Takes what a text field holds. The return key of a field that wraps types a line break, so it is Done.
	func typeCaption(_ text: String) {
		setCaptionText(text.replacingOccurrences(of: "\n", with: ""))
		if text.contains("\n") { finishCaption() }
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
			TextField("Text", text: Binding(get: { style.text }, set: { model.typeCaption($0) }), axis: .vertical)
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
				.task {
					// Inside a cover, focus set as the field appears is dropped.
					try? await Task.sleep(for: .milliseconds(100))
					isFocused = true
				}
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

/// A plain full-width field in place of the canvas and panel.
struct ImageCaptionBar: View {
	let model: ImageComposeModel
	@FocusState private var isFocused: Bool

	var body: some View {
		HStack(spacing: 12) {
			Button("Cancel") { model.cancelCaption() }
				.buttonStyle(.bordered)
				.keyboardShortcut(.cancelAction)
			TextField("Text", text: Binding(get: { model.captionEdit?.style.text ?? "" }, set: { model.typeCaption($0) }), axis: .vertical)
				.textFieldStyle(.roundedBorder)
				.submitLabel(.done)
				.focused($isFocused)
			Button("Done") { model.finishCaption() }
				.buttonStyle(.borderedProminent)
		}
		.padding()
		.task {
			// Inside a cover, focus set as the field appears is dropped.
			try? await Task.sleep(for: .milliseconds(100))
			isFocused = true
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
