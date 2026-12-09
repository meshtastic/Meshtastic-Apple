// SwiftUIViewSnapshotTests.swift
// MeshtasticTests

import Testing
import SwiftUI
import SwiftData
import UIKit
import CoreLocation
@testable import Meshtastic
import MeshtasticProtobufs

// MARK: - Snapshot Helpers

/// Renders a SwiftUI view to a UIImage. When height is nil the view sizes itself
/// using its intrinsic content height for the given width (via sizeThatFits).
@MainActor
private func renderImage<V: View>(_ view: V, width: CGFloat, height: CGFloat? = nil, transparent: Bool = false, colorScheme: ColorScheme? = nil) -> UIImage {
	// Wrap the view to ignore safe area so content isn't inset by the device's safe area.
	// Inject colorScheme environment when specified so dark mode renders correctly
	// even in a windowless UIHostingController context.headii
	let wrappedView: AnyView
	if let scheme = colorScheme {
		wrappedView = AnyView(
			view
				.environment(\.colorScheme, scheme)
				.frame(width: width)
				.ignoresSafeArea()
		)
	} else {
		wrappedView = AnyView(
			view
				.frame(width: width)
				.ignoresSafeArea()
		)
	}
	let hostingController = UIHostingController(rootView: wrappedView)
	if transparent {
		hostingController.view.backgroundColor = .clear
	} else if let scheme = colorScheme {
		let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
		hostingController.view.backgroundColor = UIColor.systemBackground.resolvedColor(with: traits)
	} else {
		hostingController.view.backgroundColor = .systemBackground
	}

	// Measure the view's intrinsic height
	let fittingSize = hostingController.sizeThatFits(in: CGSize(width: width, height: height ?? UIView.layoutFittingExpandedSize.height))
	let resolvedHeight = height ?? max(fittingSize.height, 1)
	let size = CGSize(width: width, height: resolvedHeight)

	// Use a plain UIWindow without a window scene to avoid safe area insets entirely.
	let window = UIWindow(frame: CGRect(origin: .zero, size: size))
	window.rootViewController = hostingController
	window.isHidden = false

	// Negate any remaining safe area insets
	hostingController.additionalSafeAreaInsets = UIEdgeInsets(
		top: -hostingController.view.safeAreaInsets.top,
		left: -hostingController.view.safeAreaInsets.left,
		bottom: -hostingController.view.safeAreaInsets.bottom,
		right: -hostingController.view.safeAreaInsets.right
	)

	// Force layout at the correct size
	hostingController.view.frame = CGRect(origin: .zero, size: size)
	window.layoutIfNeeded()
	hostingController.view.setNeedsLayout()
	hostingController.view.layoutIfNeeded()

	let format = UIGraphicsImageRendererFormat()
	format.opaque = !transparent
	let renderer = UIGraphicsImageRenderer(size: size, format: format)
	return renderer.image { ctx in
		if transparent {
			ctx.cgContext.clear(CGRect(origin: .zero, size: size))
		}
		hostingController.view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
	}
}

/// Checks a rendered image against its reference dimensions without modifying
/// the reference. Set `MESHTASTIC_RECORD_SNAPSHOTS=1` in the test process to
/// create or replace references explicitly. Mac Catalyst references use their
/// own subdirectory so they cannot replace the checked-in iOS references.
/// When height is nil the view determines its own height via sizeThatFits.
/// When `forDocs` is true, the PNG is stored under `docs/assets/screenshots/`.
/// Otherwise it is stored in `__Snapshots__/` next to the test file.
@MainActor
private func assertViewSnapshot<V: View>(
	of view: V,
	width: CGFloat,
	height: CGFloat? = nil,
	transparent: Bool = false,
	colorScheme: ColorScheme? = nil,
	named name: String,
	forDocs: Bool = false,
	filePath: String = #filePath,
	sourceLocation: SourceLocation = #_sourceLocation
) {
	let image = renderImage(view, width: width, height: height, transparent: transparent, colorScheme: colorScheme)
	guard let pngData = image.pngData() else {
		Issue.record("Failed to generate PNG data", sourceLocation: sourceLocation)
		return
	}

	guard let cgImage = image.cgImage else {
		Issue.record("Failed to read rendered image dimensions", sourceLocation: sourceLocation)
		return
	}
	let snapshotFile = SnapshotReferencePath.referenceURL(
		testFileURL: URL(fileURLWithPath: filePath, isDirectory: false),
		snapshotName: name,
		forDocs: forDocs,
		platform: .current
	)

	do {
		try SnapshotReferenceStore().check(
			pngData: pngData,
			pixelDimensions: SnapshotPixelDimensions(width: cgImage.width, height: cgImage.height),
			referenceURL: snapshotFile,
			mode: .current()
		)
	} catch {
		Issue.record("\(error)", sourceLocation: sourceLocation)
	}
}

// MARK: - CircleText Snapshot Tests

@Suite("CircleText Snapshots")
struct CircleTextSnapshotTests {

	@Test("CircleText with short text")
	func circleTextShort() async {
		await assertViewSnapshot(of: CircleText(text: "N1", color: .yellow, circleSize: 80), width: 100, named: "circleTextShort")
	}

	@Test("CircleText with emoji")
	func circleTextEmoji() async {
		await assertViewSnapshot(of: CircleText(text: "😝", color: Color(uiColor: .systemRed), circleSize: 80), width: 100, named: "circleTextEmoji")
	}

	@Test("CircleText with long text")
	func circleTextLong() async {
		await assertViewSnapshot(of: CircleText(text: "WWWW", color: .cyan, circleSize: 80), width: 100, named: "circleTextLong")
	}

	@Test("CircleText default size")
	func circleTextDefault() async {
		await assertViewSnapshot(of: CircleText(text: "AB", color: Color(uiColor: .systemGreen)), width: 60, transparent: true, named: "circleTextDefault", forDocs: true)
	}
}

// MARK: - AckErrors Snapshot Tests

@Suite("AckErrors Snapshots")
struct AckErrorsSnapshotTests {

	@Test("AckErrors view")
	func ackErrors() async {
		await assertViewSnapshot(of: AckErrors(), width: 350, named: "ackErrors", forDocs: true)
	}
}

// MARK: - LockLegend Snapshot Tests

@Suite("LockLegend Snapshots")
struct LockLegendSnapshotTests {

	@Test("LockLegend view")
	func lockLegend() async {
		await assertViewSnapshot(of: LockLegend(), width: 350, named: "lockLegend", forDocs: true)
	}
}

// MARK: - IAQScale Snapshot Tests

@Suite("IAQScale Snapshots")
struct IAQScaleSnapshotTests {

	@Test("IAQScale view")
	func iaqScale() async {
		await assertViewSnapshot(of: IAQScale(), width: 300, named: "iaqScale", forDocs: true)
	}
}

// MARK: - AQIScale Snapshot Tests

@Suite("AQIScale Snapshots")
struct AQIScaleSnapshotTests {

	@Test("AQIScale view")
	func aqiScale() async {
		await assertViewSnapshot(of: AQIScale(), width: 300, named: "aqiScale", forDocs: true)
	}
}

// MARK: - Index tile Snapshot Tests

@Suite("Index tile Snapshots")
struct IndexTileSnapshotTests {

	@Test("AQI, IAQ and VOC tiles")
	func indexTiles() async {
		let telemetry = TelemetrySnapshot(time: Date(timeIntervalSince1970: 1_800_000_000), iaq: 42, co2: 850, aqi: 57, vocIndex: 112)
		let grid = LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)) {
			TelemetryCompactTile(metric: .aqi, telemetry: telemetry)
			TelemetryCompactTile(metric: .iaq, telemetry: telemetry)
			TelemetryCompactTile(metric: .voc, telemetry: telemetry)
			TelemetryCompactTile(metric: .co2, telemetry: telemetry)
			IndexCompactWidget(systemImage: "aqi.high", title: "AQI", value: 135, gradient: Aqi.gradient, category: Aqi.getAqi(for: 135).description, color: Aqi.getAqi(for: 135).color)
			IndexCompactWidget(systemImage: "aqi.medium", title: "VOC", value: 340, gradient: VocLevel.gradient, category: VocLevel.level(for: 340).description, color: VocLevel.level(for: 340).color)
		}
		.padding()
		await assertViewSnapshot(of: grid, width: 360, named: "indexTiles")
	}
}

// MARK: - AirQualityIndex Snapshot Tests

@Suite("AirQualityIndex Snapshots")
struct AirQualityIndexSnapshotTests {

	private var aqiGrid: some View {
		VStack(spacing: 8) {
			Text(".pill").font(.title2)
			HStack {
				AirQualityIndex(aqi: 6)
				AirQualityIndex(aqi: 51)
			}
			HStack {
				AirQualityIndex(aqi: 101)
				AirQualityIndex(aqi: 151)
			}
			HStack {
				AirQualityIndex(aqi: 201)
				AirQualityIndex(aqi: 351)
			}
			Text(".dot").font(.title2)
			HStack {
				AirQualityIndex(aqi: 6, displayMode: .dot)
				AirQualityIndex(aqi: 51, displayMode: .dot)
				AirQualityIndex(aqi: 101, displayMode: .dot)
				AirQualityIndex(aqi: 201, displayMode: .dot)
				AirQualityIndex(aqi: 350, displayMode: .dot)
				AirQualityIndex(aqi: 351, displayMode: .dot)
			}
			Text(".text").font(.title2)
			HStack {
				AirQualityIndex(aqi: 6, displayMode: .text)
				AirQualityIndex(aqi: 51, displayMode: .text)
				AirQualityIndex(aqi: 101, displayMode: .text)
			}
			HStack {
				AirQualityIndex(aqi: 201, displayMode: .text)
				AirQualityIndex(aqi: 350, displayMode: .text)
			}
			Text(".gauge").font(.title2)
			HStack(alignment: .top) {
				AirQualityIndex(aqi: 6, displayMode: .gauge)
				AirQualityIndex(aqi: 51, displayMode: .gauge)
				AirQualityIndex(aqi: 101, displayMode: .gauge)
				AirQualityIndex(aqi: 151, displayMode: .gauge)
			}
			HStack(alignment: .top) {
				AirQualityIndex(aqi: 201, displayMode: .gauge)
				AirQualityIndex(aqi: 251, displayMode: .gauge)
				AirQualityIndex(aqi: 301, displayMode: .gauge)
				AirQualityIndex(aqi: 351, displayMode: .gauge)
			}
			HStack(alignment: .top) {
				AirQualityIndex(aqi: 401, displayMode: .gauge)
				AirQualityIndex(aqi: 500, displayMode: .gauge)
			}
			Text(".gradient").font(.title2)
			AirQualityIndex(aqi: 6, displayMode: .gradient)
			AirQualityIndex(aqi: 51, displayMode: .gradient)
			AirQualityIndex(aqi: 101, displayMode: .gradient)
			AirQualityIndex(aqi: 201, displayMode: .gradient)
			AirQualityIndex(aqi: 351, displayMode: .gradient)
			AirQualityIndex(aqi: 401, displayMode: .gradient)
			AirQualityIndex(aqi: 500, displayMode: .gradient)
		}
		.padding()
	}

	@Test("AQI — All Display Modes (Light)")
	func aqiAllModesLight() async {
		await assertViewSnapshot(
			of: aqiGrid,
			width: 350,
			height: 820,
			colorScheme: .light,
			named: "aqi_all_modes_light", forDocs: true
		)
	}

	@Test("AQI — All Display Modes (Dark)")
	func aqiAllModesDark() async {
		await assertViewSnapshot(
			of: aqiGrid,
			width: 350,
			height: 820,
			colorScheme: .dark,
			named: "aqi_all_modes_dark", forDocs: true
		)
	}
}

// MARK: - LoRaSignalStrengthIndicator Snapshot Tests

@Suite("LoRaSignalStrength Snapshots")
struct LoRaSignalStrengthSnapshotTests {

	@Test("LoRa signal none")
	func signalNone() async {
		await assertViewSnapshot(of: LoRaSignalStrengthIndicator(signalStrength: .none), width: 50, transparent: true, named: "signalNone")
	}

	@Test("LoRa signal bad")
	func signalBad() async {
		await assertViewSnapshot(of: LoRaSignalStrengthIndicator(signalStrength: .bad), width: 50, transparent: true, named: "signalBad")
	}

	@Test("LoRa signal good")
	func signalGood() async {
		await assertViewSnapshot(of: LoRaSignalStrengthIndicator(signalStrength: .good), width: 50, transparent: true, named: "signalGood")
	}
}

// MARK: - MQTTIcon Snapshot Tests

@Suite("MQTTIcon Snapshots")
struct MQTTIconSnapshotTests {

