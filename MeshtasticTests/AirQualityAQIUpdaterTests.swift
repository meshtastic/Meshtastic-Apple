//
//  AirQualityAQIUpdaterTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/6/26.
//

import Foundation
import SwiftData
import Testing
@testable import Meshtastic

/// The stored AQI the node list row shows, and when the row shows it.
///
/// Serialized because the telemetry lookups read the backfill flag from UserDefaults.
@Suite("Node row air quality index", .serialized)
@MainActor
struct AirQualityAQIUpdaterTests {

	private static let nodeNum: Int64 = 0x1234_5678

	private var calendar: Calendar {
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = TimeZone(identifier: "UTC")!
		return calendar
	}

	/// 10:30 UTC, so readings at ten past the hour fall in clear clock-hour buckets.
	private var now: Date {
		calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 10, minute: 30))!
	}

	private func makeContainer() throws -> ModelContainer {
		let schema = Schema(versionedSchema: MeshtasticSchema.current)
		let config = ModelConfiguration(
			"AirQualityAQIUpdaterTests-\(UUID().uuidString)",
			schema: schema,
			isStoredInMemoryOnly: true,
			allowsSave: true
		)
		return try ModelContainer(for: schema, configurations: config)
	}

	private func withBackfill<T>(complete: Bool, _ body: () throws -> T) rethrows -> T {
		let saved = TelemetryNodeNumBackfill.isComplete
		TelemetryNodeNumBackfill.isComplete = complete
		defer { TelemetryNodeNumBackfill.isComplete = saved }
		return try body()
	}

	@discardableResult
	private func makeNode(in context: ModelContext) -> NodeInfoEntity {
		let node = NodeInfoEntity()
		node.num = Self.nodeNum
		node.id = Self.nodeNum
		context.insert(node)
		return node
	}

	private func addReading(pm25: UInt32?, hoursAgo: Double, nodeNum: Int64 = nodeNum, type: Int32 = 3, in context: ModelContext) {
		let row = TelemetryEntity()
		row.metricsType = type
		row.pm25Standard = pm25
		row.time = now.addingTimeInterval(-hoursAgo * 60 * 60)
		row.nodeNum = nodeNum
		context.insert(row)
	}

	private func storedNode(in container: ModelContainer) throws -> NodeInfoEntity? {
		let num = Self.nodeNum
		return try ModelContext(container).fetch(FetchDescriptor<NodeInfoEntity>(predicate: #Predicate { $0.num == num })).first
	}

	/// Computes and stores the way the app does: the worker reads, MeshPackets writes and saves.
	private func update(now: Date, calendar: Calendar, in context: ModelContext) throws {
		guard let value = AirQualityAQIUpdater.compute(nodeNum: Self.nodeNum, now: now, calendar: calendar, in: context) else { return }
		if AirQualityAQIUpdater.store(value, nodeNum: Self.nodeNum, in: context) {
			try context.save()
		}
	}

	@Test func storesNowCastAQIAndNewestReadingTime() throws {
		try withBackfill(complete: true) {
			let container = try makeContainer()
			let seed = ModelContext(container)
			makeNode(in: seed)
			// 20 past the hour (10:10, 9:10, 8:10), all 35 µg/m³.
			addReading(pm25: 35, hoursAgo: 0 + 20.0 / 60, in: seed)
			addReading(pm25: 35, hoursAgo: 1 + 20.0 / 60, in: seed)
			addReading(pm25: 35, hoursAgo: 2 + 20.0 / 60, in: seed)
			// Older than 12 hours, another node, another metrics type: all left out.
			addReading(pm25: 300, hoursAgo: 13, in: seed)
			addReading(pm25: 300, hoursAgo: 1, nodeNum: 42, in: seed)
			addReading(pm25: 300, hoursAgo: 1, type: 1, in: seed)
			try seed.save()

			try update(now: now, calendar: calendar, in: ModelContext(container))

			let node = try #require(try storedNode(in: container))
			let expected = try #require(EPAAirQuality.aqi(fromPM25: 35))
			#expect(node.airQualityAQI == Int32(expected))
			#expect(node.airQualityAQITime == now.addingTimeInterval(-20 * 60))
		}
	}

	@Test func findsRowsTheBackfillHasNotReached() throws {
		try withBackfill(complete: false) {
			let container = try makeContainer()
			let seed = ModelContext(container)
			makeNode(in: seed)
			addReading(pm25: 12, hoursAgo: 0.2, in: seed)
			addReading(pm25: 12, hoursAgo: 1.2, in: seed)
			try seed.save()

			try update(now: now, calendar: calendar, in: ModelContext(container))

			let expected = try #require(EPAAirQuality.aqi(fromPM25: 12))
			#expect(try storedNode(in: container)?.airQualityAQI == Int32(expected))
		}
	}

	@Test func clearsWhenRecentHistoryRunsOut() throws {
		try withBackfill(complete: true) {
			let container = try makeContainer()
			let seed = ModelContext(container)
			let node = makeNode(in: seed)
			node.airQualityAQI = 80
			node.airQualityAQITime = now.addingTimeInterval(-5 * 60 * 60)
			// One reading five hours ago: not two of the three most recent hours.
			addReading(pm25: 20, hoursAgo: 5, in: seed)
			try seed.save()

			try update(now: now, calendar: calendar, in: ModelContext(container))

			let stored = try #require(try storedNode(in: container))
			#expect(stored.airQualityAQI == nil)
			#expect(stored.airQualityAQITime == nil)
		}
	}

	@Test func doesNothingForAMissingNode() throws {
		try withBackfill(complete: true) {
			let container = try makeContainer()
			let seed = ModelContext(container)
			addReading(pm25: 35, hoursAgo: 0.2, in: seed)
			addReading(pm25: 35, hoursAgo: 1.2, in: seed)
			try seed.save()

			let context = ModelContext(container)
			try update(now: now, calendar: calendar, in: context)

			#expect(context.hasChanges == false)
			#expect(try ModelContext(container).fetchCount(FetchDescriptor<NodeInfoEntity>()) == 0)
		}
	}

	@Test func rowShowsTheAQIUntilTheGaugeWouldDropIt() {
		// Newest reading at 9:05: the gauge's NowCast lasts through 10:59, since it needs 2 of
		// the 3 most recent clock hours.
		let reading = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 9, minute: 5))!
		let expiry = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 11))!
		#expect(NodeListRowSummary.airQualityExpiry(time: reading, calendar: calendar) == expiry)
		#expect(NodeListRowSummary.displayedAirQualityAQI(92, time: reading, now: now, calendar: calendar) == 92)
		#expect(NodeListRowSummary.displayedAirQualityAQI(92, time: reading, now: expiry.addingTimeInterval(-1), calendar: calendar) == 92)
		#expect(NodeListRowSummary.displayedAirQualityAQI(92, time: reading, now: expiry, calendar: calendar) == nil)
		#expect(NodeListRowSummary.displayedAirQualityAQI(92, time: nil, now: now, calendar: calendar) == nil)
		#expect(NodeListRowSummary.displayedAirQualityAQI(nil, time: reading, now: now, calendar: calendar) == nil)
		#expect(NodeListRowSummary.displayedAirQualityAQI(612, time: reading, now: now, calendar: calendar) == 500)
		#expect(NodeListRowSummary.displayedAirQualityAQI(-4, time: reading, now: now, calendar: calendar) == 0)
	}

	@Test func rowExpiryMatchesTheNowCast() {
		// Readings every 15 minutes through 10:05, then silence: the NowCast and the row's
		// expiry should give out at the same moment.
		let start = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 8))!
		let last = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 10, minute: 5))!
		var readings: [(date: Date, pm25: Double)] = []
		var date = start
		while date <= last {
			readings.append((date: date, pm25: 30))
			date = date.addingTimeInterval(15 * 60)
		}
		let newest = readings.last!.date
		let expiry = NodeListRowSummary.airQualityExpiry(time: newest, calendar: calendar)
		#expect(EPAAirQuality.nowCastAQI(from: readings, now: expiry.addingTimeInterval(-60), calendar: calendar) != nil)
		#expect(EPAAirQuality.nowCastAQI(from: readings, now: expiry, calendar: calendar) == nil)
	}

	@Test func rowRefreshesWhenTheStoredAQIChanges() throws {
		let container = try makeContainer()
		let node = makeNode(in: ModelContext(container))
		let before = NodeRowRefreshKey(node)
		node.airQualityAQI = 42
		node.airQualityAQITime = now
		#expect(NodeRowRefreshKey(node) != before)
	}

	@Test func accessibilityTextNamesTheCategory() {
		let text = NodeListRowSummary.airQualityAccessibilityText(92)
		#expect(text.contains("92"))
		#expect(text.contains(Aqi.moderate.description))
	}
}
