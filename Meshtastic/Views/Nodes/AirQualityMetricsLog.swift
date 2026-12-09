//
//  AirQualityMetricsLog.swift
//  Meshtastic
//
//  Particulate-matter (PM) air quality telemetry log (issue #2040).
//
import SwiftUI
import Charts
import OSLog
import SwiftData

struct AirQualityMetricsLog: View {

	@Environment(\.modelContext) private var context
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass

	/// Table on iPhone shows only its first column, even in a regular size class.
	private var showsWideTable: Bool {
		horizontalSizeClass == .regular && UIDevice.current.userInterfaceIdiom != .phone
	}
	@EnvironmentObject var accessoryManager: AccessoryManager
	@State private var isPresentingClearLogConfirm: Bool = false
	@State var isExporting = false
	@State var exportString = ""
	@Bindable var node: NodeInfoEntity

	@StateObject var columnList: MetricsColumnList
	@StateObject var seriesList: MetricsSeriesList
	/// NowCast AQI per reading, read by the AQI column and series. Kept from the first init along
	/// with the two lists, so all three stay the same instance.
	@State private var aqiValues: AirQualityAQIValues

	init(node: NodeInfoEntity) {
		let aqiValues = AirQualityAQIValues()
		_node = Bindable(node)
		_aqiValues = State(initialValue: aqiValues)
		_columnList = StateObject(wrappedValue: .airQualityDefaultColumns(aqi: aqiValues))
		_seriesList = StateObject(wrappedValue: .airQualityDefaultChartSeries(aqi: aqiValues))
	}

	@State var isEditingColumnConfiguration = false
	@State private var chartData: [TelemetryEntity] = []
	@State private var totalReadings = 0
	/// Columns some reading in `chartData` fills, so empty ones stay out of the table.
	@State private var populatedColumnIDs: Set<String> = []

	// AirQualityMetrics telemetry is stored with metricsType 3.
	private let metricsType: Int32 = 3

