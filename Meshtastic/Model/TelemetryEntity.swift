//
//  TelemetryEntity.swift
//  Meshtastic
//
//  SwiftData model for telemetry data.
//  Replaces the manual Core Data TelemetryEntity+CoreDataClass/Properties files.
//

import Foundation
import SwiftData

@Model
final class TelemetryEntity {
	// Non-optional scalars
	var metricsType: Int32 = 0
	var numOnlineNodes: Int32 = 0
	var numPacketsRx: Int32 = 0
	var numPacketsRxBad: Int32 = 0
	var numPacketsTx: Int32 = 0
	var numRxDupe: Int32 = 0
	var numTotalNodes: Int32 = 0
	var numTxRelay: Int32 = 0
	var numTxRelayCanceled: Int32 = 0
	var time: Date?

	// Optional scalars (previously used @ManagedAttribute wrapper)
	var airUtilTx: Float?
	var barometricPressure: Float?
	var batteryLevel: Int32?
	var channelUtilization: Float?
	var current: Float?
	var distance: Float?
	var gasResistance: Float?
	var iaq: Int32?
	var irLux: Float?
	var lux: Float?
	var noiseFloor: Int32?
	var powerCh1Current: Float?
	var powerCh1Voltage: Float?
	var powerCh2Current: Float?
	var powerCh2Voltage: Float?
	var powerCh3Current: Float?
	var powerCh3Voltage: Float?
	var powerCh4Current: Float?
	var powerCh4Voltage: Float?
	var powerCh5Current: Float?
	var powerCh5Voltage: Float?
	var powerCh6Current: Float?
	var powerCh6Voltage: Float?
	var powerCh7Current: Float?
	var powerCh7Voltage: Float?
	var powerCh8Current: Float?
	var powerCh8Voltage: Float?
	var radiation: Float?
	var rainfall1H: Float?
	var rainfall24H: Float?
	var relativeHumidity: Float?
	var rssi: Int32?
	var snr: Float?
	var soilMoisture: UInt32?
	var soilTemperature: Float?
	var temperature: Float?
	var uptimeSeconds: Int32?
	var uvLux: Float?
	var voltage: Float?
	var weight: Float?
	var whiteLux: Float?
	var windDirection: Int32?
	var windGust: Float?
	var windLull: Float?
	var windSpeed: Float?

	// MARK: - Air Quality Metrics
	// Particulate matter concentrations (µg/m³) from the firmware's AirQualityMetrics telemetry
	// variant (metricsType 3), persisted like the other environment telemetry fields. See issue #2040.
	var pm10Standard: UInt32?
	var pm25Standard: UInt32?
	var pm100Standard: UInt32?
	var pm10Environmental: UInt32?
	var pm25Environmental: UInt32?
	var pm100Environmental: UInt32?
	/// CO2 in ppm, from the same AirQualityMetrics variant (design#53).
	var co2: UInt32?
	/// Sensirion VOC and NOx indices (1-500), from the same AirQualityMetrics variant.
	var vocIndex: Float?
	var noxIndex: Float?

	// MARK: - Host Metrics
	// From Linux meshtasticd nodes (metricsType 5). The host's uptime goes in `uptimeSeconds`.
	// Load averages are in hundredths, as the firmware sends them.
	var hostFreeMemoryBytes: Int64?
	var hostDiskFree1Bytes: Int64?
	var hostDiskFree2Bytes: Int64?
	var hostDiskFree3Bytes: Int64?
	var hostLoad1: Int32?
	var hostLoad5: Int32?
	var hostLoad15: Int32?
	var hostUserString: String?

	/// The node this reading belongs to. New rows are found by this number rather than through
	/// `nodeTelemetry`: setting the relationship makes SwiftData load every telemetry row the
	/// node has to update the inverse array, on each insert. See `TelemetryEntity+NodeNum.swift`.
	var nodeNum: Int64 = 0

	// Relationship. Only rows saved before `nodeNum` existed still use it; new rows leave it nil.
	var nodeTelemetry: NodeInfoEntity?

	// Computed property
	var dewPoint: Float? {
		guard let temp = self.temperature, let rh = self.relativeHumidity else {
			return nil
		}
		return Float(calculateDewPoint(temp: temp, relativeHumidity: rh, convertToLocale: false))
	}

	init() {}
}