	@Test("MQTT connected")
	func mqttConnected() async {
		let view = Image(systemName: "arrow.up.arrow.down.circle.fill")
			.foregroundColor(Color(uiColor: .systemGreen))
			.symbolRenderingMode(.hierarchical)
			.font(.title)
			.padding(2)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "mqttConnected", forDocs: true)
	}

	@Test("MQTT disconnected")
	func mqttDisconnected() async {
		let view = Image(systemName: "arrow.up.arrow.down.circle.fill")
			.foregroundColor(Color(uiColor: .systemGray))
			.symbolRenderingMode(.hierarchical)
			.font(.title)
			.padding(2)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "mqttDisconnected", forDocs: true)
	}

	@Test("MQTT uplink only")
	func mqttUplinkOnly() async {
		let view = Image(systemName: "arrow.up.circle.fill")
			.foregroundColor(Color(uiColor: .systemGreen))
			.symbolRenderingMode(.hierarchical)
			.font(.title)
			.padding(2)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "mqttUplinkOnly", forDocs: true)
	}
}

// MARK: - Compact Widget Snapshot Tests

@Suite("CompactWidget Snapshots")
struct CompactWidgetSnapshotTests {

	@Test("Humidity with dew point")
	func humidityWithDew() async {
		await assertViewSnapshot(of: HumidityCompactWidget(humidity: 65, dewPoint: "18°"), width: 180, height: 180, named: "humidityWithDew", forDocs: true)
	}

	@Test("Humidity without dew point")
	func humidityNoDew() async {
		await assertViewSnapshot(of: HumidityCompactWidget(humidity: 42, dewPoint: nil), width: 180, height: 180, named: "humidityNoDew", forDocs: true)
	}

	@Test("Pressure low")
	func pressureLow() async {
		await assertViewSnapshot(of: PressureCompactWidget(pressure: "1004.76", unit: "hPA", low: true), width: 180, height: 180, named: "pressureLow", forDocs: true)
	}

	@Test("Pressure high")
	func pressureHigh() async {
		await assertViewSnapshot(of: PressureCompactWidget(pressure: "1024.50", unit: "hPA", low: false), width: 180, height: 180, named: "pressureHigh", forDocs: true)
	}

	@Test("Wind full")
	func windFull() async {
		await assertViewSnapshot(of: WindCompactWidget(speed: "12 mph", gust: "15 mph", direction: "SW"), width: 180, height: 180, named: "windFull", forDocs: true)
	}

	@Test("Wind minimal")
	func windMinimal() async {
		await assertViewSnapshot(of: WindCompactWidget(speed: "8 mph", gust: nil, direction: nil), width: 180, height: 180, named: "windMinimal", forDocs: true)
	}

	@Test("Radiation")
	func radiation() async {
		await assertViewSnapshot(of: RadiationCompactWidget(radiation: "15", unit: "µR/hr"), width: 180, height: 180, named: "radiation", forDocs: true)
	}
}

// MARK: - SecurityVersionNag Snapshot Tests

@Suite("SecurityVersionNag Snapshots")
struct SecurityVersionNagSnapshotTests {

	@Test("SecurityVersionNag view")
	func securityVersionNag() async {
		await assertViewSnapshot(of: SecurityVersionNag(minimumSecureVersion: "2.5.6", version: "2.4.0"), width: 390, height: 500, named: "securityVersionNag", forDocs: true)
	}
}

// MARK: - DistanceText Snapshot Tests

@Suite("DistanceText Snapshots")
struct DistanceTextSnapshotTests {

	@Test("Short distance")
	func shortDistance() async {
		await assertViewSnapshot(of: DistanceText(meters: 100), width: 200, named: "shortDistance")
	}

	@Test("Long distance")
	func longDistance() async {
		await assertViewSnapshot(of: DistanceText(meters: 100000), width: 200, named: "longDistance")
	}
}

// MARK: - BatteryCompact Snapshot Tests

@Suite("BatteryCompact Snapshots")
struct BatteryCompactSnapshotTests {

	@Test("Battery full")
	func batteryFull() async {
		let view = Image(systemName: "battery.75")
			.font(.title)
			.foregroundColor(Color(uiColor: .systemGreen))
			.symbolRenderingMode(.multicolor)
			.padding(4)
		await assertViewSnapshot(of: view, width: 60, transparent: true, named: "batteryFull", forDocs: true)
	}

	@Test("Battery low")
	func batteryLow() async {
		let view = Image(systemName: "battery.25")
			.font(.title)
			.foregroundColor(Color(uiColor: .systemOrange))
			.symbolRenderingMode(.multicolor)
			.padding(4)
		await assertViewSnapshot(of: view, width: 60, transparent: true, named: "batteryLow", forDocs: true)
	}

	@Test("Battery charging")
	func batteryCharging() async {
		let view = Image(systemName: "battery.100.bolt")
			.font(.title)
			.foregroundColor(Color(uiColor: .systemGreen))
			.symbolRenderingMode(.multicolor)
			.padding(4)
		await assertViewSnapshot(of: view, width: 60, transparent: true, named: "batteryCharging", forDocs: true)
	}

	@Test("Battery plugged in")
	func batteryPluggedIn() async {
		let view = Image(systemName: "powerplug")
			.font(.title)
			.foregroundColor(Color(uiColor: .systemBlue))
			.symbolRenderingMode(.multicolor)
			.padding(4)
		await assertViewSnapshot(of: view, width: 60, transparent: true, named: "batteryPluggedIn", forDocs: true)
	}

	@Test("Battery nil")
	func batteryNil() async {
		let view = Image(systemName: "battery.0")
			.font(.title)
			.foregroundColor(.gray)
			.symbolRenderingMode(.multicolor)
			.padding(4)
		await assertViewSnapshot(of: view, width: 60, transparent: true, named: "batteryNil", forDocs: true)
	}
}

// MARK: - CircularProgressView Snapshot Tests

@Suite("CircularProgressView Snapshots")
struct CircularProgressViewSnapshotTests {

	@Test("Progress 0%")
	func progressZero() async {
		await assertViewSnapshot(of: CircularProgressView(progress: 0.0, size: 100), width: 140, height: 140, transparent: true, named: "progressZero", forDocs: true)
	}

	@Test("Progress 50%")
	func progressHalf() async {
		await assertViewSnapshot(of: CircularProgressView(progress: 0.5, size: 100), width: 140, height: 140, transparent: true, named: "progressHalf", forDocs: true)
	}

	@Test("Progress 100%")
	func progressComplete() async {
		await assertViewSnapshot(of: CircularProgressView(progress: 1.0, size: 100), width: 140, height: 140, transparent: true, named: "progressComplete", forDocs: true)
	}

	@Test("Progress error")
	func progressError() async {
		await assertViewSnapshot(of: CircularProgressView(progress: 0.3, isError: true, size: 100), width: 140, height: 140, transparent: true, named: "progressError", forDocs: true)
	}
}

// MARK: - LoRaSignalStrengthMeter Snapshot Tests

@Suite("LoRaSignalStrengthMeter Snapshots")
struct LoRaSignalStrengthMeterSnapshotTests {

	// MARK: Compact gauge — all signal levels

	@Test("Compact — All Levels")
	func compactAllLevels() async {
		await assertViewSnapshot(
			of: VStack(spacing: 12) {
				LoRaSignalStrengthMeter(snr: -10, rssi: -100, preset: .longFast, compact: true)
				LoRaSignalStrengthMeter(snr: -9.5, rssi: -119, preset: .longFast, compact: true)
				LoRaSignalStrengthMeter(snr: -12.75, rssi: -139, preset: .longFast, compact: true)
				LoRaSignalStrengthMeter(snr: -26.0, rssi: -128, preset: .longFast, compact: true)
			}
			.padding(),
			width: 400,
			height: 220,
			transparent: true,
			named: "signalMeter_compact_all", forDocs: true
		)
	}

	// MARK: Non-compact (bars + text) — all signal levels grid

	@Test("Non-compact — All Levels Grid")
	func nonCompactAllLevels() async {
		await assertViewSnapshot(
			of: VStack(spacing: 8) {
				// Row 1 — Good
				HStack {
					LoRaSignalStrengthMeter(snr: -1, rssi: -114, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -5, rssi: -100, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -10, rssi: -100, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -17, rssi: -114, preset: .longFast, compact: false)
				}
				// Row 2 — Fair
				HStack {
					LoRaSignalStrengthMeter(snr: -9.5, rssi: -119, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -15.0, rssi: -115, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -17.5, rssi: -100, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -22.5, rssi: -100, preset: .longFast, compact: false)
				}
				// Row 3 — Bad
				HStack {
					LoRaSignalStrengthMeter(snr: -11.25, rssi: -120, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -12.75, rssi: -139, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -20.25, rssi: -128, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -30, rssi: -120, preset: .longFast, compact: false)
				}
				// Row 4 — Bad/None boundary
				HStack {
					LoRaSignalStrengthMeter(snr: -15, rssi: -124, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -17.25, rssi: -126, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -19.5, rssi: -128, preset: .longFast, compact: false)
					LoRaSignalStrengthMeter(snr: -20, rssi: -150, preset: .longFast, compact: false)
				}
				// Row 5 — None
				HStack {
					LoRaSignalStrengthMeter(snr: -26.0, rssi: -129, preset: .longFast, compact: false)
				}
			}
			.padding(),
			width: 400,
			height: 520,
			transparent: true,
			named: "signalMeter_full_all", forDocs: true
		)
	}

	// MARK: Compact node list style (SignalStrengthIndicator) — all levels

}

// MARK: - RadarSweepView Snapshot Tests

@Suite("RadarSweepView Snapshots")
struct RadarSweepViewSnapshotTests {

	@Test("Radar sweep active")
	func radarActive() async {
		await assertViewSnapshot(of: RadarSweepView(isActive: true), width: 200, height: 200, named: "radarActive", forDocs: true)
	}

	@Test("Radar sweep inactive")
	func radarInactive() async {
		await assertViewSnapshot(of: RadarSweepView(isActive: false), width: 200, height: 200, named: "radarInactive")
	}
}

// MARK: - DiscoveryMapView Snapshot Tests

@Suite("DiscoveryMapView Snapshots")
struct DiscoveryMapViewSnapshotTests {

	@Test("Map with mock nodes")
	func mapWithNodes() async {
		let directNode = DiscoveredNodeEntity()
		directNode.nodeNum = 1
		directNode.shortName = "N1"
		directNode.neighborType = "direct"
		directNode.latitude = 37.7750
		directNode.longitude = -122.4194

		let meshNode = DiscoveredNodeEntity()
		meshNode.nodeNum = 2
		meshNode.shortName = "N2"
		meshNode.neighborType = "mesh"
		meshNode.latitude = 37.7800
		meshNode.longitude = -122.4100

		await assertViewSnapshot(
			of: DiscoveryMapView(
				discoveredNodes: [directNode, meshNode],
				userLatitude: 37.7749,
				userLongitude: -122.4194,
				isScanning: false
			),
			width: 375,
			height: 300,
			named: "mapWithNodes"
		)
	}

	@Test("Empty map")
	func emptyMap() async {
		await assertViewSnapshot(
			of: DiscoveryMapView(
				discoveredNodes: [],
				userLatitude: 37.7749,
				userLongitude: -122.4194,
				isScanning: false
			),
			width: 375,
			height: 300,
			named: "emptyMap"
		)
	}
}

// MARK: - DiscoverySummaryView Snapshot Tests

@Suite("DiscoverySummaryView Snapshots")
struct DiscoverySummaryViewSnapshotTests {

	@Test("Summary with two presets")
	func summaryTwoPresets() async {
		let session = DiscoverySessionEntity()
		session.presetsScanned = "LongFast,ShortFast"
		session.totalUniqueNodes = 8
		session.totalTextMessages = 12
		session.totalSensorPackets = 5
		session.completionStatus = "complete"

		let preset1 = DiscoveryPresetResultEntity()
		preset1.presetName = "LongFast"
		preset1.uniqueNodesFound = 5
		preset1.directNeighborCount = 3
		preset1.meshNeighborCount = 2
		preset1.messageCount = 8
		preset1.sensorPacketCount = 3
		preset1.averageChannelUtilization = 12.5
		preset1.session = session

		let preset2 = DiscoveryPresetResultEntity()
		preset2.presetName = "ShortFast"
		preset2.uniqueNodesFound = 6
		preset2.directNeighborCount = 4
		preset2.meshNeighborCount = 2
		preset2.messageCount = 4
		preset2.sensorPacketCount = 2
		preset2.averageChannelUtilization = 8.2
		preset2.session = session

		session.presetResults = [preset1, preset2]

		await assertViewSnapshot(
			of: NavigationStack { DiscoverySummaryView(session: session) },
			width: 375,
			height: 800,
			named: "summaryTwoPresets", forDocs: true
		)
	}
}

// MARK: - DiscoveryHistoryView Snapshot Tests

@Suite("DiscoveryHistoryView Snapshots")
struct DiscoveryHistoryViewSnapshotTests {

	@Test("History view renders")
	func historyViewRenders() async {
		// DiscoveryHistoryView uses @Query so we can only test it renders without crash
		// in a minimal context. Full snapshot with data requires a ModelContainer.
		await assertViewSnapshot(
			of: NavigationStack { DiscoveryHistoryView() },
			width: 375,
			height: 400,
			named: "historyEmpty"
		)
	}
}

