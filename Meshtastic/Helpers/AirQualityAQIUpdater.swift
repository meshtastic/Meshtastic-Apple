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
		let generation = persistence.containerGeneration
		// Detached so the 12-hour fetch runs off the main thread. Only the result goes to
		// MeshPackets, which writes the node: background writes go through it.
		Task.detached(priority: .utility) {
			let worker = AirQualityAQIWorker(modelContainer: container)
			guard let value = await worker.compute(nodeNum: nodeNum) else { return }
			// Read on the main actor: the shared instance is built there. A result worked out
			// before a database reset is dropped, so it can't land on a node in the new store.
			let packets = await MainActor.run { () -> MeshPackets? in
				guard persistence.containerGeneration == generation,
					  AccessoryManager.shared.appState?.isDatabaseResetting != true else { return nil }
				return MeshPackets.shared
			}
			await packets?.storeAirQualityAQI(value, nodeNum: nodeNum)
		}
	}

	/// The node's NowCast AQI from its last 12 hours of PM2.5 readings, with when it runs out if no
	/// new reading arrives, or a nil AQI when there isn't enough recent history. Nil when the readings can't be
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
		let expiry = aqi == nil ? nil : EPAAirQuality.nowCastExpiry(from: readings, now: now, calendar: calendar)
		return AirQualityAQIValue(aqi: aqi, expiry: expiry)
	}

	/// Puts the value on the node in `context`. Returns whether anything changed; false when the
	/// node is gone. The caller saves.
	nonisolated static func store(_ value: AirQualityAQIValue, nodeNum: Int64, in context: ModelContext) -> Bool {
		var nodeDescriptor = FetchDescriptor<NodeInfoEntity>(predicate: #Predicate { $0.num == nodeNum })
		nodeDescriptor.fetchLimit = 1
		guard let node = try? context.fetch(nodeDescriptor).first,
			  node.airQualityAQI != value.aqi || node.airQualityAQIExpiry != value.expiry else { return false }
		node.airQualityAQI = value.aqi
		node.airQualityAQIExpiry = value.expiry
		return true
	}
}

/// A node's stored AQI and when it runs out if no new reading arrives.
struct AirQualityAQIValue: Sendable, Equatable {
	let aqi: Int32?
	let expiry: Date?
}

@ModelActor
actor AirQualityAQIWorker {
	func compute(nodeNum: Int64) -> AirQualityAQIValue? {
		AirQualityAQIUpdater.compute(nodeNum: nodeNum, in: modelContext)
	}
}
