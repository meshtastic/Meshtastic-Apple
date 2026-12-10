//
//  MeshNodeTrackerWidget.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 10/16/26.
//
//  A configurable widget that tracks one node: battery, signal, when it was
//  last heard and how far away it is. The node picker reads the shared
//  snapshot — the widget process never touches the database.
//

import AppIntents
import CoreLocation
import SwiftUI
import WidgetKit

// MARK: - Timeline

struct NodeTrackerEntry: TimelineEntry {
	let date: Date
	/// The configured node's names, even when it is not in the snapshot.
	let configured: TrackedNodeEntity?
	/// The node's current data, nil when it dropped out of the snapshot.
	let node: NodeSnapshot?
	let snapshot: WidgetSnapshot?
	/// Telemetry readings on the small size, as set in Edit Widget.
	var smallReadings = 2

	/// The node is no longer in the node database: deleted, or the radio was
	/// switched. It comes back by itself if the radio hears it again.
	var isMissing: Bool {
		guard node == nil, let id = configured?.id else { return false }
		return snapshot?.missingTrackedNodes?.contains { String($0.num) == id } ?? false
	}

	var isStale: Bool {
		guard let snapshot else { return false }
		return date.timeIntervalSince(snapshot.generatedAt) >= 2 * 3600
	}

	/// Smart Stacks surface the widget when the node is reachable.
	var relevance: TimelineEntryRelevance? {
		guard let node else { return nil }
		return TimelineEntryRelevance(score: node.isOnline ? 50 : 0)
	}
}

struct NodeTrackerProvider: AppIntentTimelineProvider {
	func placeholder(in context: Context) -> NodeTrackerEntry {
		let snapshot = WidgetSnapshot.trackerPreview
		return NodeTrackerEntry(date: .now, configured: snapshot.nodes.first.map(TrackedNodeEntity.init), node: snapshot.nodes.first, snapshot: snapshot)
	}

	func snapshot(for configuration: TrackNodeIntent, in context: Context) async -> NodeTrackerEntry {
		entry(for: configuration, at: .now, preview: context.isPreview)
	}

	func timeline(for configuration: TrackNodeIntent, in context: Context) async -> Timeline<NodeTrackerEntry> {
		let now = Date()
		// The stale flip belongs two hours after the snapshot was generated, not
		// two hours after this reload. Once that moment has passed (or there is
		// no snapshot) the tail entry only sets the .atEnd reload cadence.
		let first = entry(for: configuration, at: now, preview: false)
		var secondDate = now.addingTimeInterval(2 * 3600)
		if let generatedAt = first.snapshot?.generatedAt {
			let staleDate = generatedAt.addingTimeInterval(2 * 3600)
			if staleDate > now {
				secondDate = staleDate
			}
		}
		// An entry when the AQI expires too, so its reading goes and the particulate readings
		// come back on time, as the Telemetry widget does.
		var dates = [secondDate]
		if let expiry = first.node?.telemetry?.aqiExpiry, expiry > now, expiry < secondDate {
			dates.insert(expiry, at: 0)
		}
		return Timeline(entries: [first] + dates.map { entry(for: configuration, at: $0, preview: false) }, policy: .atEnd)
	}

	private func entry(for configuration: TrackNodeIntent, at date: Date, preview: Bool) -> NodeTrackerEntry {
		var snapshot = WidgetSnapshotStore.load()
		if snapshot == nil, preview {
			snapshot = .trackerPreview
		}
		// An unconfigured widget falls back to the snapshot's first node, the
		// same default the picker offers.
		let configured = configuration.node ?? snapshot?.nodes.first.map(TrackedNodeEntity.init)
		var node = snapshot?.nodes.first { String($0.num) == configured?.id }
		// As of this entry's time: an AQI that has expired by then isn't shown.
		let telemetryNow = node?.telemetry?.current(at: date)
		node?.telemetry = telemetryNow
		return NodeTrackerEntry(date: date, configured: configured, node: node, snapshot: snapshot, smallReadings: configuration.smallReadings.rawValue)
	}
}