// MARK: - NodeListItemCompact Snapshot Tests

@Suite("NodeListItemCompact Snapshots")
@MainActor
struct NodeListItemCompactSnapshotTests {

	// MARK: Helpers

	private func makeNode(
		longName: String,
		shortName: String,
		num: Int64 = 0,
		hopsAway: Int32 = 0,
		snr: Float = 0,
		rssi: Int32 = 0,
		batteryLevel: Int32? = nil,
		latitudeI: Int32? = nil,
		longitudeI: Int32? = nil,
		viaMqtt: Bool = false,
		favorite: Bool = false,
		unmessagable: Bool = false,
		pkiEncrypted: Bool = false,
		keyMatch: Bool = true,
		role: Int32 = 0,
		lastHeard: Date? = nil,
		channelIndex: Int32? = nil
	) -> NodeInfoEntity {
		let node = NodeInfoEntity()
		node.num = num
		let user = UserEntity()
		user.longName = longName
		user.shortName = shortName
		user.unmessagable = unmessagable
		user.pkiEncrypted = pkiEncrypted
		user.keyMatch = keyMatch
		user.role = role
		node.user = user
		node.hopsAway = hopsAway
		node.snr = snr
		node.rssi = rssi
		node.viaMqtt = viaMqtt
		node.favorite = favorite
		node.lastHeard = lastHeard
		if let battery = batteryLevel {
			let telemetry = TelemetryEntity()
			telemetry.batteryLevel = battery
			telemetry.distance = 100
			telemetry.time = Date()
			telemetry.nodeNum = num
			sharedModelContainer.mainContext.insert(telemetry)
		}
		if let lat = latitudeI, let lon = longitudeI {
			let position = PositionEntity()
			position.latitudeI = lat
			position.longitudeI = lon
			node.positions = [position]
		}
		if let ch = channelIndex {
			node.channel = ch
		}
		sharedModelContainer.mainContext.insert(node)
		return node
	}

	// MARK: Tests

	@Test("Directly connected, online, all info")
	func directlyConnectedAllInfo() async {
		let node = makeNode(
			longName: "Hopscotch",
			shortName: "HS01",
			num: 0xE75432,
			hopsAway: 0,
			snr: 5.5,
			rssi: -54,
			batteryLevel: 85,
			latitudeI: 374206000,
			longitudeI: -1221350000,
			favorite: true,
			lastHeard: Date(timeIntervalSinceNow: -30)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: true, connectedNode: 0).padding(.horizontal, 16),
			width: 390,
			named: "compact_directConnected_allInfo", forDocs: true
		)
	}

	@Test("Multi-hop node, 7 hops away")
	func multiHopNode() async {
		let node = makeNode(
			longName: "Brad!!",
			shortName: "B",
			num: 0x3A9FD1,
			hopsAway: 7,
			batteryLevel: 99,
			lastHeard: Date(timeIntervalSinceNow: -3600)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			named: "compact_multiHop", forDocs: true
		)
	}

	@Test("MQTT node, 3 hops")
	func mqttNode() async {
		let node = makeNode(
			longName: "MQTT Matt",
			shortName: "MQTM",
			num: 0x5B2E8C,
			hopsAway: 3,
			viaMqtt: true,
			role: 3,
			lastHeard: Date(timeIntervalSinceNow: -98200)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			named: "compact_mqtt", forDocs: true
		)
	}

	@Test("Long name, stale node")
	func longNameStale() async {
		let node = makeNode(
			longName: "Sneaky Little Roof Node 03",
			shortName: "SLN",
			num: 0x5A11_0001,
			hopsAway: 1,
			batteryLevel: 99,
			favorite: true,
			lastHeard: Date(timeIntervalSinceNow: -300600)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			named: "compact_longName_stale"
		)
	}

	@Test("PKI encrypted, key mismatch")
	func pkiKeyMismatch() async {
		let node = makeNode(
			longName: "Spy Node",
			shortName: "SPY",
			num: 0xC84A1F,
			pkiEncrypted: true,
			keyMatch: false,
			lastHeard: Date(timeIntervalSinceNow: -60)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			named: "compact_pkiMismatch", forDocs: true
		)
	}

	@Test("Unknown node, no user")
	func unknownNode() async {
		let node = NodeInfoEntity()
		node.hopsAway = 2
		node.lastHeard = Date(timeIntervalSinceNow: -120)
		sharedModelContainer.mainContext.insert(node)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			named: "compact_unknownNode"
		)
	}

	@Test("Plugged in (battery > 100)")
	func pluggedIn() async {
		let node = makeNode(
			longName: "Power Station",
			shortName: "PWR",
			num: 0x5A11_0002,
			hopsAway: 0,
			batteryLevel: 101,
			lastHeard: Date(timeIntervalSinceNow: -5)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: true, connectedNode: 0).padding(.horizontal, 16),
			width: 390,
			named: "compact_pluggedIn"
		)
	}

	@Test("With position, 1 hop")
	func withPosition() async {
		let node = makeNode(
			longName: "Trail Node",
			shortName: "TRL",
			num: 0x27B06E,
			hopsAway: 1,
			snr: 3.25,
			rssi: -80,
			latitudeI: 374206000,
			longitudeI: -1221350000,
			lastHeard: Date(timeIntervalSinceNow: -200)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: false, connectedNode: 0).padding(.horizontal, 16),
			width: 390,
			named: "compact_withPosition", forDocs: true
		)
	}

	// MARK: Dark mode variants

	@Test("Directly connected, online, all info — dark")
	func directlyConnectedAllInfoDark() async {
		let node = makeNode(
			longName: "Hopscotch",
			shortName: "HS01",
			num: 0xE75432,
			hopsAway: 0,
			snr: 5.5,
			rssi: -54,
			batteryLevel: 85,
			latitudeI: 374206000,
			longitudeI: -1221350000,
			favorite: true,
			lastHeard: Date(timeIntervalSinceNow: -30)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: true, connectedNode: 0).padding(.horizontal, 16),
			width: 390,
			colorScheme: .dark,
			named: "compact_directConnected_allInfo_dark", forDocs: true
		)
	}

	@Test("Multi-hop node, 7 hops away — dark")
	func multiHopNodeDark() async {
		let node = makeNode(
			longName: "Brad!!",
			shortName: "B",
			num: 0x3A9FD1,
			hopsAway: 7,
			batteryLevel: 99,
			lastHeard: Date(timeIntervalSinceNow: -3600)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			colorScheme: .dark,
			named: "compact_multiHop_dark", forDocs: true
		)
	}

	@Test("MQTT node, 3 hops — dark")
	func mqttNodeDark() async {
		let node = makeNode(
			longName: "MQTT Matt",
			shortName: "MQTM",
			num: 0x5B2E8C,
			hopsAway: 3,
			viaMqtt: true,
			role: 3,
			lastHeard: Date(timeIntervalSinceNow: -98200)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			colorScheme: .dark,
			named: "compact_mqtt_dark", forDocs: true
		)
	}

	@Test("PKI encrypted, key mismatch — dark")
	func pkiKeyMismatchDark() async {
		let node = makeNode(
			longName: "Spy Node",
			shortName: "SPY",
			num: 0xC84A1F,
			pkiEncrypted: true,
			keyMatch: false,
			lastHeard: Date(timeIntervalSinceNow: -60)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			colorScheme: .dark,
			named: "compact_pkiMismatch_dark", forDocs: true
		)
	}

	@Test("With position, 1 hop — dark")
	func withPositionDark() async {
		let node = makeNode(
			longName: "Trail Node",
			shortName: "TRL",
			num: 0x27B06E,
			hopsAway: 1,
			snr: 3.25,
			rssi: -80,
			latitudeI: 374206000,
			longitudeI: -1221350000,
			lastHeard: Date(timeIntervalSinceNow: -200)
		)
		await assertViewSnapshot(
			of: NodeListItemCompact(node: node, isDirectlyConnected: false, connectedNode: 0).padding(.horizontal, 16),
			width: 390,
			colorScheme: .dark,
			named: "compact_withPosition_dark", forDocs: true
		)
	}
}

// MARK: - NodeListItem Snapshot Tests

@Suite("NodeListItem Snapshots")
@MainActor
struct NodeListItemSnapshotTests {

	// MARK: Helpers

	private func makeNode(
		longName: String,
		shortName: String,
		num: Int64 = 0,
		hopsAway: Int32 = 0,
		snr: Float = 0,
		rssi: Int32 = 0,
		batteryLevel: Int32? = nil,
		latitudeI: Int32? = nil,
		longitudeI: Int32? = nil,
		viaMqtt: Bool = false,
		favorite: Bool = false,
		pkiEncrypted: Bool = false,
		keyMatch: Bool = true,
		role: Int32 = 0,
		lastHeard: Date? = nil
	) -> NodeInfoEntity {
		let node = NodeInfoEntity()
		node.num = num
		let user = UserEntity()
		user.longName = longName
		user.shortName = shortName
		user.pkiEncrypted = pkiEncrypted
		user.keyMatch = keyMatch
		user.role = role
		node.user = user
		node.hopsAway = hopsAway
		node.snr = snr
		node.rssi = rssi
		node.viaMqtt = viaMqtt
		node.favorite = favorite
		node.lastHeard = lastHeard
		if let battery = batteryLevel {
			let telemetry = TelemetryEntity()
			telemetry.batteryLevel = battery
			telemetry.distance = 100
			telemetry.time = Date()
			telemetry.nodeNum = num
			sharedModelContainer.mainContext.insert(telemetry)
		}
		if let lat = latitudeI, let lon = longitudeI {
			let position = PositionEntity()
			position.latitudeI = lat
			position.longitudeI = lon
			node.positions = [position]
		}
		sharedModelContainer.mainContext.insert(node)
		return node
	}

	// MARK: Tests — light

	@Test("Directly connected, online, all info")
	func directlyConnected() async {
		let node = makeNode(
			longName: "Hopscotch",
			shortName: "HS01",
			num: 0xE75432,
			snr: 5.5,
			rssi: -54,
			batteryLevel: 85,
			latitudeI: 374206000,
			longitudeI: -1221350000,
			favorite: true,
			lastHeard: Date(timeIntervalSinceNow: -30)
		)
		await assertViewSnapshot(
			of: NodeListItem(node: node, isDirectlyConnected: true, connectedNode: 0).padding(.horizontal, 16),
			width: 390,
			named: "standard_directConnected", forDocs: true
		)
	}

	@Test("Multi-hop node, 4 hops away")
	func multiHop() async {
		let node = makeNode(
			longName: "Brad!!",
			shortName: "B",
			num: 0x3A9FD1,
			hopsAway: 4,
			batteryLevel: 62,
			lastHeard: Date(timeIntervalSinceNow: -3600)
		)
		await assertViewSnapshot(
			of: NodeListItem(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			named: "standard_multiHop", forDocs: true
		)
	}

	@Test("MQTT node, via MQTT")
	func mqttNode() async {
		let node = makeNode(
			longName: "MQTT Matt",
			shortName: "MQTM",
			num: 0x5B2E8C,
			hopsAway: 2,
			viaMqtt: true,
			role: 3,
			lastHeard: Date(timeIntervalSinceNow: -98200)
		)
		await assertViewSnapshot(
			of: NodeListItem(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			named: "standard_mqtt", forDocs: true
		)
	}

	// MARK: Dark mode variants

	@Test("Directly connected, online, all info — dark")
	func directlyConnectedDark() async {
		let node = makeNode(
			longName: "Hopscotch",
			shortName: "HS01",
			num: 0xE75432,
			snr: 5.5,
			rssi: -54,
			batteryLevel: 85,
			latitudeI: 374206000,
			longitudeI: -1221350000,
			favorite: true,
			lastHeard: Date(timeIntervalSinceNow: -30)
		)
		await assertViewSnapshot(
			of: NodeListItem(node: node, isDirectlyConnected: true, connectedNode: 0).padding(.horizontal, 16),
			width: 390,
			colorScheme: .dark,
			named: "standard_directConnected_dark", forDocs: true
		)
	}

	@Test("Multi-hop node, 4 hops away — dark")
	func multiHopDark() async {
		let node = makeNode(
			longName: "Brad!!",
			shortName: "B",
			num: 0x3A9FD1,
			hopsAway: 4,
			batteryLevel: 62,
			lastHeard: Date(timeIntervalSinceNow: -3600)
		)
		await assertViewSnapshot(
			of: NodeListItem(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			colorScheme: .dark,
			named: "standard_multiHop_dark", forDocs: true
		)
	}

	@Test("MQTT node, via MQTT — dark")
	func mqttNodeDark() async {
		let node = makeNode(
			longName: "MQTT Matt",
			shortName: "MQTM",
			num: 0x5B2E8C,
			hopsAway: 2,
			viaMqtt: true,
			role: 3,
			lastHeard: Date(timeIntervalSinceNow: -98200)
		)
		await assertViewSnapshot(
			of: NodeListItem(node: node, isDirectlyConnected: false, connectedNode: 1).padding(.horizontal, 16),
			width: 390,
			colorScheme: .dark,
			named: "standard_mqtt_dark", forDocs: true
		)
	}
}

// MARK: - DocBrowserView Snapshot Tests

@Suite("DocBrowserViewSnapshotTests")
struct DocBrowserViewSnapshotTests {

	@Test("Empty state renders without crash")
	@MainActor
	func emptyStateRenders() async {
		// DocBundle.shared will have no pages in a test target (no bundle resources).
		// This test validates the ContentUnavailableView fallback path renders correctly.
		let view = DocBrowserView()
		let image = renderImage(view, width: 390, height: 600)
		let cgImage = image.cgImage
		#expect(cgImage != nil)
		if let cg = cgImage {
			#expect(cg.width > 0)
			#expect(cg.height > 0)
		}
	}
}

// MARK: - Node Status Icon Snapshots

@Suite("NodeStatusIcon Snapshots")
struct NodeStatusIconSnapshotTests {

	@Test("Online indicator")
	@MainActor
	func nodeOnline() async {
		let view = Image(systemName: "checkmark.circle.fill")
			.foregroundColor(Color(uiColor: .systemGreen))
			.font(.title2)
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "nodeOnline", forDocs: true)
	}

	@Test("Idle / sleeping indicator")
	@MainActor
	func nodeIdle() async {
		let view = Image(systemName: "moon.circle.fill")
			.foregroundColor(Color(uiColor: .systemOrange))
			.font(.title2)
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "nodeIdle", forDocs: true)
	}

	@Test("Hops away badge — 3 hops")
	@MainActor
	func hopsAway() async {
		let view = DefaultIconCompact(systemName: "3.square")
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "hopsAway", forDocs: true)
	}

