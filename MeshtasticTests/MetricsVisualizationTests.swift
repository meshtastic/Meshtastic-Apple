import Foundation
import Testing
import SwiftUI
import Charts

@testable import Meshtastic

// MARK: - MetricsColumnList Collection Tests

@Suite("MetricsColumnList Collection")
struct MetricsColumnListCollectionTests {

	private func makeColumn(id: String, visible: Bool = true) -> MetricsTableColumn {
		MetricsTableColumn(
			id: id,
			keyPath: \TelemetryEntity.batteryLevel,
			name: id,
			abbreviatedName: id,
			visible: visible
		) { _, _ in
			EmptyView()
		}
	}

	@Test func init_empty() {
		let list = MetricsColumnList()
		#expect(list.count == 0)
		#expect(list.startIndex == 0)
		#expect(list.endIndex == 0)
	}

	@Test func init_withColumns() {
		let col1 = makeColumn(id: "a")
		let col2 = makeColumn(id: "b")
		let list = MetricsColumnList(columns: [col1, col2])
		#expect(list.count == 2)
	}

	@Test func init_fromSequence() {
		let col = makeColumn(id: "a")
		let list = MetricsColumnList([col])
		#expect(list.count == 1)
	}

	@Test func subscript_get() {
		let col = makeColumn(id: "test")
		let list = MetricsColumnList(columns: [col])
		#expect(list[0].id == "test")
	}

	@Test func subscript_set() {
		let col1 = makeColumn(id: "a")
		let col2 = makeColumn(id: "b")
		let list = MetricsColumnList(columns: [col1])
		list[0] = col2
		#expect(list[0].id == "b")
	}

	@Test func subscript_range() {
		let col1 = makeColumn(id: "a")
		let col2 = makeColumn(id: "b")
		let col3 = makeColumn(id: "c")
		let list = MetricsColumnList(columns: [col1, col2, col3])
		let slice = list[0..<2]
		#expect(slice.count == 2)
	}

	@Test func indexAfter() {
		let list = MetricsColumnList(columns: [makeColumn(id: "a")])
		#expect(list.index(after: 0) == 1)
	}

	@Test func append() {
		let list = MetricsColumnList()
		list.append(makeColumn(id: "new"))
		#expect(list.count == 1)
		#expect(list[0].id == "new")
	}

	@Test func remove_at() {
		let list = MetricsColumnList(columns: [makeColumn(id: "a"), makeColumn(id: "b")])
		let removed = list.remove(at: 0)
		#expect(removed.id == "a")
		#expect(list.count == 1)
		#expect(list[0].id == "b")
	}

	@Test func removeAll() {
		let list = MetricsColumnList(columns: [makeColumn(id: "a"), makeColumn(id: "b")])
		list.removeAll()
		#expect(list.count == 0)
	}

	@Test func insert() {
		let list = MetricsColumnList(columns: [makeColumn(id: "a"), makeColumn(id: "c")])
		list.insert(makeColumn(id: "b"), at: 1)
		#expect(list.count == 3)
		#expect(list[1].id == "b")
	}

	@Test func replaceSubrange() {
		let list = MetricsColumnList(columns: [makeColumn(id: "a"), makeColumn(id: "b"), makeColumn(id: "c")])
		list.replaceSubrange(1..<2, with: [makeColumn(id: "x"), makeColumn(id: "y")])
		#expect(list.count == 4)
		#expect(list[1].id == "x")
		#expect(list[2].id == "y")
	}

	@Test func visible_filtersCorrectly() {
		let list = MetricsColumnList(columns: [
			makeColumn(id: "a", visible: true),
			makeColumn(id: "b", visible: false),
			makeColumn(id: "c", visible: true)
		])
		#expect(list.visible.count == 2)
	}

