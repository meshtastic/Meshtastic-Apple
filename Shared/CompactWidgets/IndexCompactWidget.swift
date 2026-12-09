//
//  IndexCompactWidget.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/9/26.
//

import SwiftUI

/// The square tile for an index with categories: AQI, IAQ or VOC. The value, the gradient bar
/// with a dot at the value that node details' gauges use, and the category. Node details and
/// the Telemetry widget show the same tile.
struct IndexCompactWidget: View {
	let systemImage: String
	/// An abbreviation shown as is, such as AQI.
	let title: String
	let value: Int
	var range: ClosedRange<Double> = 0...500
	let gradient: Gradient
	/// Already localized.
	let category: String

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack(alignment: .firstTextBaseline) {
				Image(systemName: systemImage)
					.imageScale(.small)
					.foregroundColor(.accentColor)
				Text(verbatim: title)
					.font(.callout)
			}
			Text(value.formatted(.number.grouping(.never)))
				.font(.system(size: 44))
			// The value is clamped to the bar, so an out-of-range reading pins the dot to an end.
			Gauge(value: min(max(Double(value), range.lowerBound), range.upperBound), in: range) {
				EmptyView()
			}
			.gaugeStyle(.accessoryLinear)
			.tint(gradient)
			.accessibilityHidden(true)
			Text(category)
				.font(.caption)
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text(verbatim: "\(title) \(value), \(category)"))
		.compactWidgetTile()
	}
}

#Preview {
	let gridItemLayout = Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)
	LazyVGrid(columns: gridItemLayout) {
		IndexCompactWidget(systemImage: "aqi.medium", title: "AQI", value: 57, gradient: Aqi.gradient, category: Aqi.getAqi(for: 57).description)
		IndexCompactWidget(systemImage: "aqi.medium", title: "AQI", value: 135, gradient: Aqi.gradient, category: Aqi.getAqi(for: 135).description)
		IndexCompactWidget(systemImage: "aqi.low", title: "IAQ", value: 42, gradient: Iaq.gradient, category: Iaq.getIaq(for: 42).description)
		IndexCompactWidget(systemImage: "aqi.medium", title: "VOC", value: 112, gradient: VocLevel.gradient, category: VocLevel.level(for: 112).description)
	}
	.padding()
}
