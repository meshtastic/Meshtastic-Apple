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
			// Readings in hours 10, 9 and 8 still cover 2 of the last 3 hours at 11:00, not at 12:00.
			#expect(node.airQualityAQIExpiry == calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 12)))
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
			node.airQualityAQIExpiry = now.addingTimeInterval(-5 * 60 * 60)
			// One reading five hours ago: not two of the three most recent hours.
			addReading(pm25: 20, hoursAgo: 5, in: seed)
			try seed.save()

			try update(now: now, calendar: calendar, in: ModelContext(container))

			let stored = try #require(try storedNode(in: container))
			#expect(stored.airQualityAQI == nil)
			#expect(stored.airQualityAQIExpiry == nil)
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

	@Test func rowShowsTheAQIUntilItExpires() {
		let expiry = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 11))!
		#expect(NodeListRowSummary.displayedAirQualityAQI(92, expiry: expiry, now: now) == 92)
		#expect(NodeListRowSummary.displayedAirQualityAQI(92, expiry: expiry, now: expiry.addingTimeInterval(-1)) == 92)
		#expect(NodeListRowSummary.displayedAirQualityAQI(92, expiry: expiry, now: expiry) == nil)
		#expect(NodeListRowSummary.displayedAirQualityAQI(92, expiry: nil, now: now) == nil)
		#expect(NodeListRowSummary.displayedAirQualityAQI(nil, expiry: expiry, now: now) == nil)
		#expect(NodeListRowSummary.displayedAirQualityAQI(612, expiry: expiry, now: now) == 500)
		#expect(NodeListRowSummary.displayedAirQualityAQI(-4, expiry: expiry, now: now) == 0)
	}

	private func at(_ hour: Int, _ minute: Int = 0, day: Int = 1) -> Date {
		calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
	}

	@Test func expiryMatchesTheNowCast() {
		// Readings every 15 minutes from 8:00 through 10:05, then silence.
		var readings: [(date: Date, pm25: Double)] = []
		var date = at(8)
		while date <= at(10, 5) {
			readings.append((date: date, pm25: 30))
			date = date.addingTimeInterval(15 * 60)
		}
		let expiry = EPAAirQuality.nowCastExpiry(from: readings, now: at(10, 30), calendar: calendar)
		#expect(expiry == at(12))
		#expect(EPAAirQuality.nowCastAQI(from: readings, now: at(11, 59), calendar: calendar) != nil)
		#expect(EPAAirQuality.nowCastAQI(from: readings, now: at(12), calendar: calendar) == nil)
	}

	@Test func expiryFollowsAGapInTheReadings() {
		// 8:10 and 10:10 qualify at 10:30, but at 11:00 they sit in hours 3 and 1 ago.
		let readings = [(date: at(8, 10), pm25: 20.0), (date: at(10, 10), pm25: 20.0)]
		#expect(EPAAirQuality.nowCastExpiry(from: readings, now: at(10, 30), calendar: calendar) == at(11))
	}

	@Test func aReadingDatedAheadDoesNotExtendTheExpiry() {
		// 8:10 and 9:10 give 11:00; a reading dated tomorrow is left out, as the NowCast leaves it out.
		let readings = [(date: at(8, 10), pm25: 20.0), (date: at(9, 10), pm25: 20.0), (date: at(10, day: 2), pm25: 20.0)]
		#expect(EPAAirQuality.nowCastExpiry(from: readings, now: at(10, 30), calendar: calendar) == at(11))
		// One later in the current hour still counts.
		let sameHour = [(date: at(9, 10), pm25: 20.0), (date: at(10, 50), pm25: 20.0)]
		#expect(EPAAirQuality.nowCastExpiry(from: sameHour, now: at(10, 30), calendar: calendar) == at(12))
		#expect(EPAAirQuality.nowCastExpiry(from: [(date: at(10, 10), pm25: 20.0)], now: at(10, 30), calendar: calendar) == nil)
	}

	@Test func rowRefreshesWhenTheStoredAQIChanges() throws {
		let container = try makeContainer()
		let node = makeNode(in: ModelContext(container))
		let before = NodeRowRefreshKey(node)
		node.airQualityAQI = 42
		node.airQualityAQIExpiry = now
		#expect(NodeRowRefreshKey(node) != before)
	}

	@Test func accessibilityTextNamesTheCategory() {
		let text = NodeListRowSummary.airQualityAccessibilityText(92)
		#expect(text.contains("92"))
		#expect(text.contains(Aqi.moderate.description))
	}
}