	@Test func columnsNoReadingFillsAreLeftOut() {
		// A particulate sensor: PM2.5 readings, never CO2.
		func column<Value>(_ id: String, _ keyPath: KeyPath<TelemetryEntity, Value>) -> MetricsTableColumn {
			MetricsTableColumn(id: id, keyPath: keyPath, name: id, abbreviatedName: id) { _, _ in Text(verbatim: "") }
		}
		let list = MetricsColumnList(columns: [
			column("pm25Standard", \.pm25Standard), column("co2", \.co2), column("time", \.time)
		])
		let readings = (0..<3).map { _ in
			let row = TelemetryEntity()
			row.pm25Standard = 12
			row.time = .now
			return row
		}
		let populated = list.populatedIDs(in: readings)
		#expect(populated.contains("pm25Standard"))
		#expect(populated.contains("time"))
		#expect(!populated.contains("co2"))
		let shown = list.visible(populated: populated).map(\.id)
		#expect(shown == ["pm25Standard", "time"])
		#expect(list.gridItems(for: list.visible(populated: populated)).count == 2)
		// One reading with CO2 brings the column back.
		readings[0].co2 = 450
		#expect(list.visible(populated: list.populatedIDs(in: readings)).map(\.id).contains("co2"))
	}

	@Test func lastShownColumnHasNoTrailingSpacing() {
		// The last column in the list is left out, so the last one shown is "b".
		let list = MetricsColumnList(columns: [makeColumn(id: "a"), makeColumn(id: "b"), makeColumn(id: "c")])
		let shown = list.visible(populated: ["a", "b"])
		let items = list.gridItems(for: shown)
		#expect(items.count == 2)
		#expect(items.first?.spacing == 0.1)
		#expect(items.last?.spacing == 0)
	}

	@Test func aNonOptionalColumnAlwaysHasAValue() {
		let column = MetricsTableColumn(id: "packets", keyPath: \TelemetryEntity.numPacketsTx, name: "packets", abbreviatedName: "packets") { _, _ in EmptyView() }
		let readings = [TelemetryEntity(), TelemetryEntity()]
		#expect(readings.allSatisfy { column.hasValue($0) })
		#expect(MetricsColumnList(columns: [column]).populatedIDs(in: readings) == ["packets"])
	}

	@Test func toggleVisibility() {
		let col = makeColumn(id: "a", visible: true)
		let list = MetricsColumnList(columns: [col])
		#expect(col.visible == true)
		list.toggleVisibity(for: col)
		#expect(col.visible == false)
		list.toggleVisibity(for: col)
		#expect(col.visible == true)
	}

	@Test func toggleVisibility_nonExistentColumn_noOp() {
		let list = MetricsColumnList(columns: [makeColumn(id: "a")])
		let outsideCol = makeColumn(id: "b")
		list.toggleVisibity(for: outsideCol)
		// Should not crash or affect anything
		#expect(outsideCol.visible == true)
	}

	@Test func columnWithId_found() {
		let list = MetricsColumnList(columns: [
			makeColumn(id: "a"),
			makeColumn(id: "b")
		])
		let found = list.column(withId: "b")
		#expect(found?.id == "b")
	}

	@Test func columnWithId_notFound() {
		let list = MetricsColumnList(columns: [makeColumn(id: "a")])
		#expect(list.column(withId: "z") == nil)
	}

	@Test func gridItems_matchesVisibleCount() {
		let list = MetricsColumnList(columns: [
			makeColumn(id: "a", visible: true),
			makeColumn(id: "b", visible: false),
			makeColumn(id: "c", visible: true)
		])
		#expect(list.gridItems.count == 2)
	}
}

// MARK: - MetricsTableColumn

@Suite("MetricsTableColumn Properties")
struct MetricsTableColumnPropertyTests {

	@Test func identifiable() {
		let col = MetricsTableColumn(
			id: "test",
			keyPath: \TelemetryEntity.batteryLevel,
			name: "Test",
			abbreviatedName: "T",
			visible: true
		) { _, _ in EmptyView() }
		#expect(col.id == "test")
	}

