//
//  VOCScale.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/6/26.
//

import SwiftUI

/// The VOC Index bands, shown when a VOC reading is tapped, as the IAQ and AQI legends are.
struct VOCScale: View {

	var body: some View {
		VStack(alignment: .leading) {
			Text("VOC Index")
				.font(.title3)
			ForEach(VocLevel.allCases) { level in
				HStack {
					RoundedRectangle(cornerRadius: 5)
						.fill(level.color)
						.frame(width: 30, height: 20)
					Text(level.description)
						.font(.callout)
					Text(verbatim: level.range)
						.font(.callout)
						.foregroundStyle(.secondary)
				}
			}
			Text("100 is the average the sensor has learned for its surroundings; higher means more VOCs than usual.",
				 comment: "Footnote under the VOC Index legend")
				.font(.caption)
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)
		}
		// A set width lets the popover measure the wrapped footnote's height instead of clipping it.
		.frame(width: 280, alignment: .leading)
		.padding()
	}
}

/// A VOC reading that opens the band legend when tapped: a tile for node detail, or a dot and
/// number for the log's table.
struct VocIndexReading: View {
	enum Style { case tile, dot }

	let index: Float
	var style: Style = .tile
	@State private var isLegendOpen = false

	private var level: VocLevel { VocLevel.level(for: index) }
	private var value: String { VocLevel.roundedIndex(index).formatted(.number.precision(.fractionLength(0))) }
	/// The index as a whole number for the tile, held to a range a reading can't overflow.
	private var wholeIndex: Int { Int(min(max(VocLevel.roundedIndex(index), 0), 65535)) }

	var body: some View {
		Group {
			switch style {
			case .tile:
				IndexCompactWidget(systemImage: "aqi.medium", title: "VOC", value: wholeIndex,
								   gradient: VocLevel.gradient, category: level.description, color: level.color)
			case .dot:
				HStack {
					Text(value)
					Circle()
						.fill(level.color)
						.frame(width: 10, height: 10)
						.accessibilityHidden(true)
				}
			}
		}
		.contentShape(Rectangle())
		.onTapGesture {
			isLegendOpen.toggle()
		}
		.accessibilityElement(children: .combine)
		.accessibilityLabel(String(localized: "VOC index", comment: "VoiceOver: label for a VOC index reading"))
		.accessibilityValue(Text(verbatim: "\(value), \(level.description)"))
		.accessibilityAddTraits(.isButton)
		.accessibilityAction {
			isLegendOpen.toggle()
		}
		.hostedPopover(isPresented: $isLegendOpen, arrowEdge: .bottom, content: {
			VOCScale()
				.presentationCompactAdaptation(.popover)
		})
	}
}

#Preview {
	VStack {
		VocIndexReading(index: 230)
		VocIndexReading(index: 95, style: .dot)
		VOCScale()
	}
}