// MARK: - Widget

struct MeshNodeTrackerWidget: Widget {
	var body: some WidgetConfiguration {
		AppIntentConfiguration(kind: "MeshNodeTracker", intent: TrackNodeIntent.self, provider: NodeTrackerProvider()) { entry in
			NodeTrackerWidgetView(entry: entry)
				.containerBackground(Color(UIColor.systemBackground), for: .widget)
				// A node that's gone has no detail to open; the list does.
				.widgetURL(entry.isMissing
					? URL(string: "meshtastic:///nodes")
					: entry.configured?.nodeNum.flatMap { URL(string: "meshtastic:///nodes?nodenum=\($0)") })
		}
		.configurationDisplayName("Node Tracker")
		.description("Battery, signal and last heard for a node you pick.")
		// The Lock Screen sizes don't exist on Vision Pro.
		#if os(iOS)
		.supportedFamilies([.systemSmall, .systemMedium, .accessoryInline, .accessoryCircular, .accessoryRectangular])
		#else
		.supportedFamilies([.systemSmall, .systemMedium])
		#endif
	}
}

// MARK: - Views

struct NodeTrackerWidgetView: View {
	@Environment(\.widgetFamily) private var family
	let entry: NodeTrackerEntry

	var body: some View {
		if let configured = entry.configured {
			content(configured)
				.opacity(entry.isStale ? 0.55 : 1)
		} else {
			noNodeView
		}
	}

	@ViewBuilder
	private func content(_ configured: TrackedNodeEntity) -> some View {
		switch family {
		#if os(iOS)
		case .accessoryInline:
			TrackerInlineView(configured: configured, node: entry.node, isMissing: entry.isMissing)
		case .accessoryCircular:
			TrackerCircularView(configured: configured, node: entry.node, isMissing: entry.isMissing)
		case .accessoryRectangular:
			TrackerRectangularView(configured: configured, node: entry.node, isMissing: entry.isMissing)
		#endif
		case .systemMedium:
			TrackerMediumView(configured: configured, node: entry.node, snapshot: entry.snapshot, isMissing: entry.isMissing)
		default:
			TrackerSmallView(configured: configured, node: entry.node, snapshot: entry.snapshot, readings: entry.smallReadings, isMissing: entry.isMissing)
		}
	}

	@ViewBuilder
	private var noNodeView: some View {
		switch family {
		#if os(iOS)
		case .accessoryInline:
			Text("Choose a node")
		case .accessoryCircular:
			Image(systemName: "person.crop.circle.badge.questionmark")
				.font(.title2)
				.widgetAccentable()
				.accessibilityLabel("Choose a node to track")
		#endif
		default:
			VStack(spacing: 6) {
				Image(systemName: "person.crop.circle.badge.questionmark")
					.font(.title2)
					.foregroundStyle(.secondary)
					.widgetAccentable()
				Text("Touch and hold to choose a node")
					.font(.caption2)
					.multilineTextAlignment(.center)
					.foregroundStyle(.secondary)
			}
		}
	}
}

// MARK: System families

private struct TrackerSmallView: View {
	let configured: TrackedNodeEntity
	let node: NodeSnapshot?
	let snapshot: WidgetSnapshot?
	/// How many telemetry readings to show, two to a row.
	let readings: Int
	let isMissing: Bool

	/// Six or eight readings need the room: battery and signal move up beside
	/// the chip, the name keeps to one line and hops and distance are left to
	/// the medium size.
	private var isCompact: Bool { readings > 3 && node?.telemetry != nil }