	@Test("Channel badge — channel 2")
	@MainActor
	func channelBadge() async {
		let view = DefaultIconCompact(systemName: "2.circle.fill")
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "channelBadge", forDocs: true)
	}
}

// MARK: - Channel Lock Icon Snapshots

@Suite("ChannelLockIcon Snapshots")
struct ChannelLockIconSnapshotTests {

	@Test("Lock closed — encrypted (green)")
	@MainActor
	func lockClosed() async {
		let view = Image(systemName: "lock.fill")
			.foregroundColor(Color(uiColor: .systemGreen))
			.font(.title)
			.padding(2)
		await assertViewSnapshot(of: view, width: 30, transparent: true, named: "lockClosed", forDocs: true)
	}

	@Test("Lock open — unencrypted (yellow)")
	@MainActor
	func lockOpen() async {
		let view = Image(systemName: "lock.open.fill")
			.foregroundColor(Color(uiColor: .systemYellow))
			.font(.title)
			.padding(2)
		await assertViewSnapshot(of: view, width: 30, transparent: true, named: "lockOpen", forDocs: true)
	}

	@Test("Lock open red — location exposed")
	@MainActor
	func lockOpenRed() async {
		let view = Image(systemName: "lock.open.fill")
			.foregroundColor(Color(uiColor: .systemRed))
			.font(.title)
			.padding(2)
		await assertViewSnapshot(of: view, width: 30, transparent: true, named: "lockOpenRed", forDocs: true)
	}

	@Test("Lock open MQTT — insecure with MQTT uplink")
	@MainActor
	func lockOpenMqtt() async {
		let view = Image(systemName: "lock.open.trianglebadge.exclamationmark.fill")
			.foregroundColor(Color(uiColor: .systemRed))
			.font(.title)
			.padding(2)
		await assertViewSnapshot(of: view, width: 38, transparent: true, named: "lockOpenMqtt", forDocs: true)
	}

	@Test("Key slash — PKI mismatch")
	@MainActor
	func keySlash() async {
		let view = Image(systemName: "key.slash.fill")
			.foregroundColor(Color(uiColor: .systemRed))
			.font(.title)
			.padding(2)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "keySlash", forDocs: true)
	}
}

// MARK: - Node Log Icon Snapshots

@Suite("NodeLogIconSnapshotTests")
struct NodeLogIconSnapshotTests {

	@Test("Distance & Bearing")
	@MainActor
	func logDistance() async {
		let view = Image(systemName: "location.fill")
			.foregroundColor(Color(uiColor: .systemBlue))
			.font(.title2)
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "logDistance", forDocs: true)
	}

	@Test("Device Metrics")
	@MainActor
	func logDeviceMetrics() async {
		let view = Image(systemName: "flipphone")
			.foregroundStyle(.secondary)
			.font(.title2)
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "logDeviceMetrics", forDocs: true)
	}

	@Test("Positions")
	@MainActor
	func logPositions() async {
		let view = Image(systemName: "mappin.and.ellipse")
			.foregroundStyle(.secondary)
			.font(.title2)
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "logPositions", forDocs: true)
	}

	@Test("Environment")
	@MainActor
	func logEnvironment() async {
		let view = Image(systemName: "cloud.sun.rain")
			.foregroundStyle(.secondary)
			.font(.title2)
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "logEnvironment", forDocs: true)
	}

	@Test("Detection Sensor")
	@MainActor
	func logDetectionSensor() async {
		let view = Image(systemName: "sensor")
			.foregroundStyle(.secondary)
			.font(.title2)
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "logDetectionSensor", forDocs: true)
	}

	@Test("Trace Routes")
	@MainActor
	func logTraceRoutes() async {
		let view = Image(systemName: "signpost.right.and.left")
			.foregroundStyle(.secondary)
			.font(.title2)
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "logTraceRoutes", forDocs: true)
	}
}

// MARK: - Messages Icon Snapshots

@Suite("MessagesIconSnapshotTests")
struct MessagesIconSnapshotTests {

	@Test("Favorite star")
	@MainActor
	func favorite() async {
		let view = Image(systemName: "star.fill")
			.foregroundColor(Color(uiColor: .systemYellow))
			.font(.title)
			.padding(2)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "favorite", forDocs: true)
	}

	@Test("Long press / tap")
	@MainActor
	func longPress() async {
		let view = Image(systemName: "hand.tap")
			.foregroundStyle(.secondary)
			.font(.title)
			.padding(2)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "longPress", forDocs: true)
	}
}

// MARK: - Connection Status Icon Snapshots

@Suite("ConnectionStatusIconSnapshotTests")
struct ConnectionStatusIconSnapshotTests {

	@Test("BLE connected")
	@MainActor
	func btConnected() async {
		let view = Image("custom.bluetooth")
			.foregroundColor(Color(uiColor: .systemOrange))
			.font(.title2)
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "btConnected", forDocs: true)
	}

	@Test("Reconnecting / retrying")
	@MainActor
	func btReconnecting() async {
		let view = Image(systemName: "square.stack.3d.down.forward")
			.foregroundColor(Color(uiColor: .systemOrange))
			.font(.title2)
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "btReconnecting", forDocs: true)
	}

	@Test("TCP / Wi-Fi connected")
	@MainActor
	func tcpConnected() async {
		let view = Image(systemName: "network")
			.font(.title2)
			.foregroundColor(Color(uiColor: .systemOrange))
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "tcpConnected", forDocs: true)
	}

	@Test("Serial / USB connected")
	@MainActor
	func serialConnected() async {
		let view = Image(systemName: "cable.connector.horizontal")
			.font(.title2)
			.foregroundColor(Color(uiColor: .systemOrange))
			.padding(4)
		await assertViewSnapshot(of: view, width: 44, transparent: true, named: "serialConnected", forDocs: true)
	}
}

// MARK: - Device Role Icon Snapshots

@Suite("DeviceRoleIconSnapshotTests")
struct DeviceRoleIconSnapshotTests {

	private func icon(_ systemName: String) -> some View {
		Image(systemName: systemName)
			.foregroundColor(Color(uiColor: .systemBlue))
			.font(.title2)
			.padding(4)
	}

	@Test("Client") @MainActor func roleClient() async {
		await assertViewSnapshot(of: icon("apps.iphone"), width: 44, transparent: true, named: "roleClient", forDocs: true)
	}
	@Test("Client Mute") @MainActor func roleClientMute() async {
		await assertViewSnapshot(of: icon("speaker.slash"), width: 44, transparent: true, named: "roleClientMute", forDocs: true)
	}
	@Test("Client Hidden") @MainActor func roleClientHidden() async {
		await assertViewSnapshot(of: icon("eye.slash"), width: 44, transparent: true, named: "roleClientHidden", forDocs: true)
	}
	@Test("Router") @MainActor func roleRouter() async {
		await assertViewSnapshot(of: icon("wifi.router"), width: 44, transparent: true, named: "roleRouter", forDocs: true)
	}
	@Test("Router Late") @MainActor func roleRouterLate() async {
		await assertViewSnapshot(of: icon("wifi.router"), width: 44, transparent: true, named: "roleRouterLate", forDocs: true)
	}
	@Test("Client Base") @MainActor func roleClientBase() async {
		await assertViewSnapshot(of: icon("house"), width: 44, transparent: true, named: "roleClientBase", forDocs: true)
	}
	@Test("Tracker") @MainActor func roleTracker() async {
		await assertViewSnapshot(of: icon("mappin.and.ellipse.circle"), width: 44, transparent: true, named: "roleTracker", forDocs: true)
	}
	@Test("Sensor") @MainActor func roleSensor() async {
		await assertViewSnapshot(of: icon("sensor"), width: 44, transparent: true, named: "roleSensor", forDocs: true)
	}
	@Test("TAK") @MainActor func roleTak() async {
		await assertViewSnapshot(of: icon("shield.checkered"), width: 44, transparent: true, named: "roleTak", forDocs: true)
	}
	@Test("TAK Tracker") @MainActor func roleTakTracker() async {
		await assertViewSnapshot(of: icon("dog"), width: 44, transparent: true, named: "roleTakTracker", forDocs: true)
	}
	@Test("Lost and Found") @MainActor func roleLostAndFound() async {
		await assertViewSnapshot(of: icon("map"), width: 44, transparent: true, named: "roleLostAndFound", forDocs: true)
	}
}

// MARK: - ChannelForm Snapshot Tests

@Suite("ChannelForm Snapshots")
struct ChannelFormSnapshotTests {

	@Test("Primary channel with 256-bit key")
	@MainActor
	func channelFormPrimary() async {
		let view = ChannelForm(
			channelIndex: .constant(0),
			channelName: .constant("LongFast"),
			channelKeySize: .constant(32),
			channelKey: .constant("AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="),
			channelRole: .constant(1),
			uplink: .constant(false),
			downlink: .constant(false),
			positionPrecision: .constant(14),
			preciseLocation: .constant(false),
			positionsEnabled: .constant(true),
			hasChanges: .constant(false),
			hasValidKey: .constant(true),
			supportedVersion: .constant(true)
		)
		await assertViewSnapshot(of: view, width: 390, height: 700, named: "channelForm_primary", forDocs: true)
	}
}

// MARK: - AboutMeshtastic Snapshot Tests

@Suite("AboutMeshtastic Snapshots")
struct AboutMeshtasticSnapshotTests {

	@Test("About page")
	@MainActor
	func aboutPage() async {
		let view = NavigationView {
			AboutMeshtastic()
		}
		await assertViewSnapshot(of: view, width: 390, height: 700, named: "aboutMeshtastic")
	}
}

// MARK: - NodeDetail Snapshot Tests

@Suite("NodeDetail Snapshots")
struct NodeDetailSnapshotTests {

	@Test("Node detail with environment metrics")
	@MainActor
	func nodeDetailWithEnvironment() async {
		let container = try! ModelContainer(
			for: Schema(MeshtasticSchema.allModels),
			configurations: ModelConfiguration(isStoredInMemoryOnly: true)
		)
		let context = container.mainContext

		let node = NodeInfoEntity()
		node.num = 0xE75432
		node.lastHeard = Date(timeIntervalSinceNow: -120)
		node.firstHeard = Date(timeIntervalSinceNow: -86400)
		node.snr = 5.5
		node.rssi = -54
		node.hopsAway = 0
		node.favorite = true

		let user = UserEntity()
		user.num = node.num
		user.longName = "Hopscotch Base"
		user.shortName = "HB"
		user.role = 0 // Client
		user.pkiEncrypted = true
		user.keyMatch = true
		user.unmessagable = false
		user.hwModel = "HELTEC_V3"
		user.hwModelId = 43
		node.user = user

		// Insert a DeviceHardwareEntity so NodeInfoItem shows "Supported Hardware"
		let hw = DeviceHardwareEntity()
		hw.hwModel = 43
		hw.displayName = "Heltec V3"
		hw.hwModelSlug = "heltecV3"
		hw.activelySupported = true
		hw.supportLevel = 1 // flagship
		context.insert(hw)

		// Position (needed for environment section rendering)
		let position = PositionEntity()
		position.latitudeI = 374206000
		position.longitudeI = -1221350000
		node.positions = [position]

		// Device metrics telemetry (metricsType 0)
		let deviceTelemetry = TelemetryEntity()
		deviceTelemetry.metricsType = 0
		deviceTelemetry.batteryLevel = 85
		deviceTelemetry.voltage = 4.05
		deviceTelemetry.uptimeSeconds = 172800 // 2 days
		deviceTelemetry.channelUtilization = 12.5
		deviceTelemetry.airUtilTx = 3.2

		// Environment telemetry (metricsType 1)
		let envTelemetry = TelemetryEntity()
		envTelemetry.metricsType = 1
		envTelemetry.temperature = 22.5
		envTelemetry.relativeHumidity = 55.0
		envTelemetry.barometricPressure = 1013.25

		deviceTelemetry.nodeNum = node.num
		envTelemetry.nodeNum = node.num
		context.insert(deviceTelemetry)
		context.insert(envTelemetry)
		context.insert(node)

		let view = NodeDetail(node: node, nodeNum: node.num)
			.environmentObject(AccessoryManager.shared)
			.environmentObject(MeshtasticAPI.shared)
			.environmentObject(Router())
			.modelContainer(container)

		await assertViewSnapshot(of: view, width: 390, height: 1800, named: "nodeDetail", forDocs: true)
	}
}

