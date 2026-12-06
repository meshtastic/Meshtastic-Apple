//
//  AirQualityAQIUpdater.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/6/26.
//

import Foundation
import OSLog
import SwiftData

/// Keeps `NodeInfoEntity.airQualityAQI` current so the node list row can show it without reading
/// telemetry. The NowCast needs up to 12 hours of readings, so it is computed off the main thread
/// after the air quality reading is saved, at most once every two minutes per node, and MeshPackets
/// stores the result. A reading that arrives inside that window makes sure one more update runs when it ends.
@MainActor
final class AirQualityAQIUpdater {

	static let shared = AirQualityAQIUpdater()

	/// Shortest time between two updates for the same node.
	static let minimumInterval: TimeInterval = 120

	private var lastRun: [Int64: Date] = [:]
	private var scheduled: Set<Int64> = []

	/// Queues an update for each node. Called after MeshPackets saves air quality readings.
	func schedule(_ nodeNums: Set<Int64>) {
		for nodeNum in nodeNums where nodeNum != 0 && !scheduled.contains(nodeNum) {
			scheduled.insert(nodeNum)
			let delay = lastRun[nodeNum].map { max(0, Self.minimumInterval - Date().timeIntervalSince($0)) } ?? 0
			Task { @MainActor in
				if delay > 0 {
					try? await Task.sleep(for: .seconds(delay))
				}
				self.scheduled.remove(nodeNum)
				self.lastRun[nodeNum] = Date()
				self.run(nodeNum)
			}
		}
	}

	private func run(_ nodeNum: Int64) {
		let persistence = PersistenceController.shared
		guard !persistence.isProvisionalPendingFirstUnlock,
			  AccessoryManager.shared.appState?.isDatabaseResetting != true else { return }
		let container = persistence.container
		// Detached so the 12-hour fetch runs off the main thread. Only the result goes to
		// MeshPackets, which writes the node: background writes go through it.
		Task.detached(priority: .utility) {
			let worker = AirQualityAQIWorker(modelContainer: container)
			guard let value = await worker.compute(nodeNum: nodeNum) else { return }
			// Read on the main actor: the shared instance is built there, and may have been
			// replaced while the fetch ran.
			let packets = await MainActor.run { MeshPackets.shared }
			await packets.storeAirQualityAQI(value, nodeNum: nodeNum)
		}
	}

	/// The node's NowCast AQI from its last 12 hours of PM2.5 readings, with the time of the newest
	/// reading, or a nil AQI when there isn't enough recent history. Nil when the readings can't be
	/// fetched. Only reads.
	nonisolated static func compute(
		nodeNum: Int64,
		now: Date = Date(),
		calendar: Calendar = .current,
		in context: ModelContext
	) -> AirQualityAQIValue? {
		let since = now.addingTimeInterval(-12 * 60 * 60)
		let descriptor = FetchDescriptor<TelemetryEntity>(
			predicate: TelemetryEntity.predicate(forNode: nodeNum, metricsType: 3, since: since)
		)
		let rows: [TelemetryEntity]
		do {
			rows = try context.fetch(descriptor)
		} catch {
			Logger.data.error("💥 [AQI] Air quality fetch failed: \(error.localizedDescription, privacy: .public)")
			return nil
		}
		let readings = rows.compactMap { row -> (date: Date, pm25: Double)? in
			guard let time = row.time, let pm25 = row.pm25Standard else { return nil }
			return (date: time, pm25: Double(pm25))
		}
		let aqi = EPAAirQuality.nowCastAQI(from: readings, now: now, calendar: calendar).map { Int32($0) }
		// A reading timed ahead of our clock counts as now, so it can't keep the row showing it.
		let time = aqi == nil ? nil : readings.map(\.date).max().map { min($0, now) }
		return AirQualityAQIValue(aqi: aqi, time: time)
	}

	/// Puts the value on the node in `context`. Returns whether anything changed; false when the
	/// node is gone. The caller saves.
	nonisolated static func store(_ value: AirQualityAQIValue, nodeNum: Int64, in context: ModelContext) -> Bool {
		var nodeDescriptor = FetchDescriptor<NodeInfoEntity>(predicate: #Predicate { $0.num == nodeNum })
		nodeDescriptor.fetchLimit = 1
		guard let node = try? context.fetch(nodeDescriptor).first,
			  node.airQualityAQI != value.aqi || node.airQualityAQITime != value.time else { return false }
		node.airQualityAQI = value.aqi
		node.airQualityAQITime = value.time
		return true
	}
}

/// A node's stored AQI and the time of the newest reading it came from.
struct AirQualityAQIValue: Sendable, Equatable {
	let aqi: Int32?
	let time: Date?
}

@ModelActor
actor AirQualityAQIWorker {
	func compute(nodeNum: Int64) -> AirQualityAQIValue? {
		AirQualityAQIUpdater.compute(nodeNum: nodeNum, in: modelContext)
	}
}