	// The chip and name up top, then battery and signal, hops and distance,
	// the readings and when it was heard, so the square is used top to bottom.
	var body: some View {
		VStack(alignment: .leading, spacing: 3) {
			HStack(spacing: isCompact ? 4 : 6) {
				MeshLogo(height: 13)
				NodeChip(shortName: configured.shortName, colorSeed: UInt32(truncatingIfNeeded: configured.nodeNum ?? 0), size: isCompact ? 22 : 26)
				if isCompact, let node {
					BatteryRow(level: node.batteryLevel, font: .caption.weight(.semibold), showsPoweredText: false)
						.fixedSize()
					SignalBars(rating: node.signalRating, font: .caption2)
				} else if node?.isFavorite == true {
					Image(systemName: "star.fill")
						.font(.caption2)
						.foregroundStyle(.yellow)
				}
				Spacer(minLength: 2)
				OnlineDot(node: node)
			}
			if isCompact {
				Text(configured.longName)
					.font(.caption.weight(.semibold))
					.lineLimit(1)
					.minimumScaleFactor(0.6)
			} else {
				// Two lines rather than cutting a long name short.
				Text(configured.longName)
					.font(.caption.weight(.semibold))
					.lineLimit(2)
					.minimumScaleFactor(0.8)
					.fixedSize(horizontal: false, vertical: true)
			}
			Spacer(minLength: 2)
			if let node {
				Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
					if !isCompact {
						GridRow {
							BatteryRow(level: node.batteryLevel, font: .caption.weight(.semibold), showsPoweredText: false)
							HStack(spacing: 3) {
								SignalBars(rating: node.signalRating, font: .caption2)
								if let snr = node.snr {
									Text("\(snr, specifier: "%.1f") dB")
										.font(.caption.weight(.semibold))
										.monospacedDigit()
								}
							}
						}
						GridRow {
							HopsLine(hopsAway: node.hopsAway)
							if let distance = distanceText(node: node, snapshot: snapshot) {
								Label(distance, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
									.font(.caption2)
									.foregroundStyle(.secondary)
									.labelStyle(TightLabelStyle())
							}
						}
					}
					// The first readings the node reports, as the Telemetry widget formats and orders them,
					// two to a row. Raw readings behind an index are left out, as they are there by default.
					if let telemetry = node.telemetry {
						let shown = TelemetryMetric.shown(in: telemetry, hiding: []).prefix(readings).compactMap { metric in
							metric.reading(in: telemetry).map { (metric, $0) }
						}
						ForEach(Array(stride(from: 0, to: shown.count, by: 2)), id: \.self) { start in
							GridRow {
								ForEach(shown[start..<min(start + 2, shown.count)], id: \.0) { metric, reading in
									TrackerReading(metric: metric, reading: reading)
								}
							}
						}
					}
				}
				// Scaled down a little, never cut short, when a row is wider than the widget.
				.lineLimit(1)
				.minimumScaleFactor(0.7)
				HeardFooter(node: node)
			} else {
				AbsentNote(isMissing: isMissing, showsHint: true)
			}
		}
	}
}

/// One telemetry reading: its icon and value with the unit.
private struct TrackerReading: View {
	let metric: TelemetryMetric
	let reading: TelemetryReading

	var body: some View {
		HStack(spacing: 3) {
			Image(systemName: metric.systemImage)
				.font(.caption2)
				.foregroundStyle(.secondary)
				.widgetAccentable()
			Text(reading.value + (reading.unit.map { $0 == "%" || $0.hasPrefix("°") ? $0 : " " + $0 } ?? ""))
				.font(.caption.weight(.semibold))
				.monospacedDigit()
		}
	}
}

/// An icon and title with less space between them than the system label, for the small widget.
private struct TightLabelStyle: LabelStyle {
	func makeBody(configuration: Configuration) -> some View {
		HStack(spacing: 3) {
			configuration.icon
			configuration.title
		}
	}
}

private struct TrackerMediumView: View {
	let configured: TrackedNodeEntity
	let node: NodeSnapshot?
	let snapshot: WidgetSnapshot?
	let isMissing: Bool

