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
				looks
				shape
				zoom
				adjust
				PhotosPicker(selection: $pickerItem, matching: .images) {
					Label("Add photo", systemImage: "photo.badge.plus")
						.frame(minHeight: 32)
				}
				.buttonStyle(.bordered)
				Button(role: .destructive) {
					model.removePhoto()
				} label: {
					Label("Remove photo", systemImage: "trash")
						.frame(minHeight: 32)
				}
				.buttonStyle(.bordered)
			}
		}
	}

	/// Four columns, one for each color band, so that the marked one is always on screen.
	private var alternatives: some View {
		HStack(alignment: .top, spacing: 8) {
			ForEach(Array(model.alternatives.enumerated()), id: \.offset) { _, image in
				let isSelected = image == model.marked
				Button {
					model.choose(image)
				} label: {
					VStack(spacing: 4) {
						Im4Preview(data: image.data)
							.equatable()
							.frame(maxWidth: 64)
							.frame(height: 64)
							.padding(3)
							.overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isSelected ? Color.primary : .clear, lineWidth: 2))
						HStack(alignment: .firstTextBaseline, spacing: 2) {
							if isSelected {
								Image(systemName: "checkmark")
							}
							Text("\(image.width) x \(image.height), \(image.colors) colors")
								.multilineTextAlignment(.center)
								.fixedSize(horizontal: false, vertical: true)
						}
						.font(.caption2)
					}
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
		}
	}

	private var looks: some View {
		VStack(alignment: .leading, spacing: 4) {
			Text("Look")
				.font(.subheadline)
			ScrollView(.horizontal, showsIndicators: false) {
				HStack(spacing: 8) {
					ForEach(ComposeLook.allCases, id: \.self) { look in
						let isSelected = model.state.look == look
						Button {
							model.setLook(look)
						} label: {
							HStack(spacing: 4) {
								if isSelected {
									Image(systemName: "checkmark")
								}
								Text(look.title)
							}
							.padding(.horizontal, 12)
							.frame(minHeight: 44)
							.background(Capsule().fill(isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12)))
							.contentShape(Capsule())
						}
						.buttonStyle(.plain)
						.accessibilityAddTraits(isSelected ? .isSelected : [])
					}
				}
			}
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