// MARK: - MQTTConfig Snapshot Tests

@Suite("MQTTConfig Snapshots")
struct MQTTConfigSnapshotTests {

	/// Each test passes its own `num`: `num` is unique, and a second node with the same
	/// number left unsaved edits behind that crashed a later suite's save.
	@MainActor
	private func makeNode(num: Int64) throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = num
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot MQTT Node"
		user.shortName = "SMQT"
		context.insert(user)
		node.user = user
		let mqtt = MQTTConfigEntity()
		mqtt.enabled = true
		mqtt.proxyToClientEnabled = true
		mqtt.address = "mqtt.meshtastic.org"
		mqtt.username = "meshdev"
		mqtt.password = "large4cats"
		mqtt.root = "msh/US"
		mqtt.encryptionEnabled = true
		mqtt.tlsEnabled = true
		mqtt.mapReportingEnabled = true
		mqtt.mapReportingShouldReportLocation = true
		mqtt.mapPublishIntervalSecs = 3600
		mqtt.mapPositionPrecision = 14
		context.insert(mqtt)
		node.mqttConfig = mqtt
		try context.save()
		return node
	}

	@Test("MQTT form, public server with map reporting consented")
	@MainActor
	func mqttForm() async throws {
		let node = try makeNode(num: 0xC0FF_EE0E)
		node.mqttConfig?.root = "msh/US/bayarea"
		let lora = LoRaConfigEntity()
		lora.regionCode = 1
		sharedModelContainer.mainContext.insert(lora)
		node.loRaConfig = lora
		try sharedModelContainer.mainContext.save()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		// Render the custom-root warning on affected radio firmware.
		let firmwareVersion = UserDefaults.firmwareVersion
		UserDefaults.firmwareVersion = "2.7.26"
		defer { UserDefaults.firmwareVersion = firmwareVersion }
		// Consent is the app's own record; the form reads it on load.
		let consent = UserDefaults.mapReportingOptIn
		UserDefaults.mapReportingOptIn = true
		defer { UserDefaults.mapReportingOptIn = consent }
		let view = NavigationView {
			MQTTConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 2200, named: "mqttConfigForm")
	}

	@Test("MQTT settings form")
	@MainActor
	func mqttSettingsForm() async {
		let view = NavigationView {
			MQTTConfig(node: nil)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(PersistenceController.preview.container)
		}
		// Tall enough to show the Find Topics button the guide describes.
		await assertViewSnapshot(of: view, width: 390, height: 1040, named: "mqttConfig", forDocs: true)
	}

	@Test("Topic finder sheet, finished sample")
	@MainActor
	func topicFinderSheet() async throws {
		let node = try makeNode(num: 0xC0FF_EE0D)
		let lora = LoRaConfigEntity()
		lora.regionCode = 1
		sharedModelContainer.mainContext.insert(lora)
		node.loRaConfig = lora
		try sharedModelContainer.mainContext.save()
		let mqtt = try #require(node.mqttConfig)
		let config = ModuleConfig.MQTTConfig(entity: mqtt)
		// A finished sample with two roots and one map report, driven through the handlers: no socket.
		let sampler = MqttTopicSampler()
		sampler.beginConnecting(settings: .init(config: config), regionTopic: "msh/US")
		sampler.handleConnAck(accepted: true, description: "")
		sampler.handleSubAck(granted: sampler.filters, failed: [])
		sampler.handleMessage(topic: "msh/US/WA/2/e/LongFast/!a1b2c3d4", payload: Data())
		sampler.handleMessage(topic: "msh/US/WA/seattle/2/e/LongFast/!0badf00d", payload: Data())
		var report = MapReport()
		report.latitudeI = 476_062_000
		report.longitudeI = -1_223_321_000
		report.numOnlineLocalNodes = 12
		var data = DataMessage()
		data.portnum = .mapReportApp
		data.payload = try report.serializedData()
		var envelope = ServiceEnvelope()
		envelope.gatewayID = "!0badf00d"
		envelope.channelID = "LongFast"
		var packet = MeshPacket()
		packet.payloadVariant = .decoded(data)
		envelope.packet = packet
		sampler.handleMessage(topic: "msh/US/WA/seattle/2/map/", payload: try envelope.serializedData())
		sampler.stop()
		let view = MQTTTopicFinder(config: .constant(config), node: node, autoStart: false, sampler: sampler)
			.environmentObject(AccessoryManager.shared)
			.modelContainer(sharedModelContainer)
		await assertViewSnapshot(of: view, width: 390, height: 1200, named: "mqttTopicFinder")
	}
}

// MARK: - TelemetryConfig Snapshot Tests

@Suite("BLE Signal Strength Snapshots")
struct BLESignalStrengthSnapshotTests {

	@Test("Signal strength indicators")
	@MainActor
	func signalStrengthAll() async {
		let view = HStack(spacing: 16) {
			VStack {
				SignalStrengthIndicator(signalStrength: .weak)
				Text("Weak").font(.caption)
			}
			VStack {
				SignalStrengthIndicator(signalStrength: .normal)
				Text("Normal").font(.caption)
			}
			VStack {
				SignalStrengthIndicator(signalStrength: .strong)
				Text("Strong").font(.caption)
			}
		}
		.padding()
		await assertViewSnapshot(of: view, width: 200, height: 80, named: "bleSignalStrength", forDocs: true)
	}
}

// MARK: - Bluetooth Powered Off Row Snapshot Tests

@Suite("Bluetooth Powered Off Row Snapshots")
struct BluetoothPoweredOffRowSnapshotTests {

	@Test("Available Radios row when Bluetooth is off")
	@MainActor
	func bluetoothOffRow() async {
		let view = List {
			Section {
				BluetoothPoweredOffRow()
			}
		}
		.listStyle(.insetGrouped)
		await assertViewSnapshot(of: view, width: 390, height: 160, named: "bluetoothOff", forDocs: true)
	}
}

// MARK: - MessagePreview Snapshot Tests

@Suite("MessagePreview Snapshots")
struct MessagePreviewSnapshotTests {

	@Test("Formatting toolbar buttons")
	@MainActor
	func formattingToolbar() async {
		let view = HStack(spacing: 12) {
			ForEach(MarkdownStyle.allCases, id: \.self) { style in
				Image(systemName: style.sfSymbol)
					.frame(minWidth: 44, minHeight: 36)
					.foregroundStyle(.primary)
			}
		}
		await assertViewSnapshot(of: view, width: 250, height: 44, named: "formattingToolbar")
	}

	@Test("Preview with bold text")
	@MainActor
	func boldPreview() async {
		let view = MessagePreview(text: "**hello** world")
		await assertViewSnapshot(of: view, width: 300, height: 60, named: "messagePreview_bold", forDocs: true)
	}

	@Test("Preview with mixed formatting")
	@MainActor
	func mixedPreview() async {
		let view = MessagePreview(text: "**bold** *italic* ~~strike~~ `code`")
		await assertViewSnapshot(of: view, width: 350, height: 60, named: "messagePreview_mixed", forDocs: true)
	}

	@Test("Preview hidden when no markdown")
	@MainActor
	func noMarkdownHidden() async {
		let view = MessagePreview(text: "plain text no markdown")
		await assertViewSnapshot(of: view, width: 300, height: 10, named: "messagePreview_hidden")
	}

	@Test("Full compose area with formatting")
	@MainActor
	func composeAreaWithFormatting() async {
		let markdownText = "I am markdown text, **bold** and *italic* and ~~strike~~ and `code`"
		let view = VStack(spacing: 0) {
			// Preview bubble
			MessagePreview(text: markdownText)
			// Compose field mock
			HStack(alignment: .top, spacing: 8) {
				Button {} label: {
					Image(systemName: "xmark.circle.fill")
						.font(.title2)
						.foregroundColor(Color("Colors/MeshtasticAccent"))
				}
				.buttonStyle(.plain)

				Text(markdownText)
					.font(.body)
					.padding(.horizontal, 16)
					.padding(.vertical, 10)
					.frame(maxWidth: .infinity, alignment: .leading)
					.background(
						RoundedRectangle(cornerRadius: 20)
							.strokeBorder(.tertiary, lineWidth: 1)
							.background(RoundedRectangle(cornerRadius: 20).fill(Color(.systemBackground)))
					)

				Button {} label: {
					Image(systemName: "arrow.up.circle.fill")
						.font(.title2)
						.foregroundColor(Color("Colors/MeshtasticAccent"))
				}
				.buttonStyle(.plain)
			}
			.padding(.horizontal, 8)
			// Toolbar
			HStack(spacing: 0) {
				ScrollView(.horizontal, showsIndicators: false) {
					HStack(spacing: 0) {
						ForEach(MarkdownStyle.allCases, id: \.self) { style in
							Image(systemName: style.sfSymbol)
								.frame(width: 44, height: 36)
								.foregroundColor(Color("Colors/MeshtasticPrimary"))
						}
						Image(systemName: "bell.fill")
							.frame(width: 44, height: 36)
							.foregroundColor(Color("Colors/MeshtasticPrimary"))
						Image(systemName: "mappin.and.ellipse")
							.frame(width: 44, height: 36)
							.foregroundColor(Color("Colors/MeshtasticPrimary"))
					}
				}
				Spacer()
				TextMessageSize(maxbytes: 200, totalBytes: 68, compact: true)
					.layoutPriority(1)
			}
			.padding(.vertical, 8)
			.padding(.horizontal, 12)
			.background(.ultraThinMaterial, in: Capsule())
			.padding(.horizontal, 8)
			.padding(.top, 10)
		}
		.padding(.vertical, 8)
		.background(Color(.systemBackground))
		await assertViewSnapshot(of: view, width: 360, height: 250, named: "composeArea_formatting", forDocs: true)
		await assertViewSnapshot(of: view, width: 360, height: 250, colorScheme: .dark, named: "composeArea_formatting_dark", forDocs: true)
	}
}

