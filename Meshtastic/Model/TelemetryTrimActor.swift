//
//  TelemetryTrimActor.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/22/26.
//

import Foundation
import OSLog
import SwiftData

/// Keeps one node's telemetry of one metrics type under a cap, deleting the oldest rows first.
///
/// Create it off the main thread (from a detached task): a model actor created on the main
/// thread runs its work there, and this work scans the whole telemetry table.
@ModelActor
actor TelemetryTrimActor {

	/// Deletes the oldest rows past `keep` and saves. Returns how many were deleted, or nil if a
	/// fetch or the save failed.
	@discardableResult
	func trim(nodeNum: Int64, metricsType: Int32, keep: Int) -> Int? {
		let predicate = TelemetryEntity.predicate(forNode: nodeNum, metricsType: metricsType)
		do {
			let count = try modelContext.fetchCount(FetchDescriptor<TelemetryEntity>(predicate: predicate))
			guard count > keep else { return 0 }
			var oldest = FetchDescriptor<TelemetryEntity>(
				predicate: predicate,
				sortBy: [SortDescriptor(\TelemetryEntity.time, order: .forward)]
			)
			oldest.fetchLimit = count - keep
			let rows = try modelContext.fetch(oldest)
			for row in rows {
				modelContext.delete(row)
			}
			try modelContext.save()
			return rows.count
		} catch {
			modelContext.rollback()
			Logger.data.error("💥 [TelemetryEntity] Trimming telemetry failed: \(error.localizedDescription, privacy: .public)")
			return nil
		}
	}
}
