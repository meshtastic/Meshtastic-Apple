//
//  AirQualityDefaultSeries.swift
//  Meshtastic
//
//  Default chart configuration for the AirQualityMetricsLog view (issue #2040).
//

import Charts
import Foundation
import SwiftUI

// Builds a line-mark series for a particulate-matter concentration (µg/m³). PM values
// arrive as UInt32, mirroring the soilMoisture series' handling of an unsigned integer.
private func pmSeries(id: String, keyPath: KeyPath<TelemetryEntity, UInt32?>, name: String, abbreviatedName: String, colors: [Color], visible: Bool = true) -> MetricsChartSeries {
	MetricsChartSeries(
		id: id,
		keyPath: keyPath,
		name: name,
		abbreviatedName: abbreviatedName,
		// PM concentrations are reported in micrograms per cubic meter.
		unit: "µg/m³",
		// Zero-based, and apart from CO2, whose hundreds of ppm would flatten these (design#53).
		axis: .zeroBased("pm"),
		visible: visible,
		foregroundStyle: { _ in
			.linearGradient(colors: colors, startPoint: .bottom, endPoint: .top)
		},
		chartBody: { series, _, time, value in
			if let value {
				LineMark(
					x: .value("Time", time),
					y: .value(series.abbreviatedName, value)
				)
				// Linear (not Catmull-Rom): raw PM samples are sparse, and spline smoothing can
				// overshoot between points and imply concentrations that were never measured.
				.interpolationMethod(.linear)
				.foregroundStyle(by: .value("Series", series.abbreviatedName))
				.lineStyle(series.strokeStyle)
				.alignsMarkStylesWithPlotArea()
			}
		})
}

// This is the default configuration used by the AirQualityMetricsLog view for the chart
extension MetricsSeriesList {
	static var airQualityDefaultChartSeries: MetricsSeriesList {
		airQualityDefaultChartSeries(aqi: AirQualityAQIValues())
	}

	/// `aqi` holds the NowCast AQI for each reading; the log shares it with the table columns.
	static func airQualityDefaultChartSeries(aqi: AirQualityAQIValues) -> MetricsSeriesList {
		MetricsSeriesList(persistenceKey: "airQuality", series: [
			MetricsChartSeries(
				id: "aqi",
				value: { aqi.value(for: $0) },
				name: "AQI (NowCast)",
				abbreviatedName: "AQI",
				// Its own chart: the index runs to 500 and isn't a concentration.
				axis: .zeroBased("aqi"),
				foregroundStyle: { _ in Color.gray },
				chartBody: { series, _, time, value in
					if let value {
						LineMark(
							x: .value("Time", time),
							y: .value(series.abbreviatedName, value)
						)
						.interpolationMethod(.linear)
						.foregroundStyle(by: .value("Series", series.abbreviatedName))
						.lineStyle(series.strokeStyle)
						.alignsMarkStylesWithPlotArea()
						// Each reading is colored by its AQI category.
						PointMark(
							x: .value("Time", time),
							y: .value(series.abbreviatedName, value)
						)
						.symbol(Circle())
						.foregroundStyle(Aqi.getAqi(for: value).color)
					}
				}),
			MetricsChartSeries(
				id: "vocIndex",
				keyPath: \.vocIndex,
				name: "VOC Index",
				abbreviatedName: "VOC",
				axis: .zeroBased("gasIndex"),
				foregroundStyle: { _ in Color.teal },
				chartBody: { series, _, time, voc in
					if let voc {
						LineMark(
							x: .value("Time", time),
							y: .value(series.abbreviatedName, voc)
						)
						.interpolationMethod(.linear)
						.foregroundStyle(by: .value("Series", series.abbreviatedName))
						.lineStyle(series.strokeStyle)
						.alignsMarkStylesWithPlotArea()
						PointMark(
							x: .value("Time", time),
							y: .value(series.abbreviatedName, voc)
						)
						.symbol(Circle())
						.foregroundStyle(VocLevel.level(for: voc).color)
					}
				}),
			MetricsChartSeries(
				id: "noxIndex",
				keyPath: \.noxIndex,
				name: "NOx Index",
				abbreviatedName: "NOx",
				axis: .zeroBased("gasIndex"),
				foregroundStyle: { _ in Color.brown },
				chartBody: { series, _, time, nox in
					if let nox {
						LineMark(
							x: .value("Time", time),
							y: .value(series.abbreviatedName, nox)
						)
						.interpolationMethod(.linear)
						.foregroundStyle(by: .value("Series", series.abbreviatedName))
						.lineStyle(series.strokeStyle)
						.alignsMarkStylesWithPlotArea()
						// A point for each reading, so a single reading still shows. NOx has no bands
						// to color it by, so it takes the series color.
						PointMark(
							x: .value("Time", time),
							y: .value(series.abbreviatedName, nox)
						)
						.symbol(Circle())
						.foregroundStyle(by: .value("Series", series.abbreviatedName))
					}
				}),
			MetricsChartSeries(
				id: "co2",
				keyPath: \.co2,
				name: "CO2",
				abbreviatedName: "CO2",
				unit: "ppm",
				axis: .zeroBased("co2"),
				foregroundStyle: { _ in Color.gray },
				chartBody: { series, _, time, co2 in
					if let co2 {
						LineMark(
							x: .value("Time", time),
							y: .value(series.abbreviatedName, co2)
						)
						.interpolationMethod(.linear)
						.foregroundStyle(by: .value("Series", series.abbreviatedName))
						.lineStyle(series.strokeStyle)
						.alignsMarkStylesWithPlotArea()
						// Each reading is colored by its CO2 band, as IAQ is.
						PointMark(
							x: .value("Time", time),
							y: .value(series.abbreviatedName, co2)
						)
						.symbol(Circle())
						.foregroundStyle(Co2Level.level(for: co2).color)
					}
				}),
			pmSeries(id: "pm25Standard", keyPath: \.pm25Standard, name: "PM2.5 (Standard)", abbreviatedName: "PM2.5",
					 colors: [Color(UIColor.systemRed.darker(componentDelta: 0.4)), .red]),
			pmSeries(id: "pm10Standard", keyPath: \.pm10Standard, name: "PM1.0 (Standard)", abbreviatedName: "PM1.0",
					 colors: [Color(UIColor.systemOrange.darker(componentDelta: 0.4)), .orange]),
			pmSeries(id: "pm100Standard", keyPath: \.pm100Standard, name: "PM10 (Standard)", abbreviatedName: "PM10",
					 colors: [Color(UIColor.systemPurple.darker(componentDelta: 0.4)), .purple]),
			pmSeries(id: "pm25Environmental", keyPath: \.pm25Environmental, name: "PM2.5 (Environmental)", abbreviatedName: "PM2.5 Env",
					 colors: [Color(UIColor.systemPink.darker(componentDelta: 0.4)), .pink], visible: false),
			pmSeries(id: "pm10Environmental", keyPath: \.pm10Environmental, name: "PM1.0 (Environmental)", abbreviatedName: "PM1.0 Env",
					 colors: [Color(UIColor.systemYellow.darker(componentDelta: 0.4)), .yellow], visible: false),
			pmSeries(id: "pm100Environmental", keyPath: \.pm100Environmental, name: "PM10 (Environmental)", abbreviatedName: "PM10 Env",
					 colors: [Color(UIColor.systemIndigo.darker(componentDelta: 0.4)), .indigo], visible: false)
		])
	}
}
