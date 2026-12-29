//
//  ImageComposeView.swift
//  Meshtastic
//

import PhotosUI
import SwiftUI

/// Makes an image small enough for one packet, showing what the receiver will get.
struct ImageComposeView: View {
	@State private var model: ImageComposeModel
	@State private var isConfirmingClose = false
	@State private var hasSaveFailed = false
	@State private var hasOpenedDraft = false
	@Environment(\.dismiss) private var dismiss
	@Environment(\.scenePhase) private var scenePhase
	private let draftKey: String
	private let drafts: ImageDraftStore
	private let onSend: @MainActor (Data) async throws -> Void

	/// The editor closes when `onSend` returns, and stays open with the image when it throws. It opens with
	/// the draft kept under `draftKey`, if there is one.
	init(maxBytes: Int, draftKey: String, drafts: ImageDraftStore = .shared, onSend: @escaping @MainActor (Data) async throws -> Void) {
		_model = State(initialValue: ImageComposeModel(maxBytes: maxBytes))
		self.draftKey = draftKey
		self.drafts = drafts
		self.onSend = onSend
	}

	var body: some View {
		@Bindable var model = model
		return NavigationStack {
			ImageComposeContent(model: model)
				.disabled(model.isSending)
				.navigationTitle("Image")
				#if !os(macOS)
				.navigationBarTitleDisplayMode(.inline)
				#endif
				.toolbar { toolbar }
		}
		.background {
			// On a view of its own, so that it does not displace the other alerts.
			Color.clear
				.alert("The image was not sent. Try again.", isPresented: $model.hasSendFailed) {
					Button("OK", role: .cancel) {}
				}
		}
		.background {
			Color.clear
				.alert("The draft was not saved.", isPresented: $hasSaveFailed) {
					Button("OK", role: .cancel) {}
				}
		}
		.task { openDraft() }
		.onChange(of: scenePhase) { _, phase in
			// Before the draft is open, an empty editor would delete it.
			if phase == .background && hasOpenedDraft {
				try? saveDraft()
			}
		}
		.onDisappear { model.stopEncoding() }
	}

	private func openDraft() {
		guard !hasOpenedDraft else { return }
		if let saved = drafts.load(draftKey) {
			model.open(saved.draft, photo: saved.photo)
		}
		hasOpenedDraft = true
	}

	/// An image with nothing in it keeps no draft.
	private func saveDraft() throws {
		let draft = model.imageDraft
		if draft.items.isEmpty && draft.photo == nil {
			drafts.delete(draftKey)
		} else {
			try drafts.save(draft, for: draftKey)
		}
	}

	private func close(deletingDraft: Bool) {
		if deletingDraft { drafts.delete(draftKey) }
		dismiss()
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItem(placement: .cancellationAction) {
			icon("Close", symbol: "xmark") {
				model.finishCaption()
				if model.state.isEmpty {
					close(deletingDraft: true)
				} else {
					isConfirmingClose = true
				}
			}
			.disabled(model.isSending)
			.confirmationDialog("Save this image as a draft?", isPresented: $isConfirmingClose, titleVisibility: .visible) {
				Button("Save draft") {
					do {
						try saveDraft()
						close(deletingDraft: false)
					} catch {
						hasSaveFailed = true
					}
				}
				Button("Discard", role: .destructive) { close(deletingDraft: true) }
				Button("Keep editing", role: .cancel) {}
			}
		}
		ToolbarItemGroup(placement: .primaryAction) {
			icon("Undo", symbol: "arrow.uturn.backward") { model.undo() }
				// While typing, the shortcuts are the text field's.
				.keyboardShortcut(model.captionEdit == nil ? KeyboardShortcut("z") : nil)
				.disabled(!model.canUndo && model.captionEdit == nil)
			icon("Redo", symbol: "arrow.uturn.forward") { model.redo() }
				.keyboardShortcut(model.captionEdit == nil ? KeyboardShortcut("z", modifiers: [.command, .shift]) : nil)
				.disabled(!model.canRedo || model.captionEdit != nil)
			icon("Clear", symbol: "trash") { model.clear() }
				.disabled(model.state.isEmpty || model.captionEdit != nil)
		}
		ToolbarItem(placement: .confirmationAction) {
			if model.isSending {
				ProgressView()
			} else {
				Button("Send") {
					Task {
						if await model.send(using: onSend) { close(deletingDraft: true) }
					}
				}
				.buttonStyle(.borderedProminent)
				.disabled(!model.canSend)
			}
		}
	}

	private func icon(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Label(title, systemImage: symbol)
				.labelStyle(.iconOnly)
		}
		.accessibilityLabel(Text(title))
		.help(Text(title))
	}
}

/// The canvas and meter, which stay put, and the panel under or beside them, which scrolls.
struct ImageComposeContent: View {
	enum Tab {
		case draw, photo
	}

	let model: ImageComposeModel
	@State private var tab: Tab
	@Environment(\.undoManager) private var undoManager
	@State private var pickerItem: PhotosPickerItem?
	@State private var isPhotoUnreadable = false
	/// Compact on a phone on its side, where the keyboard leaves no room for a canvas worth reading.
	@Environment(\.verticalSizeClass) private var verticalSizeClass