	var body: some View {
		HStack(spacing: 12) {
			VStack(alignment: .leading, spacing: 4) {
				HStack(spacing: 6) {
					MeshLogo(height: 13)
					NodeChip(shortName: configured.shortName, colorSeed: UInt32(truncatingIfNeeded: configured.nodeNum ?? 0), size: 26)
					if node?.isFavorite == true {
						Image(systemName: "star.fill")
							.font(.caption)
							.foregroundStyle(.yellow)
					}
				}
				Text(configured.longName)
					.font(.headline)
					.lineLimit(1)
				Spacer(minLength: 2)
				if let node {
					HeardFooter(node: node)
				} else {
					AbsentNote(isMissing: isMissing, showsHint: true)
				}
			}
			Spacer()
			if let node {
				VStack(alignment: .trailing, spacing: 4) {
					OnlineDot(node: node)
					BatteryRow(level: node.batteryLevel, font: .caption)
					SignalBars(rating: node.signalRating)
					HopsLine(hopsAway: node.hopsAway)
					if let distance = distanceText(node: node, snapshot: snapshot) {
						Label(distance, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
							.font(.caption2)
							.foregroundStyle(.secondary)
					}
				}
			}
		}
	}
}

// MARK: Accessory families

private struct TrackerInlineView: View {
	let configured: TrackedNodeEntity
	let node: NodeSnapshot?
	let isMissing: Bool

	var body: some View {
		if let node, let lastHeard = node.lastHeard {
			Text("\(configured.shortName) · \(ageText(lastHeard))")
		} else if isMissing {
			Text("\(configured.shortName) · not in node list")
		} else {
			Text("\(configured.shortName) · not seen")
		}
	}
}

private struct TrackerCircularView: View {
	@Environment(\.isLuminanceReduced) private var isLuminanceReduced
	let configured: TrackedNodeEntity
	let node: NodeSnapshot?
	let isMissing: Bool

	var body: some View {
		Gauge(value: Double(node?.signalRating ?? 0), in: 0...3) {
			MeshLogo(height: 8)
		} currentValueLabel: {
			VStack(spacing: -2) {
				Text(configured.shortName)
					.font(.headline)
					.minimumScaleFactor(0.5)
					.lineLimit(1)
				Text(isMissing ? "not listed" : "signal")
					.font(.system(size: 8, weight: .semibold))
					.foregroundStyle(.secondary)
			}
		}
		.gaugeStyle(.accessoryCircular)
		.opacity(isLuminanceReduced ? 0.6 : 1)
		.widgetAccentable()
	}
}

private struct TrackerRectangularView: View {
	let configured: TrackedNodeEntity
	let node: NodeSnapshot?
	let isMissing: Bool

	var body: some View {
		VStack(alignment: .leading, spacing: 1) {
			HStack(spacing: 4) {
				MeshLogo(height: 9)
				Text(configured.longName)
					.font(.headline)
					.lineLimit(1)
			}
			.widgetAccentable()
			if let node {
				HStack(spacing: 6) {
					if let level = node.batteryLevel {
						Text(level > 100 ? "Powered" : "\(level)%")
					}
					SignalBars(rating: node.signalRating)
				}
				.font(.caption)
				HeardFooter(node: node)
			} else {
				AbsentNote(isMissing: isMissing, showsHint: false)
			}
		}
	}
}

// MARK: Pieces

/// What shows in place of a node's readings when the snapshot doesn't have it.
private struct AbsentNote: View {
	let isMissing: Bool
	/// The way to pick another node; the Lock Screen has no room for it.
	let showsHint: Bool

