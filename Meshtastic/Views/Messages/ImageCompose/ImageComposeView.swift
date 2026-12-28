//
//  ImageComposeView.swift
//  Meshtastic
//

import PhotosUI
import SwiftUI

/// Makes an image small enough for one packet, showing what the receiver will get.
struct ImageComposeView: View {
	@State private var model: ImageComposeModel
	@State private var isConfirmingClear = false
	@State private var isConfirmingDiscard = false
	@Environment(\.dismiss) private var dismiss
	private let onSend: @MainActor (Data) async throws -> Void

	/// The editor closes when `onSend` returns, and stays open with the image when it throws.
	init(maxBytes: Int, onSend: @escaping @MainActor (Data) async throws -> Void) {
		_model = State(initialValue: ImageComposeModel(maxBytes: maxBytes))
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
				.alert("Clear the image?", isPresented: $isConfirmingClear) {
					Button("Clear", role: .destructive) { model.clear() }
					Button("Cancel", role: .cancel) {}
				} message: {
					Text("This removes the photo and everything drawn. You can undo it.")
				}
		}
		.alert("Discard the image?", isPresented: $isConfirmingDiscard) {
			Button("Discard", role: .destructive) { dismiss() }
			Button("Cancel", role: .cancel) {}
		} message: {
			Text("This removes the photo and everything drawn.")
		}
		.background {
			// On a view of its own, so that it does not displace the other alerts.
			Color.clear
				.alert("The image was not sent. Try again.", isPresented: $model.hasSendFailed) {
					Button("OK", role: .cancel) {}
				}
		}
		.onDisappear { model.stopEncoding() }
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItem(placement: .cancellationAction) {
			icon("Close", symbol: "xmark") {
				if model.state.isEmpty {
					dismiss()
				} else {
					isConfirmingDiscard = true
				}
			}
			.disabled(model.isSending)
		}
		ToolbarItemGroup(placement: .primaryAction) {
			icon("Undo", symbol: "arrow.uturn.backward") { model.undo() }
				.disabled(!model.canUndo)
			icon("Redo", symbol: "arrow.uturn.forward") { model.redo() }
				.disabled(!model.canRedo)
			icon("Clear", symbol: "trash") { isConfirmingClear = true }
				.disabled(model.state.isEmpty)
		}
		ToolbarItem(placement: .confirmationAction) {
			if model.isSending {
				ProgressView()
			} else {
				Button("Send") {
					Task {
						if await model.send(using: onSend) { dismiss() }
					}
				}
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
	@State private var textRequest: ImageTextRequest?
	@State private var pickerItem: PhotosPickerItem?
	@State private var isPhotoUnreadable = false

	init(model: ImageComposeModel, tab: Tab = .draw) {
		self.model = model
		_tab = State(initialValue: tab)
	}

	var body: some View {
		GeometryReader { geometry in
			let size = geometry.size
			if size.width >= 700 || size.width > size.height {
				let panelWidth = min(360, size.width * 0.5)
				HStack(alignment: .top, spacing: 16) {
					VStack(spacing: 8) {
						// The height left over once the meter has its place.
						canvas(within: CGSize(width: size.width - panelWidth - 48, height: size.height - 92))
						ImageByteMeter(model: model)
							.frame(maxWidth: 480)
					}
					.frame(maxWidth: .infinity)
					panel
						.frame(width: panelWidth)
				}
				.padding()
			} else {
				VStack(spacing: 8) {
					canvas(within: CGSize(width: size.width - 32, height: size.height * 0.45))
					ImageByteMeter(model: model)
					panel
				}
				.padding([.horizontal, .top])
			}
		}
		.sheet(item: $textRequest) { request in
			ImageTextSheet(model: model, request: request)
		}
		.onChange(of: pickerItem) { _, item in
			guard let item else { return }
			pickerItem = nil
			load(item)
		}
	}

	/// The canvas at the largest size of its shape that fits, up to 480.
	private func canvas(within space: CGSize) -> some View {
		let aspect = model.canvasSize.width / model.canvasSize.height
		let width = max(0, min(space.width, 480, min(space.height, 480) * aspect))
		return ImageCanvasView(model: model, movesPhoto: tab == .photo, pickerItem: $pickerItem) { point in
			textRequest = ImageTextRequest(point: point)
		}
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
			ImageSegments(label: "Editing", options: [Tab.draw, Tab.photo], title: { $0 == .draw ? "Draw" : "Photo" }, selection: $tab)
			ScrollView {
				Group {
					switch tab {
					case .draw:
						ImageDrawControls(model: model) { textRequest = ImageTextRequest() }
					case .photo:
						ImagePhotoControls(model: model, pickerItem: $pickerItem)
					}
				}
				.padding(.bottom)
			}
		}
		.onChange(of: tab) { _, _ in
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
	ImageComposeView(maxBytes: 163) { _ in }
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
	}
}
