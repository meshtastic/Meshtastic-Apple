//
//  AirQualityAQIValues.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/6/26.
//

import Foundation
import SwiftData

/// The NowCast AQI as of each air quality reading, shared by the log's AQI column and chart
/// series. The AQI is worked out from PM2.5 (Standard) only (design#54).
final class AirQualityAQIValues {

	var byID: [PersistentIdentifier: Int] = [:]

	private var lastCount = -1
	private var lastNewest: Date?

	func value(for entity: TelemetryEntity) -> Int? {
		byID[entity.persistentModelID]
	}

	/// Works out the AQI for every reading, in any order. Skipped when the number of readings
	/// and the newest time haven't changed since the last call.
	func update(from readings: [TelemetryEntity], calendar: Calendar = .current) {
		let newest = readings.compactMap(\.time).max()
		guard readings.count != lastCount || newest != lastNewest else { return }
		lastCount = readings.count
		lastNewest = newest

		var entities: [TelemetryEntity] = []
		var inputs: [(date: Date, pm25: Double)] = []
		for reading in readings {
			guard let time = reading.time, let pm25 = reading.pm25Standard else { continue }
			entities.append(reading)
			inputs.append((date: time, pm25: Double(pm25)))
		}
		let values = EPAAirQuality.nowCastAQISeries(inputs, calendar: calendar)
		var result: [PersistentIdentifier: Int] = [:]
		for (entity, value) in zip(entities, values) {
			if let value {
				result[entity.persistentModelID] = value
			}
		}
		byID = result
	}
}
