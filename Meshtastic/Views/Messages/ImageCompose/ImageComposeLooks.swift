//
//  ImageComposeLooks.swift
//  Meshtastic
//
//  The Photo tab.
//

import PhotosUI
import SwiftUI

/// The sliders' values. Each movement joins the edit the slider began.
private extension ImageComposeModel {
	var brightness: Double {
		get { Double(state.adjust.brightness) }
		set { continuousEdit { $0.adjust.brightness = Float(newValue) } }
	}

	var contrast: Double {
		get { Double(state.adjust.contrast) }
		set { continuousEdit { $0.adjust.contrast = Float(newValue) } }
	}

	var saturation: Double {
		get { Double(state.adjust.saturation) }
		set { continuousEdit { $0.adjust.saturation = Float(newValue) } }
	}
}

struct ImagePhotoControls: View {
	let model: ImageComposeModel
	@Binding var pickerItem: PhotosPickerItem?
	@State private var isReplacing = false

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			if model.state.photo == nil {
				PhotosPicker(selection: $pickerItem, matching: .images) {
					Label("Add photo", systemImage: "photo.badge.plus")
						.frame(maxWidth: .infinity, minHeight: 32)
				}
				.buttonStyle(.borderedProminent)
				shape
			} else {
				if !model.alternatives.isEmpty {
					alternatives
				}
				HStack(spacing: 12) {
					Picker("Photo controls", selection: Binding(get: { model.photoGroup }, set: { model.photoGroup = $0 })) {
						ForEach(ComposePhotoGroup.allCases, id: \.self) { group in
							Text(group.title).tag(group)
						}
					}
					.pickerStyle(.segmented)
					.labelsHidden()
					overflow
				}
				switch model.photoGroup {
				case .look:
					looks
				case .crop:
					shape
					zoom
					reset(isDisabled: model.state.transform == PhotoTransform() && model.state.quarterTurns == 0) { model.resetCrop() }
				case .adjust:
					adjust
					reset(isDisabled: model.state.adjust == PhotoAdjust()) { model.resetAdjust() }
				}
			}
		}
		.photosPicker(isPresented: $isReplacing, selection: $pickerItem, matching: .images)
	}

	private var overflow: some View {
		Menu {
			Button {
				isReplacing = true
			} label: {
				Label("Replace photo", systemImage: "photo")
			}
			Button(role: .destructive) {
				model.removePhoto()
			} label: {
				Label("Remove photo", systemImage: "trash")
			}
		} label: {
			Image(systemName: "ellipsis.circle")
				.font(.title3)
				.frame(minWidth: 44, minHeight: 44)
		}
		// Elsewhere than a phone, a menu is otherwise a wide pop-up button.
		.menuIndicator(.hidden)
		.fixedSize()
		.accessibilityLabel(Text("Photo options"))
	}

	private func reset(isDisabled: Bool, action: @escaping () -> Void) -> some View {
		Button("Reset", action: action)
			.buttonStyle(.bordered)
			.disabled(isDisabled)
	}

	/// Four columns, one for each color band, so that the marked one is always on screen. They run from the
	/// fewest colors, which has the finest grid, to the most.
	private var alternatives: some View {
		HStack(spacing: 6) {
			end("More detail")
			ForEach(Array(model.alternatives.enumerated()), id: \.offset) { _, image in
				let isSelected = image == model.marked
				Button {
					model.choose(image)
				} label: {
					thumbnail(image, isSelected: isSelected)
						.frame(maxWidth: .infinity)
						.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.accessibilityElement(children: .ignore)
				.accessibilityLabel(Text("\(image.width) x \(image.height), \(image.colors) colors"))
				.accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
			}
			ForEach(model.alternatives.count..<max(model.alternatives.count, ComposeColorBand.allCases.count), id: \.self) { _ in
				Color.clear
					.frame(maxWidth: .infinity, maxHeight: 0)
			}
			end("More color")
		}
	}

	private func end(_ title: LocalizedStringKey) -> some View {
		Text(title)
			.font(.caption2)
			.foregroundStyle(.secondary)
			.multilineTextAlignment(.center)
			.frame(maxWidth: 48)
			.fixedSize(horizontal: false, vertical: true)
	}

	private func thumbnail(_ image: EncodedImage, isSelected: Bool) -> some View {
		Im4Preview(data: image.data)
			.equatable()
			.frame(maxWidth: 64)
			.frame(height: 64)
			.padding(3)
			.overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isSelected ? Color.primary : .clear, lineWidth: 2))
			.overlay(alignment: .bottomTrailing) {
				if isSelected {
					Image(systemName: "checkmark.circle.fill")
						.foregroundStyle(.white, .black)
				}
			}
	}

	/// Each look by name, with the photo in it once that is made.
	private var looks: some View {
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(alignment: .top, spacing: 8) {
				ForEach(ComposeLook.allCases, id: \.self) { look in
					let isSelected = model.state.look == look
					Button {
						model.setLook(look)
					} label: {
						VStack(spacing: 4) {
							if let image = model.lookPreviews[look] {
								thumbnail(image, isSelected: false)
									.frame(width: 70)
									.accessibilityHidden(true)
							}
							HStack(spacing: 4) {
								if isSelected {
									Image(systemName: "checkmark")
								}
								Text(look.title)
							}
							.font(.footnote)
						}
						.padding(.horizontal, 10)
						.padding(.vertical, 6)
						.frame(minWidth: 44, minHeight: 44)
						.background(RoundedRectangle(cornerRadius: 10).fill(isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12)))
						.contentShape(Rectangle())
					}
					.buttonStyle(.plain)
					.accessibilityAddTraits(isSelected ? .isSelected : [])
				}
			}
		}
		.task(id: "\(model.generation) \(model.isRefined)") {
			await model.makeLookPreviews()
		}
	}

	private var shape: some View {
		Picker("Shape", selection: Binding(get: { model.state.shape }, set: { model.setShape($0) })) {
			ForEach(ComposeShape.allCases, id: \.self) { shape in
				Text(shape.title).tag(shape)
			}
		}
		.pickerStyle(.segmented)
		.labelsHidden()
	}

	private var zoom: some View {
		HStack(spacing: 12) {
			slider(
				"Zoom",
				value: Binding(
					get: { Double(model.state.transform.zoom) },
					set: { zoom in model.continuousEdit { $0.transform.zoom = CGFloat(zoom) } }
				),
				range: Double(PhotoTransform.zoomRange.lowerBound)...Double(PhotoTransform.zoomRange.upperBound)
			)
			Button {
				model.rotatePhoto()
			} label: {
				Image(systemName: "rotate.right")
					.frame(minWidth: 32, minHeight: 32)
			}
			.buttonStyle(.bordered)
			.accessibilityLabel(Text("Rotate"))
			.help(Text("Rotate"))
		}
	}

	private var adjust: some View {
		@Bindable var model = model
		return VStack(alignment: .leading, spacing: 4) {
			slider("Brightness", value: $model.brightness, range: -1...1)
			slider("Contrast", value: $model.contrast, range: -1...1)
			slider("Saturation", value: $model.saturation, range: -1...1)
		}
	}

	private func slider(_ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
		VStack(alignment: .leading, spacing: 0) {
			Text(title)
				.font(.subheadline)
				.accessibilityHidden(true)
			Slider(value: value, in: range) {
				Text(title)
			} onEditingChanged: { editing in
				if editing {
					model.beginContinuousEdit()
				} else {
					model.endContinuousEdit()
				}
			}
			.labelsHidden()
			.frame(minHeight: 44)
			// Keeps a thumb at the end of its track away from the screen's edge.
			.padding(.horizontal, 16)
			.accessibilityLabel(Text(title))
		}
	}
}