	init(model: ImageComposeModel, tab: Tab = .draw) {
		self.model = model
		_tab = State(initialValue: tab)
	}

	var body: some View {
		Group {
			if model.captionEdit != nil && verticalSizeClass == .compact {
				ImageCaptionBar(model: model)
					.frame(maxHeight: .infinity, alignment: .top)
			} else {
				editor
			}
		}
		.onChange(of: pickerItem) { _, item in
			guard let item else { return }
			pickerItem = nil
			load(item)
		}
		.onChange(of: undoManager, initial: true) { _, manager in
			model.undoManager = manager
		}
		.onDisappear { model.undoManager = nil }
		.sensoryFeedback(.selection, trigger: model.tool)
		.sensoryFeedback(.selection, trigger: model.argb)
		.sensoryFeedback(trigger: model.selected) { _, selected in
			selected == nil ? nil : .selection
		}
	}

	private var editor: some View {
		GeometryReader { geometry in
			let size = geometry.size
			// A phone held upright stays that way when the keyboard leaves less height than width.
			let isWide = size.width >= 700 || (size.width > size.height && size.width > 500)
			let isTyping = model.captionEdit != nil
			let panelWidth = min(360, size.width * 0.5)
			// One layout for both, so that turning the device keeps the text field and its keyboard.
			let layout = isWide
				? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
				: AnyLayout(VStackLayout(spacing: 8))
			layout {
				VStack(spacing: 8) {
					// The height left over once the meter, or the caption's controls, have their place.
					canvas(within: isWide
						? CGSize(width: size.width - panelWidth - 48, height: size.height - (isTyping ? 32 : 92))
						: CGSize(width: size.width - 32, height: isTyping ? size.height - 140 : size.height * 0.45))
					if !isTyping {
						ImageByteMeter(model: model)
							.frame(maxWidth: 480)
					}
				}
				.frame(maxWidth: isWide ? .infinity : nil)
				panel
					.frame(width: isWide ? panelWidth : nil)
			}
			.padding(isWide ? .all : [.horizontal, .top])
			.frame(width: size.width, height: size.height, alignment: .top)
			.background {
				if isTyping {
					// A tap beside the canvas is a tap outside the field.
					Color.clear
						.contentShape(Rectangle())
						.onTapGesture { model.finishCaption() }
				}
			}
		}
	}

	/// The canvas at the largest size of its shape that fits, up to 480.
	private func canvas(within space: CGSize) -> some View {
		let aspect = model.canvasSize.width / model.canvasSize.height
		let width = max(0, min(space.width, 480, min(space.height, 480) * aspect))
		return ImageCanvasView(model: model, movesPhoto: tab == .photo, pickerItem: $pickerItem)
		.frame(width: width, height: width / aspect)
		.overlay(alignment: .bottom) {
			if isPhotoUnreadable {
				Label("That image can't be opened. Try another.", systemImage: "exclamationmark.triangle.fill")
					.font(.footnote)
					.padding(8)
					.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
					.padding(8)
					.task {
						try? await Task.sleep(for: .seconds(5))
						isPhotoUnreadable = false
					}
			}
		}
	}

	private var panel: some View {
		VStack(spacing: 12) {
			if model.captionEdit == nil {
				Picker("Editing", selection: $tab) {
					Text("Draw").tag(Tab.draw)
					Text("Photo").tag(Tab.photo)
				}
				.pickerStyle(.segmented)
				.labelsHidden()
			}
			ScrollView {
				Group {
					switch tab {
					case .draw:
						ImageDrawControls(model: model)
					case .photo:
						ImagePhotoControls(model: model, pickerItem: $pickerItem)
					}
				}
				.padding(.bottom)
			}
		}
		.onChange(of: tab) { _, _ in
			model.finishCaption()
			model.isPickingColor = false
			model.selected = nil
		}
	}

	private func load(_ item: PhotosPickerItem) {
		Task {
			let data = try? await item.loadTransferable(type: Data.self)
			let photo = await Task.detached { data.flatMap { PhotoPixels.decode($0) } }.value
			guard let photo else {
				isPhotoUnreadable = true
				return
			}
			isPhotoUnreadable = false
			model.setPhoto(photo)
			tab = .photo
		}
	}
}

#Preview("Empty") {
	ImageComposeView(maxBytes: 163, draftKey: "preview") { _ in }
}

private struct ImageComposePreview: View {
	@State private var model = ImageComposeModel(maxBytes: 163)
	let setUp: (ImageComposeModel) -> Void

	var body: some View {
		ImageComposeContent(model: model)
			.onAppear { setUp(model) }
	}
}

#Preview("Drawing") {
	ImageComposePreview { model in
		model.argb = 0xFFDD2222
		model.add(.line(from: CGPoint(x: 40, y: 240), to: CGPoint(x: 200, y: 100), width: 10, arrow: true))
		model.add(.box(CGRect(x: 170, y: 40, width: 120, height: 90), width: 10, filled: false, ellipse: true))
		model.addText("On my way", at: CGPoint(x: 16, y: 260), size: .medium, background: false, alignment: .left)
		model.selected = nil
	}
}