	var body: some View {
		VStack {
			// Gate on recent (last 7 days) data, not the all-time count: a node with only older
			// readings would otherwise satisfy the count but render an empty chart/table.
			if !chartData.isEmpty {
				VStack {
					if chartData.count > 0 {
						GroupBox(label: Label("\(totalReadings) Readings Total", systemImage: "chart.xyaxis.line")) {
							MetricsChartStack(groups: seriesList.chartGroups(forData: chartData), points: chartData)
						}
					}

					// Dynamic table column using SwiftUI Table requires TableColumnForEach which requires the target
					// to be bumped to 17.4 -- Until that happens, the existing non-configurable table is used.
					let tableColumns = columnList.visible(populated: populatedColumnIDs)
					if showsWideTable {
						// Rows keyed by model id, as the chart's ForEach is (#2707): Xcode 27's type
						// checker can give up here and claim TelemetryEntity isn't Identifiable.
						Table(chartData.map(AirQualityTableRow.init)) {
							TableColumnForEach(tableColumns) { col in
								TableColumn(col.name) { row in
									col.body(row.entity)
								}
							}
						}
					} else {
						ScrollView {
							LazyVGrid(columns: columnList.gridItems(for: tableColumns), alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
								GridRow {
									ForEach(tableColumns) { col in
										Text(col.abbreviatedName)
											.font(.caption)
											.fontWeight(.bold)
									}
								}
								ForEach(chartData) { em  in
									GridRow {
										ForEach(tableColumns) { col in
											col.body(em)
												.font(.caption)
										}
									}
								}
							}
							.padding(.leading, 15)
							.padding(.trailing, 5)
						}
					}
				}
				HStack {
					let wide = horizontalSizeClass == .regular
					let buttonSize: ControlSize = wide ? .large : .small
					let imageScale: Image.Scale = wide ? .medium : .small
					Button {
						self.isEditingColumnConfiguration = true
					} label: {
						Label("Config", systemImage: "tablecells")
							.imageScale(imageScale)
					}
					.buttonStyle(.bordered)
					.buttonBorderShape(.capsule)
					.controlSize(buttonSize)
					.padding(.bottom)
					.padding(.leading)
					.hostedSheet(isPresented: self.$isEditingColumnConfiguration) {
						MetricsColumnDetail(columnList: columnList, seriesList: seriesList)
					}
					Button(role: .destructive) {
						isPresentingClearLogConfirm = true
					} label: {
						Label("Clear", systemImage: "trash.fill")
							.imageScale(imageScale)
					}
					.buttonStyle(.bordered)
					.buttonBorderShape(.capsule)
					.controlSize(buttonSize)
					.padding(.bottom)
					.hostedConfirmation(
						"Are you sure?",
						isPresented: $isPresentingClearLogConfirm,
						titleVisibility: .visible
						) {
							Button("Delete all air quality metrics?", role: .destructive) {
								Task {
									if await MeshPackets.shared.clearTelemetry(destNum: node.num, metricsType: metricsType) {
										Logger.services.info("Cleared Air Quality Metrics for \(node.num, privacy: .public)")
										await MainActor.run {
											refreshMetrics()
											NotificationCenter.default.post(name: .nodeLogAvailabilityDidChange, object: node.num)
										}
									} else {
										Logger.services.error("Clear Air Quality Metrics Log Failed")
									}
								}
							}
					}
					Button {
						exportString = telemetryToCsvFile(telemetry: chartData, metricsType: Int(metricsType), aqi: aqiValues.value(for:))
						isExporting = true
					} label: {
						Label("Save", systemImage: "square.and.arrow.down")
							.imageScale(imageScale)
					}
					.hostedWindowOnly()
					.buttonStyle(.bordered)
					.buttonBorderShape(.capsule)
					.controlSize(buttonSize)
					.padding(.bottom)
					.padding(.trailing)
				}

			} else {
				ContentUnavailableView("No Air Quality Metrics", systemImage: "slash.circle")
			}
		}
		.onAppear {
			refreshMetrics()
		}
		.onChange(of: node.lastHeard) {
			refreshMetrics()
		}

		.navigationTitle("Air Quality Metrics Log")
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				ConnectedDevice(deviceConnected: accessoryManager.isConnected, name: accessoryManager.activeConnection?.device.shortName ?? "?")
			}
		}
		.fileExporter(
			isPresented: $isExporting,
			document: CsvDocument(emptyCsv: exportString),
			contentType: .commaSeparatedText,
			defaultFilename: CsvDocument.exportFilename("\(node.user?.longName ?? "Node") Air Quality Metrics Log \(Date.now.exportTimestamp)"),
			onCompletion: { result in
				switch result {
				case .success:
					self.isExporting = false
					Logger.services.info("Air quality metrics log download succeeded.")
				case .failure(let error):
					Logger.services.error("Air quality metrics log download failed: \(error.localizedDescription, privacy: .public)")
				}
			}
		)
	}

	private func refreshMetrics() {
		totalReadings = node.telemetryCount(ofType: metricsType, context: context)
		let oneWeekAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date.distantPast
		let shown = node.safeTelemetries(ofType: metricsType)
			.filter { ($0.time ?? Date.distantPast) >= oneWeekAgo }
			.sorted { ($0.time ?? .distantPast) > ($1.time ?? .distantPast) }
		// The oldest rows shown need the 12 hours before them for their AQI. The list is capped,
		// so those readings are fetched on their own.
		aqiValues.update(from: shown + airQualityHistory(before: shown.last?.time))
		// Set after the AQI so this redraw shows it.
		chartData = shown
		populatedColumnIDs = columnList.populatedIDs(in: chartData)
		// While the log has an AQI, the particulate readings start hidden, in the table and the chart:
		// PM2.5, which the AQI is worked out from, and PM1.0 and PM10 with it. Shown or hidden in the
		// column picker, they stay as chosen.
		let hasAQI = populatedColumnIDs.contains("aqi")
		columnList.setDefaultVisibility(!hasAQI, for: Self.particulateIDs)
		seriesList.setDefaultVisibility(!hasAQI, for: Self.particulateIDs)
	}

	/// The standard PM readings that start hidden while the log has an AQI. The environmental ones
	/// start hidden anyway.
	private static let particulateIDs: Set<String> = ["pm10Standard", "pm25Standard", "pm100Standard"]

	/// Readings in the 12 hours before `oldest`, for the AQI of the oldest rows shown.
	private func airQualityHistory(before oldest: Date?) -> [TelemetryEntity] {
		guard let oldest, let start = Calendar.current.date(byAdding: .hour, value: -12, to: oldest) else { return [] }
		var descriptor = FetchDescriptor<TelemetryEntity>(
			predicate: TelemetryEntity.predicate(forNode: node.num, metricsType: metricsType, from: start, before: oldest)
		)
		descriptor.fetchLimit = 2000
		return (try? context.fetch(descriptor)) ?? []
	}
}

/// A table row for one reading, identified by its model id.
private struct AirQualityTableRow: Identifiable {
	let entity: TelemetryEntity
	var id: PersistentIdentifier { entity.persistentModelID }
}
