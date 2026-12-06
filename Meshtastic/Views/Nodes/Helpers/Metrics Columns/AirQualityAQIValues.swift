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

	func value(for entity: TelemetryEntity) -> Int? {
		byID[entity.persistentModelID]
	}

	/// Works out the AQI for every reading, in any order. Readings without PM2.5 get a value
	/// from the readings around them but add nothing to the averages.
	func update(from readings: [TelemetryEntity], calendar: Calendar = .current) {
		var entities: [TelemetryEntity] = []
		var inputs: [(date: Date, pm25: Double?)] = []
		for reading in readings {
			guard let time = reading.time else { continue }
			entities.append(reading)
			inputs.append((date: time, pm25: reading.pm25Standard.map(Double.init)))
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