@Suite("MessageTextLink Snapshots")
struct MessageTextLinkSnapshotTests {
	@Test("Link styled with underline and Link color - light")
	@MainActor func linkStyledLight() async {
		let linkColor = Color("Colors/MeshtasticLink")
		var attributed = try! AttributedString(markdown: "Check out [Meshtastic](https://meshtastic.org) for details", options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
		for run in attributed.runs where run.link != nil {
			attributed[run.range].underlineStyle = .single
			attributed[run.range].foregroundColor = linkColor
		}
		let view = Text(attributed)
			.tint(linkColor)
			.padding(.vertical, 10)
			.padding(.horizontal, 8)
			.foregroundColor(Color("Colors/MeshtasticBubbleText"))
			.background(Color("Colors/MeshtasticBubble"))
			.cornerRadius(15)
			.padding()
			.background(Color(.systemBackground))
		await assertViewSnapshot(of: view, width: 350, height: 80, named: "messageText_link", forDocs: true)
	}

	@Test("Link styled with underline and Link color - dark")
	@MainActor func linkStyledDark() async {
		let linkColor = Color("Colors/MeshtasticLink")
		var attributed = try! AttributedString(markdown: "Check out [Meshtastic](https://meshtastic.org) for details", options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
		for run in attributed.runs where run.link != nil {
			attributed[run.range].underlineStyle = .single
			attributed[run.range].foregroundColor = linkColor
		}
		let view = Text(attributed)
			.tint(linkColor)
			.padding(.vertical, 10)
			.padding(.horizontal, 8)
			.foregroundColor(Color("Colors/MeshtasticBubbleText"))
			.background(Color("Colors/MeshtasticBubble"))
			.cornerRadius(15)
			.padding()
			.background(Color(.systemBackground))
		await assertViewSnapshot(of: view, width: 350, height: 80, colorScheme: .dark, named: "messageText_link_dark", forDocs: true)
	}
}

// MARK: - TAKIdentitySection Snapshot Tests
//
// Snapshot coverage for the TAK Identity section embedded at the top of
// TAKServerConfig. We synthesize a NodeInfoEntity with a populated
// TAKConfigEntity so the section renders in its enabled / ready-to-edit
// state. Full-screen TAKServerConfig snapshots are deferred — that view
// depends on TAKServerManager.shared, a live AccessoryManager, a @Query
// of ChannelEntity, and certificate state, which is more mocking than
// belongs in a docs PR.

@Suite("TAKIdentitySection Snapshots")
struct TAKIdentitySectionSnapshotTests {

	/// Synthesizes a NodeInfoEntity with a populated TAKConfigEntity so the
	/// section renders in its enabled state. Uses the shared in-memory
	/// container to avoid SwiftData context resets across tests.
	@MainActor
	private func makeTAKNode() -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xDEAD_BEEF
		context.insert(node)

		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot TAK Node"
		user.shortName = "STAK"
		context.insert(user)
		node.user = user

		let tak = TAKConfigEntity()
		tak.team = Int32(Team.cyan.rawValue)
		tak.role = Int32(MemberRole.teamMember.rawValue)
		context.insert(tak)
		node.takConfig = tak

		try? context.save()
		return node
	}

	/// Wraps TAKIdentitySection in a Form so it renders as a real Settings
	/// section. Section is not standalone — SwiftUI requires a Form/List host.
	///
	/// `TAKIdentitySection` gates `canEdit` on
	/// `accessoryManager.isConnected && node?.takConfig != nil`. The shared
	/// `AccessoryManager` starts with `isConnected == false`, which renders
	/// the entire section disabled (greyed-out pickers, no Save button), so
	/// the doc snapshot would capture the disabled state rather than the
	/// "ready to edit" state these tests exist to document. We flip the
	/// shared instance to connected for the duration of the snapshot. The
	/// flag is a `@Published Bool` on a `@MainActor` singleton — there's no
	/// network side-effect from setting it directly. We deliberately do
	/// not restore it: nothing else in this test target reads it back, and
	/// resetting via `defer` would race with SwiftUI's asynchronous render.
	@MainActor
	private func wrap(_ node: NodeInfoEntity) -> some View {
		AccessoryManager.shared.isConnected = true
		return Form {
			TAKIdentitySection(node: node)
		}
		.environmentObject(AccessoryManager.shared)
		.modelContainer(sharedModelContainer)
	}

	@Test
	@MainActor
	func takIdentitySection() async {
		let node = makeTAKNode()
		await assertViewSnapshot(
			of: wrap(node),
			width: 390,
			height: 360,
			colorScheme: .light,
			named: "takIdentitySection",
			forDocs: true
		)
	}

	@Test
	@MainActor
	func takIdentitySectionDark() async {
		let node = makeTAKNode()
		await assertViewSnapshot(
			of: wrap(node),
			width: 390,
			height: 360,
			colorScheme: .dark,
			named: "takIdentitySection_dark",
			forDocs: true
		)
	}
}

// MARK: - AppLogFilter accordion (spec 012)

@Suite("AppLogFilter Accordion")
@MainActor
struct AppLogFilterAccordionTests {

	private func filter(expanded: Bool) -> AppLogFilter {
		AppLogFilter(
			categories: .constant(Set(LogCategories.allCases.map(\.id))),
			levels: .constant(Set(LogLevels.allCases.map(\.id))),
			isPacketStreamOn: .constant(false),
			categoriesExpanded: .constant(expanded),
			levelsExpanded: .constant(expanded)
		)
	}

	// Note: the precise ≥50% on-screen footprint reduction (SC-003) is verified on-device
	// in the quickstart pass — a scrollable Form does not expose a meaningful intrinsic
	// height via sizeThatFits, so it can't be asserted reliably here. This test instead
	// proves the accordion actually changes the rendered layout (rows shown vs hidden).
	@Test("Collapsing changes the rendered layout (rows hidden)")
	func collapsingHidesRows() {
		let collapsed = renderImage(filter(expanded: false), width: 390, height: 700).pngData()
		let expanded = renderImage(filter(expanded: true), width: 390, height: 700).pngData()
		#expect(collapsed != nil && expanded != nil)
		#expect(collapsed != expanded)
	}

	@Test("Both filter states render without crashing")
	func rendersBothStates() {
		#expect(renderImage(filter(expanded: false), width: 390).cgImage != nil)
		#expect(renderImage(filter(expanded: true), width: 390).cgImage != nil)
	}

	@Test("Packet Stream on renders and differs from off (US4 placement/indication)")
	func packetStreamOnState() {
		let off = renderImage(filter(expanded: false), width: 390, height: 700).pngData()
		let on = renderImage(
			AppLogFilter(
				categories: .constant(Set(LogCategories.allCases.map(\.id))),
				levels: .constant(Set(LogLevels.allCases.map(\.id))),
				isPacketStreamOn: .constant(true),
				categoriesExpanded: .constant(false),
				levelsExpanded: .constant(false)
			),
			width: 390,
			height: 700
		).pngData()
		#expect(off != nil && on != nil)
		#expect(off != on)
	}
}

// MARK: - DeviceOnboarding Snapshot Tests
//
// Snapshots of the redesigned first-launch permission flow (#1938) for the
// Getting Started docs. Each screen is an accessible computed property on
// DeviceOnboarding; we render them at full device height so the Spacer-pinned
// Continue button lands at the bottom as it does on-device. The shared
// AccessoryManager is injected because DeviceOnboarding declares it as an
// @EnvironmentObject — it is not read during render (only in the Continue
// button actions), but its presence keeps the host stable.

@Suite("DeviceOnboarding Snapshots")
@MainActor
struct DeviceOnboardingSnapshotTests {

	private func screen<V: View>(_ view: V) -> some View {
		view.environmentObject(AccessoryManager.shared)
	}

	@Test("Welcome screen")
	func welcomeScreen() async {
		await assertViewSnapshot(of: screen(DeviceOnboarding().welcomeView), width: 390, height: 844, named: "onboarding_welcome", forDocs: true)
	}

	@Test("Welcome screen in dark mode")
	func welcomeScreenDark() async {
		await assertViewSnapshot(of: screen(DeviceOnboarding().welcomeView), width: 390, height: 844, colorScheme: .dark, named: "onboarding_welcome_dark")
	}

	// At accessibility text sizes the rows stack the symbol above the text instead of
	// squeezing the text beside it.
	@Test("Notifications screen at an accessibility text size")
	func notificationsScreenAccessibility() async {
		await assertViewSnapshot(
			of: screen(DeviceOnboarding().notificationView).environment(\.dynamicTypeSize, .accessibility3),
			width: 390, height: 1400, named: "onboarding_notifications_accessibility"
		)
	}

	@Test("Bluetooth permission screen")
	func bluetoothScreen() async {
		await assertViewSnapshot(of: screen(DeviceOnboarding().bluetoothView), width: 390, height: 844, named: "onboarding_bluetooth", forDocs: true)
	}

	@Test("Local network permission screen")
	func localNetworkScreen() async {
		await assertViewSnapshot(of: screen(DeviceOnboarding().localNetworkView), width: 390, height: 844, named: "onboarding_localNetwork", forDocs: true)
	}

	@Test("Notifications permission screen")
	func notificationsScreen() async {
		await assertViewSnapshot(of: screen(DeviceOnboarding().notificationView), width: 390, height: 844, named: "onboarding_notifications", forDocs: true)
	}

	@Test("Location permission screen")
	func locationScreen() async {
		await assertViewSnapshot(of: screen(DeviceOnboarding().locationView), width: 390, height: 844, named: "onboarding_location", forDocs: true)
	}

	@Test("Siri & Shortcuts screen")
	func siriScreen() async {
		await assertViewSnapshot(of: screen(DeviceOnboarding().siriView), width: 390, height: 844, named: "onboarding_siri", forDocs: true)
	}
}

// MARK: - PacketAuthenticity Snapshot Tests

/// Visual coverage for the Packet Authenticity policy selector, mirroring the Android
/// screenshot-test matrix in `SettingsScreenshotTests.kt` (Meshtastic-Android#6178): each policy
/// plus the states where the control is unavailable, in light and dark.
@Suite("PacketAuthenticity Snapshots")
struct PacketAuthenticitySnapshotTests {

	@MainActor
	private func section(
		_ policy: Config.SecurityConfig.PacketSignaturePolicy,
		capability: PacketAuthenticityCapability = .supported,
		isConnected: Bool = true
	) -> some View {
		Form {
			PacketAuthenticitySection(
				capability: capability,
				isConnected: isConnected,
				policy: .constant(policy)
			)
		}
	}

	@Test("Compatible (default) policy, light")
	@MainActor
	func compatibleLight() async {
		await assertViewSnapshot(of: section(.compatible), width: 390, height: 260, colorScheme: .light, named: "packetAuthenticity_compatible_light")
	}

	@Test("Compatible (default) policy, dark")
	@MainActor
	func compatibleDark() async {
		await assertViewSnapshot(of: section(.compatible), width: 390, height: 260, colorScheme: .dark, named: "packetAuthenticity_compatible_dark")
	}

	@Test("Balanced policy, light")
	@MainActor
	func balancedLight() async {
		await assertViewSnapshot(of: section(.balanced), width: 390, height: 260, colorScheme: .light, named: "packetAuthenticity_balanced_light")
	}

	@Test("Balanced policy, dark")
	@MainActor
	func balancedDark() async {
		await assertViewSnapshot(of: section(.balanced), width: 390, height: 260, colorScheme: .dark, named: "packetAuthenticity_balanced_dark")
	}

	@Test("Strict policy, light")
	@MainActor
	func strictLight() async {
		await assertViewSnapshot(of: section(.strict), width: 390, height: 260, colorScheme: .light, named: "packetAuthenticity_strict_light")
	}

	@Test("Strict policy, dark")
	@MainActor
	func strictDark() async {
		await assertViewSnapshot(of: section(.strict), width: 390, height: 260, colorScheme: .dark, named: "packetAuthenticity_strict_dark")
	}

	@Test("Firmware without XEdDSA support, light")
	@MainActor
	func unsupportedLight() async {
		await assertViewSnapshot(of: section(.compatible, capability: .unsupported), width: 390, height: 260, colorScheme: .light, named: "packetAuthenticity_unsupported_light")
	}

	@Test("Firmware without XEdDSA support, dark")
	@MainActor
	func unsupportedDark() async {
		await assertViewSnapshot(of: section(.compatible, capability: .unsupported), width: 390, height: 260, colorScheme: .dark, named: "packetAuthenticity_unsupported_dark")
	}

	@Test("Capability not yet reported, light")
	@MainActor
	func unknownCapabilityLight() async {
		await assertViewSnapshot(of: section(.compatible, capability: .unknown), width: 390, height: 300, colorScheme: .light, named: "packetAuthenticity_unknown_light")
	}

	@Test("Capability not yet reported, dark")
	@MainActor
	func unknownCapabilityDark() async {
		await assertViewSnapshot(of: section(.compatible, capability: .unknown), width: 390, height: 300, colorScheme: .dark, named: "packetAuthenticity_unknown_dark")
	}
}

// MARK: - Schema-driven configuration screens

/// The screens on `MetadataConfigForm`, rendered with a populated node so every row
/// shows a value rather than the "connect a radio" header the `node: nil` snapshots
/// capture. One suite per migrated screen; each migration adds its own.
@Suite("SerialConfig Snapshots")
struct SerialConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE01
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Serial Node"
		user.shortName = "SSER"
		context.insert(user)
		node.user = user
		let serial = SerialConfigEntity()
		serial.enabled = true
		serial.echo = true
		serial.baudRate = Int32(ModuleConfig.SerialConfig.Serial_Baud.baud115200.rawValue)
		serial.timeout = 30
		serial.mode = Int32(ModuleConfig.SerialConfig.Serial_Mode.nmea.rawValue)
		serial.rxd = 16
		serial.txd = 17
		context.insert(serial)
		node.serialConfig = serial
		try context.save()
		return node
	}

	@Test("Serial config form, populated")
	@MainActor
	func serialConfigForm() async throws {
		// ConfigHeader loads the stored values only for the connected node (or one with
		// metadata), so the fixture has to be the connected node to render populated.
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			SerialConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 900, named: "serialConfigForm")
	}
}

@Suite("NeighborInfoConfig Snapshots")
struct NeighborInfoConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE02
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Neighbor Node"
		user.shortName = "SNBR"
		context.insert(user)
		node.user = user
		let neighbor = NeighborInfoConfigEntity()
		neighbor.enabled = true
		neighbor.updateInterval = 0   // stored zero: the picker must show the four-hour default
		neighbor.transmitOverLora = true
		context.insert(neighbor)
		node.neighborInfoConfig = neighbor
		try context.save()
		return node
	}

	@Test("Neighbor info form, enabled, with the default interval shown")
	@MainActor
	func neighborInfoForm() async throws {
		// ConfigHeader loads the stored values only for the connected node (or one with
		// metadata), so the fixture has to be the connected node to render populated.
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			NeighborInfoConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 700, named: "neighborInfoConfigForm")
	}
}