	var body: some View {
		// Never cut short: without room for the hint, the note shows alone.
		ViewThatFits(in: .vertical) {
			if isMissing, showsHint {
				VStack(alignment: .leading, spacing: 1) {
					note
					Text("Touch and hold to choose another node")
						.font(.caption2)
						.foregroundStyle(.tertiary)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
			note
		}
	}

	private var note: some View {
		Text(isMissing ? "No longer in your node list" : "Not in recent nodes")
			.font(.caption2)
			.foregroundStyle(.secondary)
			.minimumScaleFactor(0.7)
			.fixedSize(horizontal: false, vertical: true)
	}
}

private struct OnlineDot: View {
	let node: NodeSnapshot?

	// Shape as well as hue: on monochrome surfaces (vibrant lock screen,
	// tinted home screen) green and gray render the same, so offline is an
	// open ring, online a filled dot.
	var body: some View {
		if node?.isOnline == true {
			Circle()
				.fill(Color.green)
				.frame(width: 7, height: 7)
				.accessibilityLabel("Online")
		} else {
			Circle()
				.strokeBorder(Color.secondary, lineWidth: 1.5)
				.frame(width: 7, height: 7)
				.accessibilityLabel("Offline")
		}
	}
}

private struct HopsLine: View {
	let hopsAway: Int32

	var body: some View {
		Text(hopsAway == 0 ? "Direct" : (hopsAway == 1 ? "1 hop" : "\(hopsAway) hops"))
			.font(.caption2)
			.foregroundStyle(.secondary)
	}
}

private struct HeardFooter: View {
	let node: NodeSnapshot

	var body: some View {
		if let lastHeard = node.lastHeard {
			Text("Heard \(ageText(lastHeard))")
				.font(.caption2)
				.foregroundStyle(.secondary)
				.lineLimit(1)
		} else {
			Text("Never heard")
				.font(.caption2)
				.foregroundStyle(.secondary)
		}
	}
}

/// Distance from the connected radio, when both ends have a position. A
/// disconnected snapshot keeps the last radio's identity, and a distance from
/// a radio that is no longer attached would read as live — so connected only.
private func distanceText(node: NodeSnapshot?, snapshot: WidgetSnapshot?) -> String? {
	guard let node, let snapshot,
		  snapshot.connectionState == .connected,
		  let lat = node.latitude, let lon = node.longitude,
		  let radioNum = snapshot.radioNodeNum, radioNum != node.num,
		  let radio = snapshot.nodes.first(where: { $0.num == radioNum }),
		  let radioLat = radio.latitude, let radioLon = radio.longitude else {
		return nil
	}
	let meters = CLLocation(latitude: lat, longitude: lon)
		.distance(from: CLLocation(latitude: radioLat, longitude: radioLon))
	let formatter = MeasurementFormatter()
	formatter.unitOptions = .naturalScale
	formatter.numberFormatter.maximumFractionDigits = 1
	return formatter.string(from: Measurement(value: meters, unit: UnitLength.meters))
}

// MARK: Preview data

extension WidgetSnapshot {
	/// Gallery and placeholder content — never written to the store.
	static var trackerPreview: WidgetSnapshot {
		WidgetSnapshot(
			generatedAt: Date(timeIntervalSinceNow: -120),
			connectionState: .connected,
			radioNodeNum: 0x67EA94,
			radioLongName: "Meshtastic 5fac",
			radioShortName: "5fac",
			radioBatteryLevel: 87,
			localStats: nil,
			nodes: [
				NodeSnapshot(
					num: 0x43B2A1,
					longName: "Basecamp Solar",
					shortName: "BCS1",
					colorSeed: 0x43B2A1,
					batteryLevel: 76,
					snr: 9.5,
					rssi: -85,
					signalRating: 3,
					lastHeard: Date(timeIntervalSinceNow: -480),
					isOnline: true,
					hopsAway: 0,
					latitude: 47.61,
					longitude: -122.35,
					isFavorite: true
				)
			],
			totalNodeCount: 87,
			unreadChannelMessages: 0,
			unreadDirectMessages: 0,
			recentMessages: []
		)
	}
}
