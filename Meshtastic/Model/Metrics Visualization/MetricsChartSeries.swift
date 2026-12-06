//
//  MetricsChartSeries.swift
//  Meshtastic
//
//  Created by Jake Bordens on 12/11/24.
//

import Charts
import Foundation
import SwiftUI

// MetricsChartSeries stores metadata about an attribute in TelemetryEntity.
// Given a keypath, this class holds information about how to render the attrbute in a
// the chart.  MetricsChartSeries objects are collected in a MetricsSeriesList
class MetricsChartSeries: ObservableObject {

	// Uniquely identify this column for presistance and iteration
	// Recommend using CoreData Attribute Name on TelemetryEntity
	let id: String

	// Heading for areas that have the room
	let name: String

	// Heading for space-constrained areas
	let abbreviatedName: String

	// Optional unit symbol (e.g. "°", "%", "hPa", "µg/m³") appended to VoiceOver values so the
	// spoken reading includes its units. nil for unitless/index series.
	let unit: String?

	// Should this column appear in the chart
	var visible: Bool

	// A closure that will provide the foreground style given the data set and overall chart range
	let foregroundStyle: (ClosedRange<Float>?) -> AnyShapeStyle?

	// For drawing the lines in the chart
	let strokeStyle: StrokeStyle
	
	// A closure that will provide the Chart Content for this series
	let chartBodyClosure:
		(MetricsChartSeries, ClosedRange<Float>?, TelemetryEntity) -> AnyChartContent?  // Closure to render the chart

	// A closure that will privide the value of a TelemetryEntity for this series
	// Possibly converted to the proper units
	let valueClosure: (TelemetryEntity) -> Float?

	// The Y axis this series is drawn against. Series that share an axis share a chart.
	let axis: MetricsAxis
	// Main initializer, for a value read from a TelemetryEntity attribute
	convenience init<Value, ChartBody: ChartContent, ForegroundStyle: ShapeStyle>(
		id: String,
		keyPath: KeyPath<TelemetryEntity, Value>,
		name: String,
		abbreviatedName: String,
		unit: String? = nil,
		axis: MetricsAxis? = nil,
		conversion: ((Value) -> Value)? = nil,
		visible: Bool = true,
		strokeStyle: StrokeStyle = StrokeStyle(lineWidth: 4),
		foregroundStyle: @escaping ((ClosedRange<Float>?) -> ForegroundStyle?) = { _ in nil },
		@ChartContentBuilder chartBody: @escaping (MetricsChartSeries, ClosedRange<Float>?, Date, Value) -> ChartBody?
	) {
		self.init(
			id: id,
			value: { $0[keyPath: keyPath] },
			name: name,
			abbreviatedName: abbreviatedName,
			unit: unit,
			axis: axis,
			conversion: conversion,
			visible: visible,
			strokeStyle: strokeStyle,
			foregroundStyle: foregroundStyle,
			chartBody: chartBody
		)
	}

	// For a value worked out from a reading rather than stored on it
	init<Value, ChartBody: ChartContent, ForegroundStyle: ShapeStyle>(
		id: String,
		value: @escaping (TelemetryEntity) -> Value,
		name: String,
		abbreviatedName: String,
		unit: String? = nil,
		axis: MetricsAxis? = nil,
		conversion: ((Value) -> Value)? = nil,
		visible: Bool = true,
		strokeStyle: StrokeStyle = StrokeStyle(lineWidth: 4),
		foregroundStyle: @escaping ((ClosedRange<Float>?) -> ForegroundStyle?) = { _ in nil },
		@ChartContentBuilder chartBody: @escaping (MetricsChartSeries, ClosedRange<Float>?, Date, Value) -> ChartBody?
	) {

		// This works because TelemetryEntity is an @Model and conforms to PersistentModel
		self.id = id
		self.name = name
		self.abbreviatedName = abbreviatedName
		self.unit = unit
		self.axis = axis ?? .padded(id)
		self.visible = visible
		self.strokeStyle = strokeStyle
		
		// By saving these closures, MetricsChartSeries can be type agnostic
		// This is a less elegant form of type erasure, but doesn't require a new Any-type
		self.foregroundStyle = { range in foregroundStyle(range).map({ AnyShapeStyle($0) }) }
		self.chartBodyClosure = { series, range, entity in
			guard let time = entity.time else { return nil }
			// The chart draws the converted value, so it uses the same units as the table.
			let raw = value(entity)
			let content = chartBody(series, range, time, conversion?(raw) ?? raw)
			// Per-mark VoiceOver descriptors, applied centrally so every telemetry series
			// (AirQuality + Environment charts) becomes navigable with consistent phrasing.
			let timeText = time.formatted(date: .abbreviated, time: .shortened)
			let label = String(
				localized: "\(series.name.localized) at \(timeText)",
				comment: "VoiceOver label for a data point on a metrics chart. First value is the metric name, second is the timestamp."
			)
			let valueText: String
			if let value = series.valueClosure(entity) {
				let number = Double(value).formatted(.number.precision(.fractionLength(1)))
				if let unit = series.unit, !unit.isEmpty {
					valueText = "\(number) \(unit)"
				} else {
					valueText = number
				}
			} else {
				valueText = String(localized: "No reading", comment: "VoiceOver value spoken when a metric data point has no reading.")
			}
			return AnyChartContent(
				content
					.accessibilityLabel(label)
					.accessibilityValue(valueText)
			)
		}
		self.valueClosure = { te in
			if let conversion {
				if let plottable = conversion(value(te)) as? (any Plottable) {
					return plottable.floatValue ?? 0.0
				}
			} else {
				if let plottable = value(te) as? (any Plottable) {
					return plottable.floatValue
				}
			}
			return nil
		}
	}

	// Return the value for this series attribute given a full row of telemetry data
	func valueFor(_ te: TelemetryEntity) -> Float? {
		return self.valueClosure(te)?.floatValue
	}

	// Return the chart content for this series given a full row of telemetry data
	func body<T>(_ te: TelemetryEntity, inChartRange chartRange: ClosedRange<T>? = nil) -> AnyChartContent? where T: BinaryFloatingPoint {
		let range = chartRange.map { Float($0.lowerBound)...Float($0.upperBound) }
		return chartBodyClosure(self, range, te)
	}
}

extension MetricsChartSeries: Identifiable, Hashable {

	static func == (lhs: MetricsChartSeries, rhs: MetricsChartSeries) -> Bool {
		lhs.id == rhs.id
	}

	func hash(into hasher: inout Hasher) {
		hasher.combine(id)
	}
}

extension Plottable {
	var floatValue: Float? {
		if let integerValue = self.primitivePlottable as? any BinaryInteger {
			return Float(integerValue)
		} else if let floatingPointValue = self.primitivePlottable as? any BinaryFloatingPoint {
			return Float(floatingPointValue)
		}
		return nil
	}
	var doubleValue: Double? {
		if let integerValue = self.primitivePlottable as? any BinaryInteger {
			return Double(integerValue)
		} else if let floatingPointValue = self.primitivePlottable as? any BinaryFloatingPoint {
			return Double(floatingPointValue)
		}
		return nil
	}
}