@Suite("ExternalNotificationConfig Snapshots")
struct ExternalNotificationConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE03
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Notification Node"
		user.shortName = "SNOT"
		context.insert(user)
		node.user = user
		let ext = ExternalNotificationConfigEntity()
		ext.enabled = true
		ext.alertBell = true
		ext.alertMessage = true
		ext.usePWM = true
		ext.active = true
		ext.output = 13
		ext.outputMilliseconds = 1000
		ext.nagTimeout = 60
		ext.outputBuzzer = 14
		ext.alertMessageBuzzer = true
		context.insert(ext)
		node.externalNotificationConfig = ext
		try context.save()
		return node
	}

	@Test("External notification form, populated")
	@MainActor
	func externalNotificationForm() async throws {
		// ConfigHeader loads the stored values only for the connected node (or one with
		// metadata), so the fixture has to be the connected node to render populated.
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			ExternalNotificationConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 1400, named: "externalNotificationConfigForm")
	}
}
@Suite("BluetoothConfig Snapshots")
struct BluetoothConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE04
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Bluetooth Node"
		user.shortName = "SBLE"
		context.insert(user)
		node.user = user
		let bluetooth = BluetoothConfigEntity()
		bluetooth.enabled = true
		bluetooth.mode = Int32(Config.BluetoothConfig.PairingMode.fixedPin.rawValue)
		bluetooth.fixedPin = 654321
		context.insert(bluetooth)
		node.bluetoothConfig = bluetooth
		try context.save()
		return node
	}

	@Test("Bluetooth form, fixed pin mode")
	@MainActor
	func bluetoothForm() async throws {
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			BluetoothConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 700, named: "bluetoothConfigForm")
	}
}

@Suite("PaxCounterConfig Snapshots")
struct PaxCounterConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE05
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot PAX Node"
		user.shortName = "SPAX"
		context.insert(user)
		node.user = user
		let pax = PaxCounterConfigEntity()
		pax.enabled = true
		pax.updateInterval = 0      // stored zero: the picker shows the one-hour default
		pax.wifiThreshold = 0       // stored zero: the field shows -80
		pax.bleThreshold = -75
		context.insert(pax)
		node.paxCounterConfig = pax
		try context.save()
		return node
	}

	@Test("PAX Counter form, enabled, with defaults shown for stored zeros")
	@MainActor
	func paxCounterForm() async throws {
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			PaxCounterConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 800, named: "paxCounterConfigForm")
	}
}

@Suite("StoreForwardConfig Snapshots")
struct StoreForwardConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE06
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot S&F Node"
		user.shortName = "SSAF"
		context.insert(user)
		node.user = user
		let store = StoreForwardConfigEntity()
		store.enabled = true
		store.heartbeat = true
		store.records = 50
		store.historyReturnMax = 100
		store.historyReturnWindow = 7200
		store.isRouter = true
		context.insert(store)
		node.storeForwardConfig = store
		try context.save()
		return node
	}

	@Test("Store and forward form, enabled as a server")
	@MainActor
	func storeForwardForm() async throws {
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			StoreForwardConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 1000, named: "storeForwardConfigForm")
	}
}

@Suite("RangeTestConfig Snapshots")
struct RangeTestConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE07
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Range Node"
		user.shortName = "SRNG"
		context.insert(user)
		node.user = user
		let range = RangeTestConfigEntity()
		range.enabled = true
		range.sender = 60
		range.save = false
		context.insert(range)
		node.rangeTestConfig = range
		try context.save()
		return node
	}

	@Test("Range test form, enabled, no channels so no public-channel warning")
	@MainActor
	func rangeTestForm() async throws {
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			RangeTestConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 700, named: "rangeTestConfigForm")
	}
}

@Suite("TelemetryConfig Snapshots")
struct TelemetryConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE08
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Telemetry Node"
		user.shortName = "STEL"
		context.insert(user)
		node.user = user
		let telemetry = TelemetryConfigEntity()
		telemetry.deviceTelemetryEnabled = true
		telemetry.deviceUpdateInterval = 1800
		telemetry.environmentMeasurementEnabled = true
		telemetry.environmentUpdateInterval = 1800
		telemetry.environmentScreenEnabled = true
		telemetry.powerMeasurementEnabled = false
		context.insert(telemetry)
		node.telemetryConfig = telemetry
		try context.save()
		return node
	}

	@Test("Telemetry form, device and environment metrics on")
	@MainActor
	func telemetryForm() async throws {
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			TelemetryConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 1300, named: "telemetryConfigForm")
	}

	@Test("Telemetry settings form")
	@MainActor
	func telemetrySettingsForm() async {
		let view = NavigationView {
			TelemetryConfig(node: nil)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(PersistenceController.preview.container)
		}
		await assertViewSnapshot(of: view, width: 390, height: 900, named: "telemetryConfig", forDocs: true)
	}
}

@Suite("DisplayConfig Snapshots")
struct DisplayConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE09
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Display Node"
		user.shortName = "SDSP"
		context.insert(user)
		node.user = user
		let display = DisplayConfigEntity()
		display.screenOnSeconds = 60
		display.screenCarouselInterval = 30
		display.compassOrientation = Int32(Config.DisplayConfig.CompassOrientation.degrees90.rawValue)
		display.use12HClock = true
		display.headingBold = true
		display.units = Int32(Config.DisplayConfig.DisplayUnits.imperial.rawValue)
		display.oledType = Int32(Config.DisplayConfig.OledType.oledSh1106.rawValue)
		context.insert(display)
		node.displayConfig = display
		try context.save()
		return node
	}

	@Test("Display form, populated")
	@MainActor
	func displayForm() async throws {
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			DisplayConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 1100, named: "displayConfigForm")
	}
}

@Suite("AmbientLightingConfig Snapshots")
struct AmbientLightingConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE0A
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Lighting Node"
		user.shortName = "SLED"
		context.insert(user)
		node.user = user
		let lighting = AmbientLightingConfigEntity()
		lighting.ledState = true
		lighting.current = 12
		lighting.red = 40
		lighting.green = 200
		lighting.blue = 90
		context.insert(lighting)
		node.ambientLightingConfig = lighting
		try context.save()
		return node
	}

	@Test("Ambient lighting form, LED on")
	@MainActor
	func ambientLightingForm() async throws {
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			AmbientLightingConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 700, named: "ambientLightingConfigForm")
	}
}

/// The reset buttons are only offered for the device this phone is connected to over
/// BLE, which the screen decides from `activeConnection`, so the fixture needs one.
private actor SnapshotIdleConnection: Connection {
	let type: TransportType = .ble
	var isConnected = true

	func send(_ data: ToRadio) async throws {}
	func connect() async throws -> AsyncStream<ConnectionEvent> { AsyncStream { $0.finish() } }
	func disconnect(withError: Error?, shouldReconnect: Bool) async throws { isConnected = false }
	func drainPendingPackets() async throws {}
	func startDrainPendingPackets() throws {}
	func appDidEnterBackground() {}
	func appDidBecomeActive() {}
}

@Suite("DeviceConfig Snapshots")
struct DeviceConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE0B
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Device Node"
		user.shortName = "SDEV"
		context.insert(user)
		node.user = user
		let device = DeviceConfigEntity()
		device.role = Int32(Config.DeviceConfig.Role.tracker.rawValue)
		device.rebroadcastMode = Int32(Config.DeviceConfig.RebroadcastMode.localOnly.rawValue)
		device.nodeInfoBroadcastSecs = 14400
		device.doubleTapAsButtonPress = true
		device.tripleClickAsAdHocPing = true
		device.ledHeartbeatEnabled = true
		device.tzdef = "PST8PDT,M3.2.0,M11.1.0"
		device.buttonGpio = 0
		device.buzzerGpio = 21
		context.insert(device)
		node.deviceConfig = device
		try context.save()
		return node
	}

	@Test("Device form, tracker role, populated")
	@MainActor
	func deviceForm() async throws {
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let device = Device(
			id: UUID(),
			name: "Snapshot Device Node",
			transportType: .ble,
			identifier: "snapshot-device-node",
			connectionState: .connected,
			num: node.num
		)
		AccessoryManager.shared.activeConnection = (device: device, connection: SnapshotIdleConnection())
		defer { AccessoryManager.shared.activeConnection = nil }
		let view = NavigationView {
			DeviceConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 1400, named: "deviceConfigForm")
	}
}

@Suite("PowerConfig Snapshots")
struct PowerConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE0C
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Power Node"
		user.shortName = "SPWR"
		context.insert(user)
		node.user = user
		let power = PowerConfigEntity()
		power.isPowerSaving = false
		power.onBatteryShutdownAfterSecs = 3600
		power.waitBluetoothSecs = 60
		power.lsSecs = 300
		power.minWakeSecs = 10
		context.insert(power)
		node.powerConfig = power
		try context.save()
		return node
	}

	@Test("Power form, shutdown on power loss after an hour")
	@MainActor
	func powerForm() async throws {
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			PowerConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 700, named: "powerConfigForm")
	}
}

@Suite("CannedMessagesConfig Snapshots")
struct CannedMessagesConfigSnapshotTests {

	@MainActor
	private func makeNode() throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = NodeInfoEntity()
		node.num = 0xC0FF_EE0F
		context.insert(node)
		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Canned Node"
		user.shortName = "SCAN"
		context.insert(user)
		node.user = user
		let canned = CannedMessageConfigEntity()
		canned.sendBell = true
		canned.updown1Enabled = true
		canned.inputbrokerPinA = 4
		canned.inputbrokerPinB = 10
		canned.inputbrokerPinPress = 9
		canned.inputbrokerEventCw = Int32(ModuleConfig.CannedMessageConfig.InputEventChar.down.rawValue)
		canned.inputbrokerEventCcw = Int32(ModuleConfig.CannedMessageConfig.InputEventChar.up.rawValue)
		canned.inputbrokerEventPress = Int32(ModuleConfig.CannedMessageConfig.InputEventChar.select.rawValue)
		canned.messages = "Hello|On my way|Yes|No"
		context.insert(canned)
		node.cannedMessageConfig = canned
		try context.save()
		return node
	}

	@Test("Canned Messages form, RAK rotary encoder wiring")
	@MainActor
	func cannedMessagesForm() async throws {
		let node = try makeNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = node.num
		let view = NavigationView {
			CannedMessagesConfig(node: node)
				.environmentObject(AccessoryManager.shared)
				.modelContainer(sharedModelContainer)
		}
		await assertViewSnapshot(of: view, width: 390, height: 1500, named: "cannedMessagesConfigForm")
	}
}

// MARK: - BackupRestoreSection Snapshot Tests

/// Backup and restore moved from Developers → Tools onto the Settings list, where
/// Android has it. These render the section the two ways it can appear: ready, and
/// disabled because a mesh administrator owns the radio's configuration.
@Suite("BackupRestoreSection Snapshots")
struct BackupRestoreSectionSnapshotTests {

	private static let connectedNodeNum: Int64 = 0xBACC_0001

	/// The section is only usable when the app is connected AND it can find the node
	/// behind `activeDeviceNum`. Setting `isConnected` alone leaves it disabled, so
	/// the "ready" snapshot would have documented the disabled state instead.
	@MainActor
	private func seedConnectedNode() {
		let context = sharedModelContainer.mainContext
		// `#Predicate` cannot reach through `Self.`, so bind it locally first.
		let num = Self.connectedNodeNum
		if let existing = try? context.fetch(
			FetchDescriptor<NodeInfoEntity>(predicate: #Predicate { $0.num == num })), !existing.isEmpty {
			return
		}
		let node = NodeInfoEntity()
		node.num = num
		context.insert(node)

		let user = UserEntity()
		user.num = node.num
		user.longName = "Snapshot Backup Node"
		user.shortName = "SBAK"
		context.insert(user)
		node.user = user

		try? context.save()
	}

	/// `Section` is not standalone — SwiftUI needs a Form or List to host it.
	@MainActor
	private func wrap(isManaged: Bool) -> some View {
		seedConnectedNode()
		AccessoryManager.shared.isConnected = true
		AccessoryManager.shared.activeDeviceNum = Self.connectedNodeNum
		return Form {
			BackupRestoreSection(isManaged: isManaged)
		}
		.environmentObject(AccessoryManager.shared)
		.modelContainer(sharedModelContainer)
	}

	@Test
	@MainActor
	func backupRestoreSection() async {
		await assertViewSnapshot(
			of: wrap(isManaged: false),
			width: 390,
			height: 260,
			colorScheme: .light,
			named: "backupRestoreSection")
	}

	@Test
	@MainActor
	func backupRestoreSectionManaged() async {
		await assertViewSnapshot(
			of: wrap(isManaged: true),
			width: 390,
			height: 260,
			colorScheme: .light,
			named: "backupRestoreSection_managed")
	}
}

// MARK: - AddContactConfirmationView Snapshot Tests

/// The add-contact sheet in each state that changes what it asks of the person: a first import,
/// a re-import of the same contact, one claiming an in-person exchange, and one that would
/// replace a key the node already holds. The last is the one worth looking at — it adds a block
/// to a sheet whose medium detent is already tight. Rendered at the large detent's height so the
/// whole sheet is in frame; the scroll view it sits in has no intrinsic height to measure.
@Suite("AddContactConfirmation Snapshots")
struct AddContactConfirmationSnapshotTests {