	@Test func hashable_sameId() {
		let col1 = MetricsTableColumn(
			id: "test",
			keyPath: \TelemetryEntity.batteryLevel,
			name: "Test A",
			abbreviatedName: "A",
			visible: true
		) { _, _ in EmptyView() }
		let col2 = MetricsTableColumn(
			id: "test",
			keyPath: \TelemetryEntity.batteryLevel,
			name: "Test B",
			abbreviatedName: "B",
			visible: false
		) { _, _ in EmptyView() }
		#expect(col1 == col2)
		#expect(col1.hashValue == col2.hashValue)
	}

	@Test func hashable_differentId() {
		let col1 = MetricsTableColumn(
			id: "a",
			keyPath: \TelemetryEntity.batteryLevel,
			name: "A",
			abbreviatedName: "A",
			visible: true
		) { _, _ in EmptyView() }
		let col2 = MetricsTableColumn(
			id: "b",
			keyPath: \TelemetryEntity.batteryLevel,
			name: "B",
			abbreviatedName: "B",
			visible: true
		) { _, _ in EmptyView() }
		#expect(col1 != col2)
	}

	@Test func gridItemSize_withMinMax() {
		let col = MetricsTableColumn(
			id: "test",
			keyPath: \TelemetryEntity.batteryLevel,
			name: "Test",
			abbreviatedName: "T",
			minWidth: 50,
			maxWidth: 100,
			visible: true
		) { _, _ in EmptyView() }
		// gridItemSize returns .flexible(minimum:maximum:) when both are set
		let size = col.gridItemSize
		// We just verify it doesn't crash and returns a value
		_ = size
	}

	@Test func gridItemSize_withoutMinMax() {
		let col = MetricsTableColumn(
			id: "test",
			keyPath: \TelemetryEntity.batteryLevel,
			name: "Test",
			abbreviatedName: "T",
			visible: true
		) { _, _ in EmptyView() }
		let size = col.gridItemSize
		_ = size
	}

	@Test func defaultSpacing() {
		let col = MetricsTableColumn(
			id: "test",
			keyPath: \TelemetryEntity.batteryLevel,
			name: "Test",
			abbreviatedName: "T",
			visible: true
		) { _, _ in EmptyView() }
		#expect(col.spacing == 0.1)
	}

	@Test func customSpacing() {
		let col = MetricsTableColumn(
			id: "test",
			keyPath: \TelemetryEntity.batteryLevel,
			name: "Test",
			abbreviatedName: "T",
			spacing: 5.0,
			visible: true
		) { _, _ in EmptyView() }
		#expect(col.spacing == 5.0)
	}

	@Test func properties() {
		let col = MetricsTableColumn(
			id: "myId",
			keyPath: \TelemetryEntity.batteryLevel,
			name: "Battery Level",
			abbreviatedName: "Bat",
			minWidth: 30,
			maxWidth: 80,
			spacing: 2.0,
			visible: false
		) { _, _ in EmptyView() }
		#expect(col.name == "Battery Level")
		#expect(col.abbreviatedName == "Bat")
		#expect(col.minWidth == 30)
		#expect(col.maxWidth == 80)
		#expect(col.visible == false)
	}
}

// MARK: - Visibility Persistence

/// Tests that column/series visibility selections survive the view being recreated (the bug from
/// issue #1615). Each test injects an isolated `UserDefaults` suite so it neither reads nor clobbers
/// `UserDefaults.standard`.
@Suite("Metrics visibility persistence", .serialized)
struct MetricsVisibilityPersistenceTests {

	private func makeDefaults(_ suiteName: String) -> UserDefaults {
		let defaults = UserDefaults(suiteName: suiteName)!
		defaults.removePersistentDomain(forName: suiteName)
		return defaults
	}

	private func makeColumn(id: String, visible: Bool = true) -> MetricsTableColumn {
		MetricsTableColumn(
			id: id,
			keyPath: \TelemetryEntity.batteryLevel,
			name: id,
			abbreviatedName: id,
			visible: visible
		) { _, _ in EmptyView() }
	}

	private func makeSeries(id: String, visible: Bool = true) -> MetricsChartSeries {
		MetricsChartSeries(
			id: id,
			keyPath: \TelemetryEntity.batteryLevel,
			name: id,
			abbreviatedName: id,
			visible: visible,
			foregroundStyle: { _ in Color(red: 0.0, green: 0.0, blue: 1.0) }
		) { _, _, time, value in
			LineMark(x: .value("Time", time), y: .value("Value", Int(value ?? 0)))
		}
	}

