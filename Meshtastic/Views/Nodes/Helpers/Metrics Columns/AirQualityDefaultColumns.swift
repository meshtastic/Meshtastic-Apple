//
//  AirQualityDefaultColumns.swift
//  Meshtastic
//
//  Default table configuration for the AirQualityMetricsLog view (issue #2040).
//

import Charts
import Foundation
import SwiftUI

// Renders a particulate-matter concentration (µg/m³). PM values arrive as UInt32,
// mirroring the soilMoisture column's handling of an optional unsigned integer.
private func pmColumn(id: String, keyPath: KeyPath<TelemetryEntity, UInt32?>, name: String, abbreviatedName: String, visible: Bool = true) -> MetricsTableColumn {
	MetricsTableColumn(
		id: id,
		keyPath: keyPath,
		name: name,
		abbreviatedName: abbreviatedName,
		minWidth: 30, maxWidth: 60,
		visible: visible,
		tableBody: { _, value in
			if let value {
				MetricsColumnWidth {
					Text(verbatim: "\(value.formatted(.number.grouping(.never))) µg/m³")
				} compact: {
					Text(value.formatted(.number.grouping(.never)))
				}
			} else {
				Text(verbatim: Constants.nilValueIndicator)
			}
		})
}

// This is the default configuration used by the AirQualityMetricsLog view for the table
extension MetricsColumnList {
	static var airQualityDefaultColumns: MetricsColumnList {
		airQualityDefaultColumns(aqi: AirQualityAQIValues())
	}

	/// `aqi` holds the NowCast AQI for each reading; the log shares it with the chart series.
	static func airQualityDefaultColumns(aqi: AirQualityAQIValues) -> MetricsColumnList {
		MetricsColumnList(persistenceKey: "airQuality", columns: [
			pmColumn(id: "pm25Standard", keyPath: \.pm25Standard, name: "PM2.5 (Standard)", abbreviatedName: "PM2.5"),
			pmColumn(id: "pm10Standard", keyPath: \.pm10Standard, name: "PM1.0 (Standard)", abbreviatedName: "PM1.0"),
			pmColumn(id: "pm100Standard", keyPath: \.pm100Standard, name: "PM10 (Standard)", abbreviatedName: "PM10"),
			pmColumn(id: "pm25Environmental", keyPath: \.pm25Environmental, name: "PM2.5 (Environmental)", abbreviatedName: "PM2.5 Env", visible: false),
			pmColumn(id: "pm10Environmental", keyPath: \.pm10Environmental, name: "PM1.0 (Environmental)", abbreviatedName: "PM1.0 Env", visible: false),
			pmColumn(id: "pm100Environmental", keyPath: \.pm100Environmental, name: "PM10 (Environmental)", abbreviatedName: "PM10 Env", visible: false),
			MetricsTableColumn(
				id: "aqi",
				value: { aqi.value(for: $0) },
				name: "AQI (NowCast)",
				abbreviatedName: "AQI",
				minWidth: 30, maxWidth: 60,
				tableBody: { _, value in
					if let value {
						// Tapping it shows the AQI legend, as the IAQ column does.
						AirQualityIndex(aqi: value, displayMode: .dot)
					} else {
						Text(verbatim: Constants.nilValueIndicator)
					}
				}),
			MetricsTableColumn(
				id: "co2",
				keyPath: \.co2,
				name: "CO2",
				abbreviatedName: "CO2",
				minWidth: 30, maxWidth: 70,
				tableBody: { _, co2 in
					if let co2 {
						// A dot in the band's color, as the IAQ column does; colored text would be hard to read.
						HStack(spacing: 4) {
							Circle()
								.fill(Co2Level.level(for: co2).color)
								.frame(width: 8, height: 8)
								.accessibilityHidden(true)
							MetricsColumnWidth {
								Text(verbatim: "\(co2.formatted(.number.grouping(.never))) ppm")
							} compact: {
								Text(co2.formatted(.number.grouping(.never)))
							}
						}
					} else {
						Text(verbatim: Constants.nilValueIndicator)
					}
				}),

			MetricsTableColumn(
				id: "vocIndex",
				keyPath: \.vocIndex,
				name: "VOC Index",
				abbreviatedName: "VOC",
				minWidth: 30, maxWidth: 60,
				tableBody: { _, voc in
					if let voc {
						HStack(spacing: 4) {
							Circle()
								.fill(VocLevel.level(for: voc).color)
								.frame(width: 8, height: 8)
								.accessibilityHidden(true)
							Text(voc.formatted(.number.precision(.fractionLength(0))))
						}
					} else {
						Text(verbatim: Constants.nilValueIndicator)
					}
				}),
			MetricsTableColumn(
				id: "noxIndex",
				keyPath: \.noxIndex,
				name: "NOx Index",
				abbreviatedName: "NOx",
				minWidth: 30, maxWidth: 60,
				tableBody: { _, nox in
					Text(nox.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? Constants.nilValueIndicator)
				}),

			// Timestamp Series Configuration -- for use in table only
			MetricsTableColumn(
				id: "time",
				keyPath: \.time,
				name: "Timestamp",
				abbreviatedName: "Time",
				minWidth: 140.0, maxWidth: 2000.0,
				tableBody: { _, time in
					Text(
						time?.formatted(date: .numeric, time: .shortened)
						?? "Unknown Age".localized
					)
				})
		])
	}
}