	private static let storedKey = Data(repeating: 0x2B, count: 32)
	private static let differentKey = Data(repeating: 0x7F, count: 32)
	private static let nodeNum: UInt32 = 1_206_537_050

	@MainActor
	private func container(storing key: Data?) throws -> ModelContainer {
		let container = try ModelContainer(
			for: Schema(MeshtasticSchema.allModels),
			configurations: ModelConfiguration(isStoredInMemoryOnly: true)
		)
		if let key {
			let context = container.mainContext
			let user = UserEntity()
			user.num = Int64(Self.nodeNum)
			user.userId = "!47ea4b5a"
			user.longName = "Bud"
			user.shortName = "Bud"
			user.publicKey = key
			let node = NodeInfoEntity()
			node.num = Int64(Self.nodeNum)
			node.user = user
			context.insert(node)
			try context.save()
		}
		return container
	}

	@MainActor
	private func sheet(contactKey: Data, claimsInPerson: Bool, storedKey: Data?) throws -> some View {
		var user = User()
		user.id = "!47ea4b5a"
		user.longName = "Bud"
		user.shortName = "Bud"
		user.publicKey = contactKey
		var contact = SharedContact()
		contact.nodeNum = Self.nodeNum
		contact.user = user
		contact.manuallyVerified = claimsInPerson

		return AddContactConfirmationView(
			pendingContact: PendingContact(contact: contact, base64UrlString: "", exchangeRequested: false),
			accessoryManager: AccessoryManager.shared
		)
		.modelContainer(try container(storing: storedKey))
	}

	@Test("a first import of a contact we hold no key for")
	@MainActor
	func establishesKey() async throws {
		await assertViewSnapshot(
			of: try sheet(contactKey: Self.storedKey, claimsInPerson: false, storedKey: nil),
			width: 390,
			height: 780,
			colorScheme: .light,
			named: "addContactEstablishesKey")
	}

	@Test("a contact claiming it was handed over in person")
	@MainActor
	func claimsInPersonExchange() async throws {
		await assertViewSnapshot(
			of: try sheet(contactKey: Self.storedKey, claimsInPerson: true, storedKey: nil),
			width: 390,
			height: 780,
			colorScheme: .light,
			named: "addContactClaimsInPerson")
	}

	@Test("a contact carrying a different key than the node holds")
	@MainActor
	func replacesStoredKey() async throws {
		await assertViewSnapshot(
			of: try sheet(contactKey: Self.differentKey, claimsInPerson: false, storedKey: Self.storedKey),
			width: 390,
			height: 780,
			colorScheme: .light,
			named: "addContactReplacesStoredKey")
	}

	@Test("a contact claiming an in-person exchange that also replaces the key")
	@MainActor
	func claimsInPersonAndReplacesStoredKey() async throws {
		// Both blocks at once — the tallest the sheet gets, and the layout most likely to push
		// the buttons out of the detent.
		await assertViewSnapshot(
			of: try sheet(contactKey: Self.differentKey, claimsInPerson: true, storedKey: Self.storedKey),
			width: 390,
			height: 780,
			colorScheme: .light,
			named: "addContactInPersonAndReplacesKey")
	}

	@Test("a re-import of the same contact says nothing about keys")
	@MainActor
	func matchesStoredKey() async throws {
		await assertViewSnapshot(
			of: try sheet(contactKey: Self.storedKey, claimsInPerson: false, storedKey: Self.storedKey),
			width: 390,
			height: 780,
			colorScheme: .light,
			named: "addContactMatchesStoredKey")
	}
}

// MARK: - Trace Route Log Snapshot Tests

@Suite("Trace Route Log Snapshots")
struct TraceRouteLogSnapshotTests {

	private static let date = Date(timeIntervalSince1970: 1_800_000_000)

	private static func card(_ state: TraceRouteState, towards: Int, back: Int?, roundTrip: TimeInterval?, title: String? = nil) -> TraceRouteCardModel {
		TraceRouteCardModel(title: title, date: date, state: state, hopsTowards: towards, hopsBack: back, roundTrip: roundTrip)
	}

	@ViewBuilder
	private static func cards() -> some View {
		List {
			TraceRouteCard(model: card(.complete, towards: 3, back: 2, roundTrip: 12.6))
			TraceRouteCard(model: card(.complete, towards: 0, back: 0, roundTrip: 2.4))
			TraceRouteCard(model: card(.pending, towards: 0, back: nil, roundTrip: nil))
			TraceRouteCard(model: card(.noResponse, towards: 0, back: nil, roundTrip: nil))
			TraceRouteCard(model: card(.observed, towards: 2, back: nil, roundTrip: nil, title: "Ridge Peer → Harbor Base"), showsOrigin: true)
		}
		.listStyle(.insetGrouped)
	}

	/// Forward: origin, a known relay, an unknown repeater, a node not in the DB, target.
	/// Back: target, the unknown node, a relay, origin. One leg has no SNR.
	private static var legs: TraceRouteLegs {
		let names: [Int64: TraceRouteLegs.NodeDetails] = [
			0x0A1B_2C3D: .init(longName: "Sim Radio", shortName: "SIM"),
			0x5E6F_7A8B: .init(longName: "Ridge Relay", shortName: "RDG"),
			0x3C9D_4E21: .init(longName: "Harbor Base", shortName: "HBR"),
			0x7F21_A0C4: .init(longName: "Cloud Bridge", shortName: "MQ", viaMqtt: true)
		]
		let positions: [Int64: CLLocationCoordinate2D] = [
			0x0A1B_2C3D: CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321),
			0x5E6F_7A8B: CLLocationCoordinate2D(latitude: 47.6500, longitude: -122.3500),
			0x3C9D_4E21: CLLocationCoordinate2D(latitude: 47.6900, longitude: -122.4000)
		]
		return TraceRouteLegs(
			originNum: 0x0A1B_2C3D,
			targetNum: 0x3C9D_4E21,
			forwardHops: [
				.init(num: 0x0A1B_2C3D, snr: 11.5),
				.init(num: 0x5E6F_7A8B, snr: 9.5),
				.init(num: TraceRouteLegs.unknownRepeaterNum, snr: TraceRouteLegs.unknownSnr),
				.init(num: 0x2BAD_F00D, snr: -4.25),
				.init(num: 0x3C9D_4E21, snr: -14)
			],
			backRelays: [.init(num: 0x2BAD_F00D, snr: -2.75), .init(num: 0x7F21_A0C4, snr: 6)],
			originBackSnr: 11.5,
			hasBack: true,
			preset: .longFast,
			positions: positions,
			lookup: { names[$0] }
		)
	}

	@Test("Cards for each state")
	func cardsLight() async {
		await assertViewSnapshot(of: Self.cards(), width: 390, height: 620, colorScheme: .light, named: "traceRouteCards")
	}

	@Test("Cards for each state, dark")
	func cardsDark() async {
		await assertViewSnapshot(of: Self.cards(), width: 390, height: 620, colorScheme: .dark, named: "traceRouteCards_dark")
	}

	@Test("Hop timeline, stacked")
	func timelineStacked() async {
		await assertViewSnapshot(
			of: TraceRouteHopTimeline(legs: Self.legs).padding().environment(\.horizontalSizeClass, .compact),
			width: 390,
			colorScheme: .light,
			named: "traceRouteHopTimeline")
	}

	@Test("Hop timeline, side by side, dark")
	func timelineSideBySide() async {
		await assertViewSnapshot(
			of: TraceRouteHopTimeline(legs: Self.legs).padding().environment(\.horizontalSizeClass, .regular),
			width: 800,
			colorScheme: .dark,
			named: "traceRouteHopTimeline_regular_dark")
	}
}

// MARK: - Radio Setup Snapshot Tests

// The pages render from a model built of plain values. AccessoryManager is injected for
// the region map and the saves, and the shared container for the hardware image's query.

@Suite("RadioSetup Snapshots")
@MainActor
struct RadioSetupSnapshotTests {

	private func model(region: RegionCodes = .unset, preset: ModemPresets = .longFast) -> RadioSetupModel {
		var lora = Config.LoRaConfig()
		lora.usePreset = true
		lora.region = region.protoEnumValue()
		lora.modemPreset = preset.protoEnumValue()
		return RadioSetupModel(
			nodeNum: 0x1234, deviceName: "Meshtastic 1234", hardwareName: "T-Beam", hardwareModelId: nil,
			firmwareVersion: "2.8.0", supports2_8: true, appliesWithoutReboot: true, isLicensed: false,
			longNameLimit: 24, loRaConfig: lora, longName: "Meshtastic 1234", shortName: "1234")
	}

	private func screen<V: View>(_ view: V) -> some View {
		view
			.environmentObject(AccessoryManager.shared)
			.modelContainer(sharedModelContainer)
	}

	@Test("Intro page")
	func intro() async {
		await assertViewSnapshot(of: screen(RadioSetupIntroPage(model: model(), onNotNow: {})), width: 390, height: 844, named: "radio_setup_intro", forDocs: true)
	}

	/// A fresh radio with the phone's region setting pointing at the US.
	private func suggestedModel() -> RadioSetupModel {
		let model = model()
		model.applySuggestedRegion(.us, regionInfo: nil)
		return model
	}

	@Test("Region page with the phone's region pre-selected")
	func region() async {
		await assertViewSnapshot(of: screen(RadioSetupRegionPage(model: suggestedModel())), width: 390, height: 844, named: "radio_setup_region", forDocs: true)
	}

	@Test("Region page when the phone's region gave no answer")
	func regionUnset() async {
		await assertViewSnapshot(of: screen(RadioSetupRegionPage(model: model())), width: 390, height: 844, named: "radio_setup_region_unset")
	}

	@Test("Preset page for a US radio")
	func preset() async {
		await assertViewSnapshot(of: screen(RadioSetupPresetPage(model: model(region: .us, preset: .longTurbo))), width: 390, height: 844, named: "radio_setup_preset", forDocs: true)
	}

	@Test("Name page")
	func name() async {
		await assertViewSnapshot(of: screen(RadioSetupNamePage(model: model(region: .us, preset: .longTurbo))), width: 390, height: 844, named: "radio_setup_name", forDocs: true)
	}

	@Test("Nearby meshes page")
	func beacons() async {
		// The radio listening, with one mesh heard, in a store of its own.
		guard let container = try? ModelContainer(
			for: Schema(versionedSchema: MeshtasticSchema.current),
			configurations: ModelConfiguration(isStoredInMemoryOnly: true)
		) else {
			Issue.record("Could not make an in-memory store")
			return
		}
		let context = container.mainContext
		let node = NodeInfoEntity()
		node.num = 0x1234
		context.insert(node)
		let beaconConfig = MeshBeaconConfigEntity()
		beaconConfig.flags = MeshBeaconFlags.listenEnabled
		context.insert(beaconConfig)
		node.meshBeaconConfig = beaconConfig
		let beacon = DiscoveredBeaconEntity()
		beacon.nodeNum = 0x5678
		beacon.longName = "Puget Sound Mesh"
		beacon.message = "Weekly net Tuesdays at 7"
		context.insert(beacon)
		await assertViewSnapshot(
			of: NavigationStack { RadioSetupBeaconsPage(model: model(region: .us, preset: .longTurbo)) }
				.environmentObject(AccessoryManager.shared)
				.modelContainer(container),
			width: 390, height: 844, named: "radio_setup_beacons", forDocs: true
		)
	}

	@Test("Done page")
	func done() async {
		await assertViewSnapshot(of: screen(RadioSetupDonePage(model: model(region: .us, preset: .longTurbo), onDone: {})), width: 390, height: 844, named: "radio_setup_done", forDocs: true)
	}

	@Test("Region page in dark mode")
	func regionDark() async {
		await assertViewSnapshot(of: screen(RadioSetupRegionPage(model: suggestedModel())), width: 390, height: 844, colorScheme: .dark, named: "radio_setup_region_dark")
	}

	// The control rows put their picker or field under the text at accessibility sizes.
	@Test("Name page at an accessibility text size")
	func nameAccessibility() async {
		await assertViewSnapshot(
			of: screen(RadioSetupNamePage(model: model(region: .us, preset: .longTurbo))).environment(\.dynamicTypeSize, .accessibility3),
			width: 390, height: 1400, named: "radio_setup_name_accessibility"
		)
	}
}