	// MARK: Default visibility

	@Test("A default visibility changes only columns the user never chose")
	func defaultVisibilityLeavesChoicesAlone() {
		let defaults = makeDefaults("MetricsVisibility.columns.default")
		let list = MetricsColumnList(persistenceKey: "aq", columns: [
			makeColumn(id: "pm25", visible: true),
			makeColumn(id: "pm10", visible: true),
			makeColumn(id: "co2", visible: true)
		], store: defaults)
		list.setDefaultVisibility(false, for: ["pm25", "pm10"])
		#expect(list.column(withId: "pm25")?.visible == false)
		#expect(list.column(withId: "pm10")?.visible == false)
		#expect(list.column(withId: "co2")?.visible == true)

		// Shown in the picker: a later default doesn't hide it again, here or in a new list.
		list.toggleVisibity(for: list.column(withId: "pm25")!)
		list.setDefaultVisibility(false, for: ["pm25", "pm10"])
		#expect(list.column(withId: "pm25")?.visible == true)
		let reopened = MetricsColumnList(persistenceKey: "aq", columns: [
			makeColumn(id: "pm25", visible: true), makeColumn(id: "pm10", visible: true), makeColumn(id: "co2", visible: true)
		], store: defaults)
		reopened.setDefaultVisibility(false, for: ["pm25"])
		#expect(reopened.column(withId: "pm25")?.visible == true)
	}

	@Test("Toggling one column saves only that column, so defaults on the others aren't saved")
	func toggleSavesOnlyTheToggledColumn() {
		let defaults = makeDefaults("MetricsVisibility.columns.toggleOne")
		let columns = { [self.makeColumn(id: "pm25", visible: true), self.makeColumn(id: "co2", visible: true)] }
		let withAQI = MetricsColumnList(persistenceKey: "aq", columns: columns(), store: defaults)
		withAQI.setDefaultVisibility(false, for: ["pm25"])
		withAQI.toggleVisibity(for: withAQI.column(withId: "co2")!)
		// Another node's log, with no AQI: PM2.5 shows again, and the CO2 choice holds.
		let withoutAQI = MetricsColumnList(persistenceKey: "aq", columns: columns(), store: defaults)
		withoutAQI.setDefaultVisibility(true, for: ["pm25"])
		#expect(withoutAQI.column(withId: "pm25")?.visible == true)
		#expect(withoutAQI.column(withId: "co2")?.visible == false)
	}

	@Test("A default visibility changes only series the user never chose")
	func seriesDefaultVisibility() {
		let defaults = makeDefaults("MetricsVisibility.series.default")
		let list = MetricsSeriesList(persistenceKey: "aq", series: [makeSeries(id: "pm25"), makeSeries(id: "aqi")], store: defaults)
		list.setDefaultVisibility(false, for: ["pm25"])
		#expect(list.series.first { $0.id == "pm25" }?.visible == false)
		#expect(list.series.first { $0.id == "aqi" }?.visible == true)
		// With no AQI, the same call brings it back.
		list.setDefaultVisibility(true, for: ["pm25"])
		#expect(list.series.first { $0.id == "pm25" }?.visible == true)
	}

	// MARK: Columns

	@Test("Column visibility persists across new instances with the same key")
	func columnVisibilityPersists() {
		let defaults = makeDefaults("MetricsVisibility.columns.persist")
		let list = MetricsColumnList(persistenceKey: "env", columns: [
			makeColumn(id: "temp", visible: true),
			makeColumn(id: "lux", visible: false)
		], store: defaults)

		list.toggleVisibity(for: list.column(withId: "temp")!)   // true -> false
		list.toggleVisibity(for: list.column(withId: "lux")!)    // false -> true

		// A freshly built list (as happens when the view is recreated) restores the selections.
		let restored = MetricsColumnList(persistenceKey: "env", columns: [
			makeColumn(id: "temp", visible: true),
			makeColumn(id: "lux", visible: false)
		], store: defaults)

		#expect(restored.column(withId: "temp")?.visible == false)
		#expect(restored.column(withId: "lux")?.visible == true)
	}

