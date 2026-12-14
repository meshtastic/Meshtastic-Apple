//
//  PowerMetrics.swift
//  Meshtastic
//
//  Created by Matthew Davies on 1/24/25.
//

import Foundation
import SwiftUI

struct PowerMetrics: View {
	private let gridItemLayout = Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)

	let metric: TelemetryEntity
	/// The node's power channel labels, so the tiles name channels as the log does.
	var labels: [String] = []

	var body: some View {
		LazyVGrid(columns: gridItemLayout) {
			ForEach(0..<TelemetryEntity.powerChannelCount, id: \.self) { index in
				PowerChannelCompactWidget(
					name: PowerChannelLabel.name(index, in: labels),
					voltage: metric.powerVoltage(channel: index),
					current: metric.powerCurrent(channel: index)
				)
			}
		}
		.padding(.vertical)
	}
}

/// One tile per power channel, showing its voltage and current together.
/// Draws nothing when the channel has neither reading.
struct PowerChannelCompactWidget: View {
	let name: String
	let voltage: Float?
	let current: Float?

	var body: some View {
		if voltage != nil || current != nil {
			VStack(alignment: .leading, spacing: 2) {
				Text(name).textCase(.uppercase)
				if let voltage {
					reading(
						title: "Voltage",
						systemImage: "powerplug.fill",
						value: Text("\(voltage, specifier: "%.2f") V")
					)
				}
				if let current {
					reading(
						title: "Current",
						systemImage: "bolt.fill",
						value: Text("\(current, specifier: "%.1f") mA")
					)
				}
			}
			.compactWidgetTile()
		}
	}

	@ViewBuilder
	private func reading(title: LocalizedStringKey, systemImage: String, value: Text) -> some View {
		HStack(spacing: 4) {
			Image(systemName: systemImage).foregroundColor(.accentColor)
			Text(title)
		}
		.font(.caption)
		.foregroundStyle(.secondary)
		.padding(.top, 6)
		value
			.font(.system(size: 22))
	}
}

#Preview {
	let gridItemLayout = Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)
	Form {
		LazyVGrid(columns: gridItemLayout) {
			PowerChannelCompactWidget(name: "Solar", voltage: 12.48, current: 1250.5)
			PowerChannelCompactWidget(name: "Channel 2", voltage: 5.15, current: 0.8)
			PowerChannelCompactWidget(name: "Channel 3", voltage: nil, current: 42.7)
		}
	}
}