	@Test("Columns absent from saved state keep their default visibility")
	func columnForwardCompatibility() {
		let defaults = makeDefaults("MetricsVisibility.columns.forward")
		let list = MetricsColumnList(persistenceKey: "env", columns: [makeColumn(id: "temp", visible: true)], store: defaults)
		list.toggleVisibity(for: list.column(withId: "temp")!) // persists { temp: false }

		// A later app version adds a column that isn't in the saved map.
		let restored = MetricsColumnList(persistenceKey: "env", columns: [
			makeColumn(id: "temp", visible: true),
			makeColumn(id: "newColumn", visible: true)
		], store: defaults)

		#expect(restored.column(withId: "temp")?.visible == false)     // restored from storage
		#expect(restored.column(withId: "newColumn")?.visible == true) // default preserved
	}

	@Test("Without a persistence key, column visibility is not saved")
	func columnNoKeyNoPersistence() {
		let defaults = makeDefaults("MetricsVisibility.columns.nokey")
		let list = MetricsColumnList(columns: [makeColumn(id: "temp", visible: true)], store: defaults)
		list.toggleVisibity(for: list[0]) // true -> false, but nothing is persisted

		let restored = MetricsColumnList(columns: [makeColumn(id: "temp", visible: true)], store: defaults)
		#expect(restored.column(withId: "temp")?.visible == true)
	}

	// MARK: Series

	@Test("Series visibility persists across new instances with the same key")
	func seriesVisibilityPersists() {
		let defaults = makeDefaults("MetricsVisibility.series.persist")
		let list = MetricsSeriesList(persistenceKey: "env", series: [
			makeSeries(id: "temp", visible: true),
			makeSeries(id: "humidity", visible: false)
		], store: defaults)

		list.toggleVisibity(for: list.series.first { $0.id == "temp" }!)     // true -> false
		list.toggleVisibity(for: list.series.first { $0.id == "humidity" }!) // false -> true

		let restored = MetricsSeriesList(persistenceKey: "env", series: [
			makeSeries(id: "temp", visible: true),
			makeSeries(id: "humidity", visible: false)
		], store: defaults)

		#expect(restored.series.first { $0.id == "temp" }?.visible == false)
		#expect(restored.series.first { $0.id == "humidity" }?.visible == true)
	}

	@Test("Without a persistence key, series visibility is not saved")
	func seriesNoKeyNoPersistence() {
		let defaults = makeDefaults("MetricsVisibility.series.nokey")
		let list = MetricsSeriesList(persistenceKey: nil, series: [makeSeries(id: "temp", visible: true)], store: defaults)
		list.toggleVisibity(for: list.series[0]) // true -> false, but nothing is persisted

		let restored = MetricsSeriesList(persistenceKey: nil, series: [makeSeries(id: "temp", visible: true)], store: defaults)
		#expect(restored.series.first { $0.id == "temp" }?.visible == true)
	}
}

// MARK: - Plottable floatValue extension

@Suite("Plottable floatValue")
struct PlottableFloatValueTests {

	@Test func intPlottable_hasFloatValue() {
		let val: Int = 42
		#expect(val.floatValue == 42.0)
	}

	@Test func doublePlottable_hasFloatValue() {
		let val: Double = 3.14
		// Float precision
		#expect(val.floatValue != nil)
		#expect(abs((val.floatValue ?? 0) - 3.14) < 0.01)
	}

	@Test func intPlottable_hasDoubleValue() {
		let val: Int = 100
		#expect(val.doubleValue == 100.0)
	}

	@Test func doublePlottable_hasDoubleValue() {
		let val: Double = 99.9
		#expect(val.doubleValue == 99.9)
	}

	@Test func floatPlottable_hasFloatValue() {
		let val: Float = 1.5
		#expect(val.floatValue == 1.5)
	}
}
