//
//  MeshMap.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 11/7/23.
//

import SwiftUI
@preconcurrency import SwiftData
import CoreLocation
import Foundation
import OSLog
import MapKit

private struct MeshMapVisiblePositionState {
	let positions: [PositionEntity]
	let key: Int64
}

struct MeshMapMK: View {
	private let denseMapPositionLimit = 700

	@Environment(\.modelContext) private var context
	@Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
	@Environment(\.openWindow) private var openWindow
	@EnvironmentObject var accessoryManager: AccessoryManager

	@ObservedObject
	var router: Router
	var showOpenWindowButton: Bool = true

	/// Parameters
	/// Whether to draw the device's own location (blue dot) + show the user-tracking control.
	/// Persisted so the choice survives relaunch; gated on `isMapVisible` at the call site so the
	/// dot/tracking turns off while the tab is off-screen or the app is backgrounded.
	@AppStorage("enableMapUserLocation") private var showUserLocation: Bool = true
	/// Map State User Defaults
	@AppStorage("enableMapTraffic") private var showTraffic: Bool = false
	@AppStorage("enableMapPointsOfInterest") private var showPointsOfInterest: Bool = false
	@AppStorage("mapLayer") private var selectedMapLayer: MapLayer = .standard
	/// Offline tiles are an independent overlay (drawn on top of the selected base map), not a
	/// base layer -- so the styled offline box + coverage border work over Standard/Hybrid/Satellite.
	@AppStorage("enableOfflineTiles") private var enableOfflineTiles = false
	@AppStorage("enableMapClustering") private var enableMapClustering = true
	@AppStorage("meshMapShowHillshade") private var showHillshade = false
	@AppStorage("meshMapHillshadeSkyOcclusion") private var hillshadeSkyOcclusion = false
	@AppStorage("meshMapShowContours") private var showContours = false
	/// Contour generation + the shared TerrainStore behind hillshade and contours (spec 018).
	@StateObject private var terrainContours = TerrainContourProvider()
	@State private var hillshadeOverlay: HillshadeTileOverlay?
	@AppStorage("meshMapShowWeatherRadar") private var showWeatherRadar = false
	/// A new overlay each refresh period, so MapKit fetches the newest radar.
	@State private var weatherRadarOverlay: WeatherRadarTileOverlay?
	@ObservedObject private var weatherRadarAvailability = WeatherRadarAvailability.shared
	/// Hide nodes whose latest position is reduced-precision (the ones drawn with a precision circle).
	@AppStorage("enableMapPreciseLocationsOnly") private var preciseLocationsOnly = false
	/// Map overlay configs
	@State private var enabledOverlayConfigs: Set<UUID> = []
	// Map Configuration
	@Namespace var mapScope
	// Persisted last-viewed camera region, so the map reopens where the user left it -- independent of
	// GPS / connected device / node availability at launch. This is what fixes the cold-open default
	// (0,0) "South Atlantic" view for a location-denied user with no positioned nodes. Stored as four
	// primitives because `MKCoordinateRegion` isn't `Codable`; a non-positive saved span means
	// "nothing saved yet".
	@AppStorage("meshMapRegionCenterLatitude") private var savedRegionCenterLatitude: Double = 0
	@AppStorage("meshMapRegionCenterLongitude") private var savedRegionCenterLongitude: Double = 0
	@AppStorage("meshMapRegionSpanLatitude") private var savedRegionSpanLatitude: Double = 0
	@AppStorage("meshMapRegionSpanLongitude") private var savedRegionSpanLongitude: Double = 0
	@State var mapStyle: MapStyle = MapStyle.standard(elevation: .flat, emphasis: MapStyle.StandardEmphasis.muted, pointsOfInterest: .excludingAll, showsTraffic: false)
	@State var position = MapCameraPosition.automatic
	@State private var distance = 10000.0
	@State private var visibleRegion: MKCoordinateRegion?
	@AppStorage("enableMapConvexHull") private var showConvexHull = false
	/// Vector overlays (accuracy circles + convex hull) — rebuilt on data change, stable between
	/// renders so ClusterMapView's overlay diff is a no-op when nothing changed.
	@State private var mapOverlays: [ClusterMapOverlay] = []
	/// Display-coordinate overrides for nodes that sit on (nearly) the same point, fanned out into
	/// a small ring so a stacked cluster always breaks into individual, tappable node circles.
	/// Guards the one-time initial camera framing (GPS-centered, zoomed out, ~100 miles max).
	@State private var didInitialFrame = false
	/// One-shot camera move fed to the map. Set ONCE by the initial framing; after that the user
	/// drives the camera and we never move it programmatically, so a flood of incoming positions
	/// can't re-frame the map mid-gesture.
	@State private var cameraCommand: ClusterMapCameraCommand?
	/// Offline basemap rendered as native MKOverlays (slate/cream vector content) -- matches the old
	/// SwiftUI map's look and aligns the coverage border/label exactly (no tile-grid mismatch).
	@StateObject private var offlineVectors = OfflineVectorTileProvider()
	/// Downloaded offline regions; observed so a new download re-points offlineVectors.
	@ObservedObject private var offlineMapManager = OfflineMapManager.shared
	@ObservedObject private var offlineMapConnectivity = OfflineMapConnectivityMonitor.shared
	@State private var offlineVectorOverlays: [ClusterMapOverlay] = []
	/// Imported raster maps (PNG, JPEG or WebP tiles), one tile overlay per file.
	@State private var offlineRasterOverlays: [ClusterMapOverlay] = []
	/// Route polylines + start/finish markers, rebuilt only when the route set changes.
	@State private var routeOverlays: [ClusterMapOverlay] = []
	@State private var routeDecorations: [ClusterMapDecoration] = []
	/// A single trace route drawn on the map (forward solid + return dashed polyline + endpoint
	/// markers), set when arriving via a `meshtastic:///map?tracerouteId=` deep link.
	@State private var selectedTraceRoute: TraceRouteEntity?
	@State private var tracerouteOverlays: [ClusterMapOverlay] = []
	@State private var tracerouteDecorations: [ClusterMapDecoration] = []
	/// Hop badges and SNR labels for the drawn trace route; which ones show depends on the zoom.
	@State private var tracerouteLayout: TraceRouteMapLayout?
	@State private var tracerouteLayoutKey = ""
	@State private var lastTraceRouteKey = "init"
	/// Lines between nodes that hear each other directly, and their SNR pills.
	@AppStorage("meshMapShowDirectLinks") private var showDirectLinks = false
	@State private var linkOverlays: [ClusterMapOverlay] = []
	@State private var linkLayout: NodeLinkMapLayout?
	@State private var lastLinkKey = "init"
	/// When the direct links were last fetched, so the 2 s position refresh fetches them less often.
	@State private var lastLinkRefresh = Date.distantPast
	/// Links fade over hours, so the regular refresh only needs to re-fetch them this often.
	private static let linkRefreshInterval: TimeInterval = 15
	/// Drives the guided 3D camera flythrough along the selected trace route.
	@StateObject private var flyover = TraceRouteFlyover()
	@AppStorage("enableMapWaypoints") private var showWaypoints = true
	@AppStorage("mapOverlaysEnabled") private var mapOverlaysEnabled = false
	/// Waypoints as clustering items (so they merge into node clusters) rather than standalone
	/// decorations. Rebuilt on add/remove/move/icon change; drawn as an orange emoji circle when a
	/// waypoint isn't clustered.
	@State private var waypointSnapshots: [MeshMapWaypointSnapshot] = []
	/// Snapshot id -> the backing waypoint, so a tapped/picked waypoint opens its form without the
	/// snapshot having to carry a SwiftData entity.
	@State private var waypointEntitiesByID: [Int64: WaypointEntity] = [:]
	/// User-uploaded GeoJSON overlays: lines/polygons -> overlays, points -> decorations.
	@State private var geoJSONOverlays: [ClusterMapOverlay] = []
	@State private var geoJSONDecorations: [ClusterMapDecoration] = []
	/// Geofence overlays: per-waypoint radius circles and bounding-box rectangles.
	@State private var geofenceOverlays: [ClusterMapOverlay] = []
	/// Last inputs each rebuild ran for; skip when unchanged so overlay objects stay stable (no flash).
	@State private var lastOfflineOverlaysKey = ""
	@State private var lastOfflineRasterKey = ""
	@State private var lastRouteKey = "init"
	@State private var lastWaypointKey = "init"
	@State private var lastGeoJSONKey = "init"
	@Environment(\.colorScheme) private var colorScheme
	@State private var editingSettings = false
	@State private var editingFilters = false
	@State var selectedNode: MeshMapSelectedNode?
	/// A tapped un-splittable coincident stack, shown in a disambiguation picker (nil = hidden).
	@State private var colocatedStack: ColocatedMapStack?
	/// An item chosen in the picker, opened only after that sheet dismisses (so the two don't collide).
	@State private var pendingColocatedSelection: MeshMapItem?
	@State private var visiblePositionSnapshots: [MeshMapPositionSnapshot] = []
	@State var editingWaypoint: WaypointEntity?
	@State var selectedWaypoint: WaypointEntity?
	@State var selectedWaypointId: String?
	@State var newWaypointCoord: CLLocationCoordinate2D?
	@State var isMeshMap = true
	@State private var showLegend = false
	/// Site Planner coverage-estimate flow: the on-device runner and the form seed.
	@StateObject private var coverageRunner = CoverageEstimateRunner()
	@State private var coverageSeed: CoverageEstimateSeed?
	@EnvironmentObject private var filters: NodeFilterParameters
	/// Track whether a detached Mesh Map window is currently open.
	@State private var isMapWindowOpen = false

	/// The connected device's latest coordinate, used as a fallback origin
	/// for distance filtering when the phone's location services are unavailable.
	private var activeDeviceCoordinate: CLLocationCoordinate2D? {
		guard let num = accessoryManager.activeDeviceNum else { return nil }
		return getNodeInfo(id: num, context: context)?.latestPosition?.nodeCoordinate
	}

	/// Update the distance-filter fallback location ONLY when it actually changes. `fallbackLocation`
	/// is `@Published` on this window's `filters` object, so an unconditional write publishes
	/// `objectWillChange` and re-renders `body` — which re-runs the heavy position filter and, because
	/// the filter depends on `fallbackLocation`, can spiral to 100% CPU on Mac Catalyst.
	private func syncFallbackLocation() {
		let coordinate = activeDeviceCoordinate
		guard !Self.coordinatesEqual(filters.fallbackLocation, coordinate) else { return }
		filters.fallbackLocation = coordinate
	}

	private static func coordinatesEqual(_ lhs: CLLocationCoordinate2D?, _ rhs: CLLocationCoordinate2D?) -> Bool {
		switch (lhs, rhs) {
		case (nil, nil): return true
		case let (a?, b?): return abs(a.latitude - b.latitude) < 1e-7 && abs(a.longitude - b.longitude) < 1e-7
		default: return false
		}
	}

	/// Latest positions, refreshed on a throttled cadence (see the `.task` in `body`) instead of a
	/// live `@Query`. Under heavy ingestion (large mesh, TCP replay, reconnect node-DB dump) a live
	/// query invalidates `body` on every position write, and each evaluation re-ran the
	/// filter + density sort over the whole set — pegging the main thread at ~100% CPU. A ~2s
	/// refresh is imperceptible on a map while pan/zoom/filter changes still refresh immediately.
	@State private var allLatestPositions: [PositionEntity] = []
	/// Change-detection key of the last applied position state; skips snapshot/overlay rebuilds
	/// when a periodic refresh finds nothing visibly different.
	@State private var appliedPositionStateKey: Int64 = .min

	private func fetchLatestPositions() -> [PositionEntity] {
		let descriptor = FetchDescriptor<PositionEntity>(
			predicate: #Predicate<PositionEntity> { $0.nodePosition != nil && $0.latest == true && $0.nodePosition?.ignored != true }
		)
		return (try? context.fetch(descriptor)) ?? []
	}

	/// Re-fetch positions, rebuild the derived state, and apply it when it actually changed.
	/// `force` bypasses the change-detection key (used when visibility flips, so snapshots are
	/// rebuilt after being dropped even though the underlying positions are unchanged).
	@MainActor
	private func refreshPositionState(force: Bool = false) {
		allLatestPositions = fetchLatestPositions()
		// Before the change check: links also change with signal and age, not just positions.
		// Filter, toggle, radio and appearance changes force it; otherwise every 15 s is enough.
		if force || Date().timeIntervalSince(lastLinkRefresh) >= Self.linkRefreshInterval {
			rebuildLinkContent()
		}
		let state = visiblePositionState
		guard force || state.key != appliedPositionStateKey else { return }
		appliedPositionStateKey = state.key
		refreshVisiblePositionSnapshots(from: state.positions)
		syncFallbackLocation()
		decodeOfflineIfVisible()
		updateContoursIfNeeded()
	}

	/// Enabled saved routes drawn as polylines + start/finish markers (parity with the old map).
	@Query(filter: #Predicate<RouteEntity> { $0.enabled == true }, sort: \RouteEntity.name)
	private var routes: [RouteEntity]

	/// Saved waypoints, shown as tappable markers (tap -> form; long-press empty map -> create).
	@Query private var allWaypoints: [WaypointEntity]

	/// Positions filtered once per render using the full NodeFilterParameters.
	private func filteredPositions(from positions: [PositionEntity]) -> [PositionEntity] {
		let searchText = filters.searchText.lowercased()
		let onlineThreshold = filters.isOnline ? Date().addingTimeInterval(-7_200) : nil
		let distanceBounds = filters.currentDistanceBounds
		return positions.filter { position in
			guard let node = position.nodePosition else { return false }
			return filters.matches(
				node,
				latestPosition: position,
				normalizedSearchText: searchText,
				onlineThreshold: onlineThreshold,
				distanceBounds: distanceBounds
			)
		}
	}

	/// Keep the detached map window fully populated while still starving the
	/// main tabbed Mesh Map when it is off-screen.
	///
	/// Also drop all map content while the app is backgrounded (both the tab and the detached
	/// window). Otherwise the per-node `MapCircle` overlays stay live and MapKit/VectorKit
	/// re-invalidates the whole overlay layer on `willEnterForeground`, which can spin at ~100%
	/// CPU. The map repopulates on the next foreground.
	private var isMapVisible: Bool {
		guard !accessoryManager.isInBackground else { return false }
		return showOpenWindowButton ? router.selectedTab == .map : true
	}

	/// Latest positions eligible for the mesh map. When "Precise Locations Only" is enabled, drop
	/// reduced-precision positions (the same range `rebuildOverlays` draws the translucent precision
	/// circle for) so the imprecise pins and their circles hide together.
	private var mapEligiblePositions: [PositionEntity] {
		guard preciseLocationsOnly else { return allLatestPositions }
		return allLatestPositions.filter { !$0.isReducedPrecision }
	}

	/// Positions actually passed to the map — empty when the tab is off-screen
	/// so MapKit drops its annotation view trees and reduces memory.
	private var visiblePositions: [PositionEntity] {
		guard isMapVisible else { return [] }

		let eligiblePositions = mapEligiblePositions
		guard let visibleRegion else {
			guard filters.isFiltering || !filters.searchText.isEmpty else {
				return densityLimitedPositions(eligiblePositions)
			}
			return densityLimitedPositions(filteredPositions(from: eligiblePositions))
		}
		let positionsInRegion = eligiblePositions.filter { $0.isInMapRegion(visibleRegion, paddingMultiplier: 1.4) }
		// MapKit can briefly report a stale/empty camera region while restoring
		// the tab or handling deep links. Never blank all pins because of that.
		let positions = positionsInRegion.isEmpty ? eligiblePositions : positionsInRegion
		guard filters.isFiltering || !filters.searchText.isEmpty else {
			return densityLimitedPositions(positions)
		}
		return densityLimitedPositions(filteredPositions(from: positions))
	}

	private var visiblePositionState: MeshMapVisiblePositionState {
		let positions = visiblePositions
		var key = Int64(positions.count)
		if let visibleRegion {
			combine(&key, Int64((visibleRegion.center.latitude * 10_000).rounded(.towardZero)))
			combine(&key, Int64((visibleRegion.center.longitude * 10_000).rounded(.towardZero)))
			combine(&key, Int64((visibleRegion.span.latitudeDelta * 10_000).rounded(.towardZero)))
			combine(&key, Int64((visibleRegion.span.longitudeDelta * 10_000).rounded(.towardZero)))
		}
		combine(&key, filterRefreshKey)
		// Hash EVERY visible position: since the throttled refresh, this key is the only gate for
		// snapshot/overlay rebuilds, and a truncated sample would leave pins beyond it permanently
		// stale when a node moves without changing the set's count or ordering.
		for position in positions {
			combine(&key, Int64(truncatingIfNeeded: position.persistentModelID.hashValue))
			combine(&key, Int64(position.latitudeI))
			combine(&key, Int64(position.longitudeI))
			combine(&key, Int64(position.precisionBits))
		}
		return MeshMapVisiblePositionState(positions: positions, key: key)
	}

	/// Apple basemap type + controls fed to ClusterMapView.
	private var clusterConfiguration: ClusterMapConfiguration {
		ClusterMapConfiguration(
			layer: selectedMapLayer == .offline ? .standard : selectedMapLayer,
			showsTraffic: showTraffic,
			showsPointsOfInterest: showPointsOfInterest,
			showsUserLocation: showUserLocation && isMapVisible,
			controlsBottomInset: 32   // clear of the map's Legal and Maps marks in the bottom-leading corner
		)
	}

	/// All downloaded regions to render when offline tiles are enabled (pruned to on-disk regions at
	/// load). Empty when offline tiles are off or nothing is downloaded.
	private var offlineRegions: [OfflineMapRegion] {
		shouldRenderOfflineMaps ? offlineMapManager.regions : []
	}

	/// A saved map is shown whenever the user enabled it, or temporarily when iOS reports that no
	/// network route is usable. The temporary fallback never writes the user's saved preference.
	private var shouldRenderOfflineMaps: Bool {
		OfflineMapFallbackPolicy.shouldRenderOfflineMaps(
			userEnabled: enableOfflineTiles,
			hasSavedMaps: !offlineMapManager.regions.isEmpty,
			networkAvailable: offlineMapConnectivity.isNetworkAvailable
		)
	}

	/// Coverage box for each downloaded region (accent borders + capsules). Basemap
	/// boxes show once vectors load; regions with terrain also show whenever a
	/// terrain layer is on — hillshade and contours draw over Apple maps even with
	/// the offline tiles toggle off, and the box must match what actually renders.
	private var offlineCoverageAreas: [GeoBounds] {
		// Only regions with a map file; a terrain-only one is boxed below, when its layer is on.
		var boxed = offlineVectors.isAvailable || !offlineRasterOverlays.isEmpty ? offlineRegions.filter { $0.hasBasemap } : []
		if showHillshade || showContours {
			for region in offlineMapManager.regions
			where region.terrain != nil && !boxed.contains(where: { $0.id == region.id }) {
				boxed.append(region)
			}
		}
		return boxed.map { $0.bounds }
	}
	/// Cheap change-detector for the route set (drives rebuildRouteContent via onChange).
	/// Change-detector for the waypoint set (rebuild markers on add/remove/move/icon change).
	private var waypointsKey: String {
		// Includes `name` and `expire`: both are now rendered directly from the snapshot (the map
		// pin and the coincident-item picker), so a rename or an expiry must change this key to
		// trigger rebuildWaypointItems() — otherwise a stale name / an expired-but-still-tappable
		// waypoint would linger until some unrelated field changed.
		allWaypoints.map { "\($0.id)|\($0.name ?? "")|\($0.icon)|\($0.latitudeI)|\($0.longitudeI)|\($0.geofenceRadius)|\($0.hasBoundingBox ? 1 : 0)|\($0.boundingBoxLatitudeNorthI)|\($0.boundingBoxLatitudeSouthI)|\($0.boundingBoxLongitudeEastI)|\($0.boundingBoxLongitudeWestI)|\($0.expire?.timeIntervalSinceReferenceDate ?? 0)" }.joined(separator: ",")
	}
	private var routesKey: String {
		routes.map { "\($0.color)|\($0.locations.count)" }.joined(separator: ",")
	}
	/// True when the visible set is crowded -> draw lightweight dot pins instead of full pins.
	private var isDense: Bool { visiblePositionSnapshots.count > 500 }

	/// The map itself, extracted from `body` so the big generic expression type-checks on its own.
	@ViewBuilder private var meshClusterMapView: some View {
		ClusterMapView(
				items: combinedMapItems,
				coordinate: { $0.coordinate },
				region: $visibleRegion,
				cameraCommand: cameraCommand,
				clustering: enableMapClustering,
				onSelect: { item in presentItemSelection(for: item) },
				onColocatedStack: { items in
					// Coincident stack that zoom-to-fit can't separate -> let the user pick an item by name.
					presentColocatedStack(items)
				},
				configuration: clusterConfiguration,
				overlays: combinedMapOverlays(),
				coverageAreas: isMapVisible ? offlineCoverageAreas : [],
				decorations: combinedMapDecorations(),
				onMapLongPress: { coordinate in beginNewWaypoint(at: coordinate) },
				onMapCreated: { flyover.mapView = $0 },
				suppressRegionUpdates: flyover.isFlying
			) { item in
				switch item {
				case let .node(snapshot):
					MeshMapMKNodePin(nodeNum: snapshot.nodeNum, shortName: snapshot.shortName, isOnline: snapshot.isOnline, calculatedDelay: snapshot.calculatedDelay, dense: isDense)
						.equatable()
				case let .waypoint(waypoint):
					// Distinct waypoint glyph when not clustered (matches the map legend's orange circle).
					CircleText(text: waypoint.icon, color: .orange, circleSize: 36)
				}
			}
	}

	/// Node position snapshots + waypoint snapshots merged into one clustering item list, so a waypoint
	/// and nearby nodes collapse into one numbered cluster pin (and waypoints cluster with each other).
	/// Empty off-screen so MapKit drops its annotation trees.
	private var combinedMapItems: [MeshMapItem] {
		guard isMapVisible else { return [] }
		var result = visiblePositionSnapshots.map { MeshMapItem.node($0) }
		if showWaypoints {
			result += waypointSnapshots.map { MeshMapItem.waypoint($0) }
		}
		return result
	}

	/// Banner shown while a trace route is drawn on the map, with controls to fly through and clear it.
	@ViewBuilder private var traceRouteBanner: some View {
		if let route = selectedTraceRoute {
			let fromName = getNodeInfo(id: route.fromNum, context: context)?.user?.shortName ?? route.fromNum.toHex()
			let toName = getNodeInfo(id: route.toNum, context: context)?.user?.shortName ?? route.toNum.toHex()
			let flyLegs = traceRouteFlyoverLegs(for: route)
			let hasFlyover = flyLegs.contains(where: { $0.count >= 2 })
			// Pause the flyover when live mesh traffic is high: the flythrough is an MKMapView camera
			// animation that competes with the SwiftUI re-renders ingestion drives, so it would stutter.
			let flyoverPaused = hasFlyover && accessoryManager.isHighMeshTraffic
			VStack(spacing: 6) {
				HStack(spacing: 10) {
					Image(systemName: "point.3.connected.trianglepath.dotted")
					Text("Trace Route: \(fromName) → \(toName)")
						.font(.callout)
						.fontWeight(.medium)
						.lineLimit(1)
					if hasFlyover {
						// Speed toggle: cycle 1× → 1.5× → 2× → 2.5× → 3× → 4× → 5×. Live-adjustable.
						Button {
							let steps: [Double] = [1, 1.5, 2, 2.5, 3, 4, 5]
							let next = (steps.firstIndex(of: flyover.speedMultiplier) ?? 0) + 1
							flyover.speedMultiplier = steps[next % steps.count]
						} label: {
							Text(String(format: "%g×", flyover.speedMultiplier))
								.font(.caption)
								.fontWeight(.semibold)
								.monospacedDigit()
								.frame(minWidth: 30)
						}
						.buttonStyle(.bordered)
						// Text(_:) localizes via the "Flyover speed %@" key; pass a language-agnostic "2×".
						.accessibilityLabel(Text("Flyover speed \(String(format: "%g×", flyover.speedMultiplier))"))
						Button {
							if flyover.isFlying {
								flyover.stop()
							} else if !flyoverPaused {
								// Guard as well as disable: never launch a doomed flyover under heavy traffic.
								flyover.start(legs: flyLegs)
							}
						} label: {
							Image(systemName: flyover.isFlying ? "stop.circle.fill" : "play.circle.fill")
								.foregroundStyle(flyover.isFlying ? Color.red : (flyoverPaused ? Color.secondary : Color.accentColor))
						}
						.buttonStyle(.plain)
						// Keep the stop button live so a running flyover can always be dismissed; only
						// block starting a new one while traffic is high.
						.disabled(flyoverPaused && !flyover.isFlying)
						.accessibilityLabel(flyover.isFlying ? Text("Stop flyover") : Text("Start flyover"))
						.accessibilityHint(flyoverPaused && !flyover.isFlying ? Text("Flyover paused — mesh traffic is high") : Text(verbatim: ""))
					}
					Button {
						clearTraceRoute()
					} label: {
						Image(systemName: "xmark.circle.fill")
							.foregroundStyle(.secondary)
					}
					.buttonStyle(.plain)
					.accessibilityLabel(String(localized: "Clear trace route", comment: "VoiceOver label for the clear trace route button"))
				}
				.padding(.horizontal, 14)
				.padding(.vertical, 8)
				.background(.thinMaterial, in: Capsule())

				if flyoverPaused {
					// Localized reason shown under the banner while the flyover is held back.
					Label("Flyover paused — mesh traffic is high", systemImage: "exclamationmark.triangle")
						.font(.caption2)
						.foregroundStyle(.secondary)
						.padding(.horizontal, 12)
						.padding(.vertical, 4)
						.background(.thinMaterial, in: Capsule())
						.transition(.opacity)
				}
			}
			.padding(.top, 8)
			.animation(.default, value: flyoverPaused)
		}
	}

	/// The map + its sheets + the bottom button bar, split out of `body` so the long modifier
	/// chain type-checks in pieces (the whole thing in one `body` exceeded the solver budget).
	@ViewBuilder private var mapWithSheets: some View {
		meshClusterMapView
			.ignoresSafeArea()
			.overlay(alignment: .top) { traceRouteBanner }
			.onChange(of: accessoryManager.isHighMeshTraffic) { _, isHigh in
				// Traffic has been high for a sustained window (the monitor debounces this) — stop an
				// in-flight flyover so it doesn't grind. The play button's disable + start guard keep it
				// from relaunching until the rate settles back below the resume watermark.
				if isHigh && flyover.isFlying {
					Logger.services.info("🛰️ Pausing trace-route flyover: sustained high mesh traffic")
					flyover.stop()
				}
			}
				.hostedSheet(item: $selectedNode) { selection in
					if let node = getNodeInfo(id: selection.id, context: context) {
						SheetNavigationStack {
							NodeDetail(node: node, nodeNum: selection.id, showMapLink: false)
								.trackScreen(.nodeDetail)
								.sheetCloseButton()
						}
						.presentationDetents([.large])
						#if !targetEnvironment(macCatalyst)
						.presentationDragIndicator(.visible)
						#endif
					}
				}
				.hostedSheet(item: $colocatedStack, onDismiss: {
					// Open the chosen item only after the picker has fully dismissed, so the two
					// sheets don't fight over presentation.
					if let selection = pendingColocatedSelection {
						pendingColocatedSelection = nil
						open(selection)
					}
				}) { stack in
					SheetNavigationStack {
						List(stack.items) { item in
							Button {
								pendingColocatedSelection = item
								colocatedStack = nil
							} label: {
								colocatedRow(for: item)
							}
							.buttonStyle(.plain)
						}
						.navigationTitle(String.localizedStringWithFormat("Select an Item (%@)".localized, String(stack.items.count)))
						#if !targetEnvironment(macCatalyst)
						.navigationBarTitleDisplayMode(.inline)
						#endif
						.toolbar {
							ToolbarItem(placement: .cancellationAction) {
								Button {
									colocatedStack = nil
								} label: {
									Image(systemName: "xmark")
								}
								.accessibilityLabel(String(localized: "Cancel", comment: "VoiceOver: dismiss the map item disambiguation picker"))
							}
						}
					}
					.trackScreen(.mapItemPicker)
					.presentationDetents([.medium, .large])
					#if !targetEnvironment(macCatalyst)
					.presentationDragIndicator(.visible)
					#endif
				}
				.hostedSheet(item: $selectedWaypoint) { selection in
					WaypointForm(waypoint: selection)
						.environmentObject(accessoryManager)
						.trackScreen(.waypoint)
						.presentationDetents([.large]) // full screen
						#if !targetEnvironment(macCatalyst)
						.presentationDragIndicator(.visible)
						#endif
				}
				.hostedSheet(item: $editingWaypoint) { selection in
					WaypointForm(waypoint: selection, editMode: true)
						.environmentObject(accessoryManager)
						.trackScreen(.waypoint)
						.presentationDetents([.large])
						#if !targetEnvironment(macCatalyst)
						.presentationDragIndicator(.visible)
						#endif
				}

				.hostedSheet(isPresented: $editingSettings) {
					MapSettingsForm(traffic: $showTraffic, pointsOfInterest: $showPointsOfInterest, mapLayer: $selectedMapLayer, meshMap: $isMeshMap, enabledOverlayConfigs: $enabledOverlayConfigs)
				}
				.onChange(of: router.mapState) {
					guard case .map = router.selectedTab else { return }
					applyTraceRouteSelection()
					consumeCoverageEstimateState()
					// TODO: handle deep link for waypoints
				}
				.onChange(of: selectedMapLayer) { _, newMapLayer in
					switch selectedMapLayer {
					case .standard:
						UserDefaults.mapLayer = newMapLayer
						mapStyle = MapStyle.standard(elevation: .realistic, pointsOfInterest: showPointsOfInterest ? .all : .excludingAll, showsTraffic: showTraffic)
					case .hybrid:
						UserDefaults.mapLayer = newMapLayer
						mapStyle = MapStyle.hybrid(elevation: .realistic, pointsOfInterest: showPointsOfInterest ? .all : .excludingAll, showsTraffic: showTraffic)
					case .satellite:
						UserDefaults.mapLayer = newMapLayer
						mapStyle = MapStyle.imagery(elevation: .realistic)
					case .offline:
						return
					}
				}
				.hostedSheet(isPresented: $editingFilters) {
					NodeListFilter(
						filterTitle: "Map Filters",
						filters: filters
					)
				}
				.hostedSheet(isPresented: $showLegend) {
					MapLegend(isMeshMap: true)
						.trackScreen(.mapLegend)
						.presentationDetents([.large])
						.presentationContentInteraction(.scrolls)
						#if !targetEnvironment(macCatalyst)
						.presentationDragIndicator(.visible)
						#endif
						.presentationBackgroundInteraction(.enabled(upThrough: .medium))
				}
				.hostedSheet(item: $coverageSeed) { seed in
					CoverageEstimateForm(seed: seed, runner: coverageRunner)
						.trackScreen(.coverageEstimate)
						.presentationDetents([.large])
						#if !targetEnvironment(macCatalyst)
						.presentationDragIndicator(.visible)
						#endif
				}
				.overlay(alignment: .bottomTrailing) {
					MapControlBar {
						#if os(visionOS)
						if supportsMultipleWindows {
							Button(action: {
								openWindow(id: SpatialMapScene.id, value: SpatialMapSceneKey.shared)
							}) {
								Image("custom.map.wheel")
							}
							.accessibilityLabel(String(localized: "Open 3D map", comment: "VoiceOver label for the button that opens the spatial map volume"))
							.accessibilityHint(String(localized: "Shows the mesh on a terrain model in a volume.", comment: "VoiceOver hint for the button that opens the spatial map volume"))
						}
						#endif
						Button(action: {
							presentCoverageEstimateFromMap()
						}) {
							Image("custom.radio.tower")
						}
						.accessibilityLabel(String(localized: "Estimate coverage", comment: "VoiceOver label for the coverage estimate button"))
						.accessibilityHint(String(localized: "Runs a Site Planner coverage estimate and adds it to the map.", comment: "VoiceOver hint for the coverage estimate button"))
						Button(action: {
							withAnimation {
								editingFilters = !editingFilters
							}
						}) {
							Image(systemName: filters.isFiltering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
						}
						.accessibilityLabel(editingFilters ? String(localized: "Hide node filters", comment: "VoiceOver label to hide map node filters") : String(localized: "Show node filters", comment: "VoiceOver label to show map node filters"))
						.accessibilityHint(editingFilters ? String(localized: "Hides the node filter options.", comment: "VoiceOver hint to hide map node filters") : String(localized: "Shows the node filter options.", comment: "VoiceOver hint to show map node filters"))
						Button(action: {
							withAnimation {
								showLegend = !showLegend
							}
						}) {
							Image(systemName: showLegend ? "map.fill" : "map")
						}
						.accessibilityLabel(showLegend ? String(localized: "Hide map legend", comment: "VoiceOver label to hide the map legend") : String(localized: "Show map legend", comment: "VoiceOver label to show the map legend"))
						.accessibilityHint(showLegend ? String(localized: "Hides the map legend.", comment: "VoiceOver hint to hide the map legend") : String(localized: "Shows the map legend.", comment: "VoiceOver hint to show the map legend"))
						Button(action: {
							withAnimation {
								editingSettings = !editingSettings
							}
						}) {
							Image(systemName: editingSettings ? "info.circle.fill" : "info.circle")
						}
						.accessibilityLabel(editingSettings ? String(localized: "Hide map settings", comment: "VoiceOver label to hide the map settings panel") : String(localized: "Show map settings", comment: "VoiceOver label to show the map settings panel"))
						.accessibilityHint(editingSettings ? String(localized: "Hides the map settings panel.", comment: "VoiceOver hint to hide the map settings panel") : String(localized: "Shows the map settings panel.", comment: "VoiceOver hint to show the map settings panel"))
					}
					.padding(.trailing, 12)
					// Level with the round buttons on the leading side.
					.padding(.bottom, 32)
				}
	}

	/// Split across several properties on purpose: as one expression this chain of
	/// 13 modifiers sat at the type-checker's time limit, so CI flipped between
	/// passing and "unable to type-check this expression in reasonable time" on
	/// identical code. Each piece now infers on its own and stays well clear.
	var body: some View {
		mapWithStateHooks
			.onChange(of: regionRefreshKey) {
				// Pan/zoom settled: re-filter to the new region now; the state key dedupes
				// the rebuild when the visible set is unchanged.
				refreshPositionState()
				// Contours track the CAMERA, not the node set — regenerate here directly,
				// or panning with an unchanged visible node set never updates them
				// (refreshPositionState early-returns before its contour call).
				updateContoursIfNeeded()
				// Remember where the user is looking so the map reopens here next launch.
				persistVisibleRegion()
			}
			.onChange(of: accessoryManager.activeDeviceNum) {
				syncFallbackLocation()
				rebuildLinkContent()
			}
			.onChange(of: accessoryManager.isInBackground) {
				// Foreground/background flips isMapVisible; refresh so the overlay-bearing
				// snapshots are dropped when backgrounded and rebuilt when foregrounded.
				refreshPositionState(force: true)
			}
			.onChange(of: coverageRunner.importedResult) { _, result in
				guard let result else { return }
				applyImportedCoverage(result)
			}
			.onAppear {
				UIApplication.shared.isIdleTimerDisabled = true
				syncFallbackLocation()
				refreshMapWindowOpenState()
				consumeCoverageEstimateState()
			// Initialize enabled overlay configs with all active files
			// Migrate the legacy `.offline` base layer to the new independent offline-tiles overlay.
			if selectedMapLayer == .offline {
				selectedMapLayer = .standard
				enableOfflineTiles = true
			}
			let activeFiles = GeoJSONOverlayManager.shared.getUploadedFilesWithState().filter { $0.isActive }
			enabledOverlayConfigs = Set(activeFiles.map { $0.id })
			rebuildWaypointItems()
			rebuildGeoJSONOverlays()
			rebuildRouteContent()
			applyTraceRouteSelection()
			offlineMapManager.loadIfNeeded()
			reloadOfflineSource()
			refreshTerrainSources()
			rebuildOfflineVectorOverlays()
			rebuildOfflineRasterOverlays()

			switch selectedMapLayer {
			case .standard:
				mapStyle = MapStyle.standard(elevation: .realistic, pointsOfInterest: showPointsOfInterest ? .all : .excludingAll, showsTraffic: showTraffic)
			case .hybrid:
				mapStyle = MapStyle.hybrid(elevation: .realistic, pointsOfInterest: showPointsOfInterest ? .all : .excludingAll, showsTraffic: showTraffic)
			case .satellite:
				mapStyle = MapStyle.imagery(elevation: .realistic)
			case .offline:
				mapStyle = MapStyle.hybrid(elevation: .realistic, pointsOfInterest: showPointsOfInterest ? .all : .excludingAll, showsTraffic: showTraffic)
			}
			refreshPositionState(force: true)
		}
		.onDisappear(perform: {
			UIApplication.shared.isIdleTimerDisabled = false
			GeoJSONOverlayManager.shared.clearCache()
			visiblePositionSnapshots = []
		})
		.onChange(of: router.selectedTab) { _, newTab in
			if newTab == .map {
				syncFallbackLocation()
				refreshMapWindowOpenState()
				UIApplication.shared.isIdleTimerDisabled = true
				refreshPositionState(force: true)
				applyTraceRouteSelection()
				consumeCoverageEstimateState()
			} else {
				flyover.stop(restoreCamera: false)
				UIApplication.shared.isIdleTimerDisabled = false
				GeoJSONOverlayManager.shared.clearCache()
				visiblePositionSnapshots = []
			}
		}
		.onReceive(NotificationCenter.default.publisher(for: NodeDisplayNameStore.didChangeNotification)) { _ in
			// Labels and the coincident picker's order come from display names.
			refreshPositionState(force: true)
		}
		.onReceive(NotificationCenter.default.publisher(for: Foundation.Notification.Name.mapDataFileDeleted)) { notification in
			if let deletedFileId = notification.object as? UUID {
				enabledOverlayConfigs.remove(deletedFileId)
			}
		}
		.onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
			refreshMapWindowOpenState()
		}
		.onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { _ in
			refreshMapWindowOpenState()
		}
	}

	private var mapWithStateHooks: some View {
		mapWithDataHooks
			.onChange(of: colorScheme) {
				rebuildHillshadeOverlay()
				rebuildTraceRouteContent()
				rebuildLinkContent()
			}
			.onChange(of: showDirectLinks) {
				rebuildLinkContent()
			}
			.onChange(of: offlineMapConnectivity.isNetworkAvailable) {
				rebuildAllMapContent()
			}
			.onChange(of: overlayInputsKey) {
				rebuildAllMapContent()
			}
			.onChange(of: filterRefreshKey) {
				// Filter/search edits should reflect immediately, not on the next tick.
				refreshPositionState(force: true)
			}
	}

	private var mapWithDataHooks: some View {
		mapNavigation
			.task(id: isMapVisible) {
				// Throttled position refresh: re-derive the visible positions on a gentle
				// cadence instead of on every SwiftData write (see `allLatestPositions`).
				guard isMapVisible else { return }
				while !Task.isCancelled {
					refreshPositionState()
					try? await Task.sleep(for: .seconds(2))
				}
			}
			.onChange(of: offlineMapManager.regions) {
				reloadOfflineSource()
				rebuildOfflineRasterOverlays()
				refreshTerrainSources()
			}
			.onChange(of: hillshadeSkyOcclusion) {
				rebuildHillshadeOverlay()
			}
			.onChange(of: showHillshade) {
				rebuildHillshadeOverlay()
			}
			.task(id: isMapVisible && showWeatherRadar) {
				// Fetch the radar again each refresh period while it's on screen.
				guard isMapVisible, showWeatherRadar else {
					weatherRadarOverlay = nil
					return
				}
				while !Task.isCancelled {
					// Checked each time, so the radar follows the phone in and out of coverage.
					await weatherRadarAvailability.refresh()
					weatherRadarOverlay = weatherRadarAvailability.isOffered
						? WeatherRadarTileOverlay(refreshPeriod: WeatherRadar.refreshPeriod())
						: nil
					let next = Double(WeatherRadar.refreshPeriod() + 1) * WeatherRadar.refreshInterval
					try? await Task.sleep(for: .seconds(max(1, next - Date.now.timeIntervalSince1970)))
				}
			}
			.onChange(of: showContours) {
				updateContoursIfNeeded()
			}
	}

	private var mapNavigation: some View {
		NavigationStack {
			ZStack {
			mapWithSheets
			}
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					MeshtasticLogo()
				}
				// The window button and the indicator are separate items, so each gets its own
				// glass. In one item they shared a single circle on the open iPhone Duo, too
				// small for both.
				if supportsMultipleWindows && showOpenWindowButton && !isMapWindowOpen {
					ToolbarItem(placement: .topBarTrailing) {
						Button {
							if router.selectedTab == .map {
								router.selectedTab = .nodes
							}
							openWindow(id: "meshmap-window")
							isMapWindowOpen = true
						} label: {
							Image(systemName: "macwindow.badge.plus")
						}
						.accessibilityLabel(String(localized: "Open map in new window", comment: "VoiceOver label for the open map in a new window button"))
					}
				}
				ToolbarItem(placement: .topBarTrailing) {
					ConnectedDevice(deviceConnected: accessoryManager.isConnected, name: accessoryManager.activeConnection?.device.shortName ?? "?")
				}
			}
			.toolbarBackground(.hidden, for: .navigationBar)
		}
	}

	/// A successful import turns on the overlay master toggle, enables the imported file's config,
	/// refreshes the styled overlays, and recenters the map on the transmitter.
	private func applyImportedCoverage(_ result: CoverageEstimateResult) {
		GeoJSONOverlayManager.shared.clearCache()
		mapOverlaysEnabled = true
		// Resync from the store rather than just inserting: the import deactivated
		// older Site Planner files, so their overlays leave the map with this render.
		enabledOverlayConfigs = Set(
			GeoJSONOverlayManager.shared.getUploadedFilesWithState().filter { $0.isActive }.map(\.id)
		)
		rebuildGeoJSONOverlays()
		cameraCommand = ClusterMapCameraCommand(
			id: UUID(),
			region: coverageRegion(for: result),
			animated: true
		)
	}

	/// Frame the map on the imported coverage: fit its bounding box with padding so the whole
	/// overlay is visible with breathing room. Falls back to a fixed span around the transmitter
	/// when the GeoJSON yielded no bounds.
	private func coverageRegion(for result: CoverageEstimateResult) -> MKCoordinateRegion {
		guard let box = result.boundingBox else {
			return MKCoordinateRegion(
				center: result.coordinate,
				span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
			)
		}
		let padding = 1.3 // ~15% margin on each side
		let center = CLLocationCoordinate2D(
			latitude: (box.minLatitude + box.maxLatitude) / 2,
			longitude: (box.minLongitude + box.maxLongitude) / 2
		)
		let span = MKCoordinateSpan(
			latitudeDelta: min(max((box.maxLatitude - box.minLatitude) * padding, 0.01), 180),
			longitudeDelta: min(max((box.maxLongitude - box.minLongitude) * padding, 0.01), 360)
		)
		return MKCoordinateRegion(center: center, span: span)
	}

	/// The connected radio's LoRa config, used to prefill frequency / power / sensitivity.
	private var connectedLoRaConfig: LoRaConfigEntity? {
		guard let num = accessoryManager.activeDeviceNum else { return nil }
		return getNodeInfo(id: num, context: context)?.loRaConfig
	}

	/// The connected radio's primary channel name (for the firmware-accurate frequency-slot hash).
	private var connectedPrimaryChannelName: String {
		guard let num = accessoryManager.activeDeviceNum,
			  let node = getNodeInfo(id: num, context: context) else { return "LongFast" }
		if let primary = node.myInfo?.channels.first(where: { $0.index == 0 || $0.role == 1 }),
		   let name = primary.name, !name.isEmpty {
			return name
		}
		if node.loRaConfig?.usePreset == false { return "Custom" }
		let preset = ModemPresets(rawValue: Int(node.loRaConfig?.modemPreset ?? 0)) ?? .longFast
		return preset.androidChannelName
	}

	/// Open the estimate form from the map toolbar, prefilled from the connected radio and located at
	/// the current map centre (falling back to device / connected-device GPS).
	private func presentCoverageEstimateFromMap() {
		let center = visibleRegion?.center
		let coordinate = center ?? LocationsHandler.currentLocation ?? activeDeviceCoordinate
		let params = SitePlannerParameters.prefilled(
			name: "",
			coordinate: coordinate,
			loRaConfig: connectedLoRaConfig,
			primaryChannelName: connectedPrimaryChannelName
		)
		coverageSeed = CoverageEstimateSeed(parameters: params, nodeCoordinate: nil, mapCenter: center)
	}

	/// Consume a `.coverageEstimate` map-state hand-off. Called from `onChange(of: router.mapState)`,
	/// `onChange(of: router.selectedTab)`, and `onAppear` — mirroring `applyTraceRouteSelection` — so a
	/// hand-off from node detail isn't dropped when the Map tab mounts fresh and misses the change.
	private func consumeCoverageEstimateState() {
		guard case .map = router.selectedTab else { return }
		if case let .coverageEstimate(nodeNum)? = router.mapState {
			presentCoverageEstimate(forNode: nodeNum)
		}
	}

	/// Open the estimate form for a specific node (node-detail handoff), prefilled from the connected
	/// radio and located at the node's latest position, and recenter the map on it. Consumes the
	/// `.coverageEstimate` map state.
	private func presentCoverageEstimate(forNode nodeNum: Int64) {
		defer { router.mapState = nil }
		guard let node = getNodeInfo(id: nodeNum, context: context) else { return }
		let position = node.latestPosition
		let coordinate = position?.nodeCoordinate
		// 0 is the firmware's "no altitude" sentinel.
		let altitude = position.flatMap { $0.altitude != 0 ? Double($0.altitude) : nil }
		let name = node.user?.displayLongName ?? node.user?.shortName ?? ""
		let params = SitePlannerParameters.prefilled(
			name: name,
			coordinate: coordinate,
			loRaConfig: connectedLoRaConfig,
			primaryChannelName: connectedPrimaryChannelName
		)
		coverageSeed = CoverageEstimateSeed(parameters: params, nodeCoordinate: coordinate, nodeAltitude: altitude, mapCenter: visibleRegion?.center, nodeNum: nodeNum)
		if let coordinate {
			cameraCommand = ClusterMapCameraCommand(
				id: UUID(),
				region: MKCoordinateRegion(
					center: coordinate,
					span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
				),
				animated: true
			)
		}
	}

	private func refreshMapWindowOpenState() {
		// One primary app window plus one detached window means > 1 attached scenes.
		let attachedScenes = UIApplication.shared.connectedScenes.filter { $0.activationState != .unattached }
		isMapWindowOpen = attachedScenes.count > 1
	}

	/// Quantized camera key so `.onChange` can react to pan/zoom settles even though
	/// `MKCoordinateRegion` isn't `Equatable`. Same quantization the position-state key uses.
	private var regionRefreshKey: Int64 {
		var key: Int64 = 0
		if let visibleRegion {
			combine(&key, Int64((visibleRegion.center.latitude * 10_000).rounded(.towardZero)))
			combine(&key, Int64((visibleRegion.center.longitude * 10_000).rounded(.towardZero)))
			combine(&key, Int64((visibleRegion.span.latitudeDelta * 10_000).rounded(.towardZero)))
			combine(&key, Int64((visibleRegion.span.longitudeDelta * 10_000).rounded(.towardZero)))
		}
		return key
	}

	private var filterRefreshKey: Int64 {
		var key: Int64 = 0
		combine(&key, preciseLocationsOnly ? 1 : 0)
		combine(&key, stableStringKey(filters.searchText.lowercased()))
		combine(&key, filters.isOnline ? 1 : 0)
		combine(&key, filters.hidesUnheardOnCurrentLora ? 1 : 0)
		combine(&key, filters.isSigned ? 1 : 0)
		combine(&key, filters.isPkiEncrypted ? 1 : 0)
		combine(&key, filters.isFavorite ? 1 : 0)
		combine(&key, filters.isIgnored ? 1 : 0)
		combine(&key, filters.isEnvironment ? 1 : 0)
		combine(&key, filters.distanceFilter ? 1 : 0)
		combine(&key, Int64(filters.maxDistance.rounded(.towardZero)))
		combine(&key, Int64(filters.hopsAway.rounded(.towardZero)))
		combine(&key, filters.roleFilter ? 1 : 0)
		for role in filters.deviceRoles.sorted() {
			combine(&key, Int64(role))
		}
		combine(&key, filters.viaLora ? 1 : 0)
		combine(&key, filters.viaMqtt ? 1 : 0)
		return key
	}

	/// Route a tapped marker to its detail, or — when other visible markers (nodes and/or waypoints)
	/// sit on (nearly) the same point — to the disambiguation picker. MapKit only forms
	/// `MKClusterAnnotation`s (which drive `onColocatedStack`) when clustering is enabled, so with
	/// clustering OFF a tap can land on a fully-occluded stack; without this the covered markers would
	/// be permanently untappable. Detecting coincident siblings here keeps every stacked marker
	/// reachable regardless of the clustering setting.
	private func presentItemSelection(for item: MeshMapItem) {
		// De-dupe by identity before deciding: two coincident node snapshots that share a num (e.g.
		// positions whose node is nil, both 0) are one selectable item, not a two-row picker.
		let coincident = MeshMapItem.dedupedSortedForPicker(
			MeshMapItem.colocated(
				with: item,
				in: combinedMapItems,
				withinMeters: MapColocation.spreadMeters
			)
		)
		if coincident.count > 1 {
			presentColocatedStack(coincident)
		} else {
			open(item)
		}
	}

	/// Present the colocated disambiguation picker for a set of coincident items. De-dupes by identity
	/// first: the picker's `List` is keyed on `MeshMapItem.ID`, so duplicates would collide into
	/// duplicate List IDs and mis-render.
	private func presentColocatedStack(_ items: [MeshMapItem]) {
		selectedWaypoint = nil
		editingWaypoint = nil
		colocatedStack = ColocatedMapStack(items: MeshMapItem.dedupedSortedForPicker(items))
	}

	/// The disambiguation-picker row for one map item: the standard node cell for nodes (matching the
	/// Nodes tab) or a waypoint's emoji + name for waypoints (matching the map pin / legend).
	@ViewBuilder
	private func colocatedRow(for item: MeshMapItem) -> some View {
		switch item {
		case let .node(snapshot):
			// Reuse the standard node-list cell so the picker matches the Nodes tab. Fall back to the
			// snapshot's name if the live node was pruned between the tap and the sheet appearing.
			if let node = getNodeInfo(id: snapshot.nodeNum, context: context) {
				NodeListItem(
					node: node,
					isDirectlyConnected: snapshot.nodeNum == accessoryManager.activeDeviceNum,
					connectedNode: accessoryManager.activeConnection?.device.num ?? -1
				)
			} else {
				Text(snapshot.longName)
			}
		case let .waypoint(waypoint):
			Label {
				Text(waypoint.name)
			} icon: {
				CircleText(text: waypoint.icon, color: .orange, circleSize: 28)
			}
		}
	}

	/// Open a tapped/picked map item: node detail for nodes, the waypoint form for waypoints.
	private func open(_ item: MeshMapItem) {
		switch item {
		case let .node(snapshot): selectNode(snapshot.nodeNum)
		case let .waypoint(waypoint): openWaypoint(id: waypoint.id)
		}
	}

	/// Open a single node's detail sheet, clearing any in-flight waypoint selection first.
	private func selectNode(_ nodeNum: Int64) {
		selectedWaypoint = nil
		editingWaypoint = nil
		selectedNode = MeshMapSelectedNode(id: nodeNum)
	}

	/// Open a waypoint's form — the same path a direct waypoint-marker tap takes — resolving the
	/// backing entity from the snapshot id. No-op if the waypoint was pruned since the snapshot built.
	private func openWaypoint(id: Int64) {
		guard let waypoint = waypointEntitiesByID[id] else { return }
		selectedNode = nil
		editingWaypoint = nil
		selectedWaypoint = waypoint
	}

		private func refreshVisiblePositionSnapshots(from positions: [PositionEntity]) {
			visiblePositionSnapshots = makePositionSnapshots(from: positions)
			frameInitialRegionIfNeeded()
			rebuildOverlays()
		}

	/// One-time initial camera framing. Centers on the phone's GPS (else the connected device's GPS,
	/// else the node centroid) and zooms out to fit nearby nodes -- capped at ~100 miles so we "start
	/// zoomed out but local." After it fires once the user drives the camera; we never re-frame, even
	/// as positions pour in.
	private func frameInitialRegionIfNeeded() {
		guard !didInitialFrame else { return }
		#if DEBUG
		// Coincident-node demo: frame tight on the seeded pins so the stack(s) fill the view without the
		// user having to pinch-zoom for a screenshot. Takes priority over the saved-region restore below
		// since a developer invoking this explicit QA mode wants the tight demo framing every time, not
		// whatever region happens to be saved from a previous session.
		if PerformanceSeedData.configuration?.style == .clusterDemo {
			let coords = mapEligiblePositions.compactMap { $0.nodeCoordinate ?? $0.fuzzedNodeCoordinate }
			if let center = coordinateCentroid(of: coords) {
				didInitialFrame = true
				let span = ClusterDemoSeed.frameSpanDegrees
				let region = MKCoordinateRegion(
					center: center,
					span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)
				)
				visibleRegion = region
				cameraCommand = ClusterMapCameraCommand(id: UUID(), region: region)
				return
			}
		}
		#endif
		// Restore the user's last-viewed region first: anyone who has ever moved the map reopens
		// exactly where they left it, with no dependence on GPS / connected device / node data at
		// launch. This is the only branch that resolves the reported cold-open (0,0) default for a
		// location-denied user with no positioned nodes -- and it consumes the one-shot, so the user
		// still owns the camera immediately afterward.
		if let saved = savedMapRegion {
			didInitialFrame = true
			visibleRegion = saved
			cameraCommand = ClusterMapCameraCommand(id: UUID(), region: saved)
			return
		}
		// Frame from the same set the map actually shows, so "Precise Locations Only" doesn't start
		// the camera centered on hidden reduced-precision nodes.
		let nodeCoords = mapEligiblePositions.compactMap { $0.nodeCoordinate ?? $0.fuzzedNodeCoordinate }
		guard let center = LocationsHandler.currentLocation ?? activeDeviceCoordinate ?? coordinateCentroid(of: nodeCoords) else {
			return // No GPS and no nodes yet -- try again on the next refresh.
		}
		// ~100 miles is about 1.45 deg latitude; floor ~20 miles so a lone node still starts zoomed out.
		let maxSpan = 1.45, minSpan = 0.30
		var maxLat = 0.0, maxLon = 0.0
		for coord in nodeCoords {
			maxLat = max(maxLat, abs(coord.latitude - center.latitude))
			maxLon = max(maxLon, abs(coord.longitude - center.longitude))
		}
		let latDelta = min(max(maxLat * 2.5, minSpan), maxSpan)
		let lonDelta = min(max(maxLon * 2.5, minSpan), maxSpan)
		didInitialFrame = true
		let region = MKCoordinateRegion(
			center: center,
			span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
		)
		// Seed `visibleRegion` so content filtering reflects the frame immediately, and emit the
		// one-shot command that actually moves the map (the only programmatic camera move we make).
		visibleRegion = region
		cameraCommand = ClusterMapCameraCommand(id: UUID(), region: region)
	}

	/// The persisted last-viewed camera region, or `nil` when nothing valid has been saved yet
	/// (fresh install, or a degenerate/near-global region we deliberately never store).
	private var savedMapRegion: MKCoordinateRegion? {
		let latDelta = savedRegionSpanLatitude, lonDelta = savedRegionSpanLongitude
		guard latDelta > 0, lonDelta > 0 else { return nil }
		let lat = savedRegionCenterLatitude, lon = savedRegionCenterLongitude
		guard lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) else {
			return nil
		}
		return MKCoordinateRegion(
			center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
			span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
		)
	}

	/// Persist the current camera region so the next launch reopens here. Deliberately skips the
	/// uninitialized/near-global region MapKit reports before the first real frame (its whole-world
	/// default approaches a 180-degree latitude span) so we never save the (0,0) cold-open we're
	/// fixing; genuine local pans/zooms always fall well under the guard.
	private func persistVisibleRegion() {
		guard let region = visibleRegion else { return }
		let latDelta = region.span.latitudeDelta, lonDelta = region.span.longitudeDelta
		guard latDelta > 0, latDelta < 90, lonDelta > 0, lonDelta < 180 else { return }
		let center = region.center
		guard center.latitude.isFinite, center.longitude.isFinite else { return }
		// Also reject MapKit's *intermediate* pre-interaction default, which parks a broad span on
		// (0,0). A wide region still centered at Null Island is the cold-open we're fixing -- never a
		// real data-driven frame (those are small-span) nor a user pan (whose center has moved off the
		// equator/prime meridian). A genuine local view near (0,0) is small-span and still saves.
		let nearNullIsland = abs(center.latitude) < 1 && abs(center.longitude) < 1
		guard !(nearNullIsland && (latDelta > 10 || lonDelta > 10)) else { return }
		savedRegionCenterLatitude = center.latitude
		savedRegionCenterLongitude = center.longitude
		savedRegionSpanLatitude = latDelta
		savedRegionSpanLongitude = lonDelta
	}

	/// Average of a coordinate list (nil when empty).
	private func coordinateCentroid(of coords: [CLLocationCoordinate2D]) -> CLLocationCoordinate2D? {
		guard !coords.isEmpty else { return nil }
		let lat = coords.reduce(0.0) { $0 + $1.latitude } / Double(coords.count)
		let lon = coords.reduce(0.0) { $0 + $1.longitude } / Double(coords.count)
		return CLLocationCoordinate2D(latitude: lat, longitude: lon)
	}

																/// Build user GeoJSON overlays: LineString/Polygon -> styled MKOverlay; Point -> a circle marker.
								/// Gated on the Map Overlays master toggle + the set of enabled uploaded files.
								/// Overlays passed to the map (empty off-screen so MapKit drops the trees). Built with += rather
								/// than a big `+` chain inside `body` so the SwiftUI type-checker doesn't time out.
								/// Single change-detector for everything that affects the vector overlays / markers, so one
								/// onChange rebuilds them all (keeps `body`'s modifier chain short enough to type-check).
								private var overlayInputsKey: String {
									var parts = [routesKey, waypointsKey]
									parts.append(showWaypoints ? "w1" : "w0")
									parts.append(showConvexHull ? "h1" : "h0")
									parts.append(mapOverlaysEnabled ? "o1" : "o0")
									parts.append(shouldRenderOfflineMaps ? "t1" : "t0")
									parts.append(colorScheme == .dark ? "d1" : "d0")
									parts.append(String(enabledOverlayConfigs.hashValue))
									parts.append(String(offlineVectors.revision))
									parts.append(selectedMapLayer == .hybrid ? "y1" : "y0")
									return parts.joined(separator: "|")
								}

								/// Rebuild every derived overlay/marker set (cheap; few items). Driven by overlayInputsKey.
								/// Re-bind the offline vector provider to the active archive (newest downloaded region, else the
								/// bundled demo) and decode it. Cheap no-op when the archive hasn't changed.
								private func reloadOfflineSource() {
									offlineVectors.reload(regions: offlineRegions)
									decodeOfflineIfVisible()
								}

								/// Decode the offline region ONLY when it's on/near screen (lazy) — avoids the upfront
								/// 48-tile decode when the map opens somewhere else. updateIfNeeded() decodes once.
								private func decodeOfflineIfVisible() {
									if offlineRegionOnScreen() { offlineVectors.updateIfNeeded() }
								}

								/// Whether ANY offline vector coverage box intersects the current (padded) viewport.
								private func offlineRegionOnScreen() -> Bool {
									guard shouldRenderOfflineMaps, let region = visibleRegion, !offlineVectors.coverageAreas.isEmpty else { return false }
									let latPad = region.span.latitudeDelta * 0.75, lonPad = region.span.longitudeDelta * 0.75
									let vMinLat = region.center.latitude - latPad, vMaxLat = region.center.latitude + latPad
									let vMinLon = region.center.longitude - lonPad, vMaxLon = region.center.longitude + lonPad
									return offlineVectors.coverageAreas.contains { bounds in
										bounds.minLat <= vMaxLat && bounds.maxLat >= vMinLat && bounds.minLon <= vMaxLon && bounds.maxLon >= vMinLon
									}
								}

								private func rebuildAllMapContent() {
									reloadOfflineSource()
									rebuildOfflineVectorOverlays()
									rebuildOfflineRasterOverlays()
									rebuildRouteContent()
									rebuildWaypointItems()
									rebuildGeoJSONOverlays()
									rebuildOverlays()
								}

								/// Terrain layer (spec 018): hillshade on standard/offline only; contours on
								/// every map type, imagery-legible color over hybrid/satellite.
								private var terrainOverlays: [ClusterMapOverlay] {
									var result: [ClusterMapOverlay] = []
									if showHillshade, selectedMapLayer == .standard || selectedMapLayer == .offline, let hillshadeOverlay {
										result.append(ClusterMapOverlay(id: "terrain-hillshade", overlay: hillshadeOverlay, style: ClusterMapOverlayStyle(level: .aboveRoads)))
									}
									if showContours, let geometry = terrainContours.geometry {
										let imagery = selectedMapLayer == .hybrid || selectedMapLayer == .satellite
										let minorColor = imagery ? UIColor.white.withAlphaComponent(0.55) : UIColor.brown.withAlphaComponent(0.45)
										let indexColor = imagery ? UIColor.white.withAlphaComponent(0.9) : UIColor.brown.withAlphaComponent(0.8)
										var minorStyle = ClusterMapOverlayStyle(strokeUIColor: minorColor, lineWidth: 1)
										minorStyle.level = .aboveRoads
										var indexStyle = ClusterMapOverlayStyle(strokeUIColor: indexColor, lineWidth: 1.8)
										indexStyle.level = .aboveRoads
										result.append(ClusterMapOverlay(id: "terrain-contours-minor-\(geometry.key.hashValue)", overlay: geometry.minorLines, style: minorStyle))
										result.append(ClusterMapOverlay(id: "terrain-contours-index-\(geometry.key.hashValue)", overlay: geometry.indexLines, style: indexStyle))
									}
									return result
								}

								/// NOAA radar over the lower 48, while it's on, offered, and there's a network to fetch it.
								private var weatherRadarOverlays: [ClusterMapOverlay] {
									guard showWeatherRadar, offlineMapConnectivity.isNetworkAvailable, let weatherRadarOverlay else { return [] }
									// On the hybrid map MapKit doesn't draw an above-roads tile overlay that goes past
									// zoom 12, so there the radar goes over the labels.
									let level: MKOverlayLevel = selectedMapLayer == .hybrid ? .aboveLabels : .aboveRoads
									return [ClusterMapOverlay(id: "weather-radar-\(ObjectIdentifier(weatherRadarOverlay).hashValue)", overlay: weatherRadarOverlay, style: ClusterMapOverlayStyle(level: level))]
								}

								/// Re-point the terrain store at downloaded terrain, then refresh dependents.
								private func refreshTerrainSources() {
									let sources = offlineMapManager.terrainSources()
									Task {
										await terrainContours.store.configure(sources: sources)
										await MainActor.run {
											terrainContours.invalidate()
											rebuildHillshadeOverlay()
											updateContoursIfNeeded()
										}
									}
								}

								private func rebuildHillshadeOverlay() {
									guard showHillshade else {
										hillshadeOverlay = nil
										return
									}
									hillshadeOverlay = HillshadeTileOverlay(
										store: terrainContours.store,
										darkAppearance: colorScheme == .dark,
										cacheDirectory: offlineMapManager.terrainHillshadeCacheDirectory(dark: colorScheme == .dark, skyOcclusion: hillshadeSkyOcclusion),
										skyOcclusion: hillshadeSkyOcclusion
									)
								}

								private func updateContoursIfNeeded() {
									guard showContours, isMapVisible, let region = visibleRegion else { return }
									terrainContours.update(region: region, metric: Locale.current.measurementSystem == .metric)
								}

								private func combinedMapOverlays() -> [ClusterMapOverlay] {
									guard isMapVisible else { return [] }
									// Hide the offline vector basemap while a trace route is shown (jump + flyover) so
									// MapKit doesn't re-rasterize all that geometry at the new region; restored on clear.
									var result = selectedTraceRoute != nil ? [] : offlineVectorOverlays
									result += offlineRasterOverlays
									result += routeOverlays
									result += tracerouteOverlays
									// Links are hidden while a trace route is shown so the two sets of
									// colored lines and pills can't be mixed up.
									if selectedTraceRoute == nil { result += linkOverlays }
									result += mapOverlays
									result += geoJSONOverlays
									result += geofenceOverlays
									result += terrainOverlays
									result += weatherRadarOverlays
									// On the hybrid map an imported raster map sits over the labels, so the contours,
									// links and images drawn under them come up to stay on top of it.
									if selectedMapLayer == .hybrid, !offlineRasterOverlays.isEmpty {
										result = result.map { $0.raisedOverRaster() }
									}
									return result
								}

								private func combinedMapDecorations() -> [ClusterMapDecoration] {
									guard isMapVisible else { return [] }
									var result = routeDecorations
									if selectedTraceRoute == nil { result += linkLabelDecorations }
									result += tracerouteDecorations
									result += traceRouteLabelDecorations
									result += geoJSONDecorations
									result += terrainLabelDecorations
									result += offlinePlaceLabelDecorations
									return result
								}

								/// Place and water names from the offline map, while it stands in for the Apple
								/// map with no network to draw Apple's names (display-only).
								private var offlinePlaceLabelDecorations: [ClusterMapDecoration] {
									guard shouldRenderOfflineMaps, !offlineMapConnectivity.isNetworkAvailable, selectedTraceRoute == nil,
										  let region = visibleRegion else { return [] }
									let dark = colorScheme == .dark
									let zoom = Double(TerrainContourProvider.zoomLevel(for: region))
									return OfflineMapLabels.visible(offlineVectors.labels, in: region, zoom: zoom).map { label in
										let style = SpatialOfflineLabels.style(for: label.kind)
										let halo = Color(SpatialOfflineLabels.haloColor(dark: dark))
										return ClusterMapDecoration(
											id: "offline-label-\(label.key)",
											coordinate: label.coordinate,
											content: AnyView(
												Text(verbatim: style.uppercase ? label.name.uppercased() : label.name)
													.font(Font(style.font))
													.kerning(style.kern)
													.foregroundColor(Color(SpatialOfflineLabels.textColor(for: label.kind, dark: dark)))
													.shadow(color: halo, radius: 1)
													.shadow(color: halo, radius: 1)
													.fixedSize()
													.allowsHitTesting(false)
											)
										)
									}
								}

								/// Elevation labels for the index contours (display-only).
								private var terrainLabelDecorations: [ClusterMapDecoration] {
									guard showContours, let geometry = terrainContours.geometry else { return [] }
									let imagery = selectedMapLayer == .hybrid || selectedMapLayer == .satellite
									let text: Color = imagery ? .white : Color(UIColor.brown)
									return geometry.labels.map { label in
										ClusterMapDecoration(
											id: "terrain-label-\(label.id)",
											coordinate: label.coordinate,
											content: AnyView(
												Text(label.text)
													.font(.caption2.weight(.semibold))
													.monospacedDigit()
													.foregroundColor(text)
													.padding(.horizontal, 4)
													.padding(.vertical, 1)
													.background(
														Capsule().fill(imagery ? Color.black.opacity(0.35) : Color(UIColor.systemBackground).opacity(0.75))
													)
													.allowsHitTesting(false)
											)
										)
									}
								}

								private func rebuildGeoJSONOverlays() {
						let key = "\(mapOverlaysEnabled)|\(enabledOverlayConfigs.hashValue)"
						guard key != lastGeoJSONKey else { return }
						lastGeoJSONKey = key
									guard mapOverlaysEnabled, !enabledOverlayConfigs.isEmpty else {
										if !geoJSONOverlays.isEmpty { geoJSONOverlays = [] }
										if !geoJSONDecorations.isEmpty { geoJSONDecorations = [] }
										return
									}
									// A layer can be tens of megabytes, so it loads off the main thread and the
									// overlays appear when it's ready. A newer change of layers outranks an older one.
									let configs = enabledOverlayConfigs
									Task { @MainActor in
										let content = await GeoJSONOverlayManager.shared.loadLayerContent(configs)
										guard lastGeoJSONKey == key else { return }
										applyGeoJSONContent(content)
									}
								}

								private func applyGeoJSONContent(_ content: GeoJSONLayerContent) {
									var overlays: [ClusterMapOverlay] = []
									var decorations: [ClusterMapDecoration] = []
									// Imported images go on first, and under the labels, so shapes and nodes stay readable.
									for ground in content.grounds {
										overlays.append(ClusterMapOverlay(
											id: "geojson-ground-\(ground.id)",
											overlay: ground.overlay,
											style: ClusterMapOverlayStyle(level: .aboveRoads)
										))
									}
									for styled in content.features {
										let stroke = styled.strokeStyle
										let style = ClusterMapOverlayStyle(
											strokeUIColor: UIColor(styled.strokeColor),
											fillUIColor: UIColor(styled.fillColor),
											lineWidth: stroke.lineWidth,
											lineDash: stroke.dash.isEmpty ? nil : stroke.dash.map { NSNumber(value: Double($0)) },
											lineCap: stroke.lineCap
										)
										if let overlay = styled.createOverlay() {
											overlays.append(ClusterMapOverlay(id: "geojson-\(styled.id)", overlay: overlay, style: style))
										} else {
											// Point yields one marker; MultiPoint yields one per sub-coordinate.
											let radius = styled.feature.markerRadius
											// A KMZ point that names an icon draws it, at the size the file asked for.
											let icon = styled.feature.importedIconPath.flatMap { content.icons[$0] }
											let iconSide = 32 * CGFloat(min(max(styled.feature.importedIconScale, 0.5), 3))
											for (index, coordinate) in styled.feature.markerCoordinates.enumerated() {
												let content: AnyView
												if let icon {
													content = AnyView(
														Image(uiImage: icon)
															.resizable()
															.scaledToFit()
															.frame(width: iconSide, height: iconSide)
													)
												} else {
													content = AnyView(
														Circle()
															.fill(styled.fillColor)
															.overlay(Circle().stroke(styled.strokeColor, style: stroke))
															.frame(width: radius * 2, height: radius * 2)
													)
												}
												decorations.append(ClusterMapDecoration(
													id: "geojson-pt-\(styled.id)-\(index)",
													coordinate: coordinate,
													content: content
												))
											}
										}
									}
									geoJSONOverlays = overlays
									geoJSONDecorations = decorations
								}

/// Build waypoint clustering items (orange emoji circle) from saved waypoints, plus the id -> entity
			/// lookup used to open a waypoint's form when its marker (or picker row) is tapped. As items —
			/// not standalone decorations — waypoints merge into node clusters and appear in the picker.
				private func rebuildWaypointItems() {
					let key = "\(showWaypoints)|\(waypointsKey)"
					guard key != lastWaypointKey else { return }
					lastWaypointKey = key
					guard showWaypoints else {
						if !waypointSnapshots.isEmpty { waypointSnapshots = [] }
						if !waypointEntitiesByID.isEmpty { waypointEntitiesByID = [:] }
						if !geofenceOverlays.isEmpty { geofenceOverlays = [] }
						return
					}
					let visibleWaypoints = allWaypoints.filter { $0.expire == nil || $0.expire! >= Date.now }
					geofenceOverlays = buildGeofenceOverlays(from: visibleWaypoints)
					var snapshots: [MeshMapWaypointSnapshot] = []
					var entitiesByID: [Int64: WaypointEntity] = [:]
					snapshots.reserveCapacity(visibleWaypoints.count)
					for waypoint in visibleWaypoints {
						let id = Int64(truncatingIfNeeded: waypoint.persistentModelID.hashValue)
						let icon = String(UnicodeScalar(Int(waypoint.icon)) ?? "📍")
						snapshots.append(MeshMapWaypointSnapshot(
							id: id,
							coordinate: waypoint.mapCoordinate,
							name: waypoint.name ?? "Dropped Pin",
							icon: icon
						))
						entitiesByID[id] = waypoint
					}
					waypointSnapshots = snapshots
					waypointEntitiesByID = entitiesByID
				}

				/// Build geofence overlays (radius circle + bounding-box rectangle) for any waypoint
				/// that defines a geofence.
				private func buildGeofenceOverlays(from waypoints: [WaypointEntity]) -> [ClusterMapOverlay] {
					var result: [ClusterMapOverlay] = []
					let style = ClusterMapOverlayStyle(
						strokeUIColor: UIColor.systemOrange,
						fillUIColor: UIColor.systemOrange.withAlphaComponent(0.12),
						lineWidth: 2
					)
					for waypoint in waypoints {
						let key = waypoint.persistentModelID.hashValue
						if waypoint.geofenceRadius > 0, let center = waypoint.waypointCoordinate {
							result.append(ClusterMapOverlay(
								id: "geofence-circle-\(key)",
								overlay: MKCircle(center: center, radius: CLLocationDistance(waypoint.geofenceRadius)),
								style: style
							))
						}
						if var corners = waypoint.boundingBoxCoordinates {
							result.append(ClusterMapOverlay(
								id: "geofence-box-\(key)",
								overlay: MKPolygon(coordinates: &corners, count: corners.count),
								style: style
							))
						}
					}
					return result
				}

				/// Long-press on empty map -> a new in-memory waypoint at that point, opening the edit form.
				private func beginNewWaypoint(at coordinate: CLLocationCoordinate2D) {
					let waypoint = WaypointEntity()
					waypoint.latitudeI = Int32(coordinate.latitude * 1e7)
					waypoint.longitudeI = Int32(coordinate.longitude * 1e7)
					waypoint.expire = Date.now.addingTimeInterval(60 * 480)
					waypoint.id = 0
					selectedNode = nil
					selectedWaypoint = nil
					editingWaypoint = waypoint
				}

/// Build route polylines (route color) + start (green) / finish (black) markers from the enabled
		/// saved routes. Stable objects, rebuilt only when `routesKey` changes so the diff is a no-op.
		private func rebuildRouteContent() {
			guard routesKey != lastRouteKey else { return }
			lastRouteKey = routesKey
			var overlays: [ClusterMapOverlay] = []
			var decorations: [ClusterMapDecoration] = []
			for route in routes {
				let coords = route.locations.compactMap { $0.locationCoordinate }
				guard coords.count >= 2 else { continue }
				let key = route.persistentModelID.hashValue
				var line = coords
				overlays.append(ClusterMapOverlay(
					id: "route-\(key)",
					overlay: MKPolyline(coordinates: &line, count: line.count),
					style: ClusterMapOverlayStyle(strokeUIColor: UIColor(hex: UInt32(route.color)), fillUIColor: nil, lineWidth: 3, lineCap: .round)
				))
				if let start = coords.first {
					decorations.append(ClusterMapDecoration(id: "route-start-\(key)", coordinate: start,
					                                        content: AnyView(RouteEndpointMarker(color: .green))))
				}
				if let finish = coords.last {
					decorations.append(ClusterMapDecoration(id: "route-finish-\(key)", coordinate: finish,
					                                        content: AnyView(RouteEndpointMarker(color: .black))))
				}
			}
			routeOverlays = overlays
			routeDecorations = decorations
		}

	/// Resolve the trace route requested via `router.mapState` (a `meshtastic:///map?tracerouteId=`
	/// deep link), draw it, and frame the camera around it. Clears any drawn route when the map
	/// state moves elsewhere.
	private func applyTraceRouteSelection() {
		guard case .map = router.selectedTab else { return }
		if case let .traceRoute(id)? = router.mapState {
			let isNewSelection = selectedTraceRoute?.id != id
			if isNewSelection {
				selectedTraceRoute = getTraceRoute(id: id, context: context)
			}
			rebuildTraceRouteContent()
			frameTraceRoute()
		} else if selectedTraceRoute != nil {
			flyover.stop(restoreCamera: false)
			selectedTraceRoute = nil
			rebuildTraceRouteContent()
		}
	}

	/// Stop drawing the trace route and forget the deep-link selection.
	private func clearTraceRoute() {
		flyover.stop(restoreCamera: false)
		selectedTraceRoute = nil
		router.mapState = nil
		rebuildTraceRouteContent()
	}

	/// Ordered coordinates for a flythrough: out along the forward path, then back along the return
	/// path (skipping the shared target endpoint) so it reads as a round trip.
	/// The flyover legs for a route: the forward path, then (if present) the return path. The flyover
	/// flies them in turn with a slow landing between.
	private func traceRouteFlyoverLegs(for route: TraceRouteEntity) -> [[(coordinate: CLLocationCoordinate2D, altitude: CLLocationDistance)]] {
		var legs: [[(coordinate: CLLocationCoordinate2D, altitude: CLLocationDistance)]] = []
		let forward = route.forwardLocationPath
		if forward.count >= 2 { legs.append(forward) }
		let back = route.backLocationPath
		if back.count >= 2 { legs.append(back) }
		return legs
	}

	/// Build the forward and return polylines and the origin/target markers for the selected trace
	/// route, and the layout the hop badges and SNR labels come from. Forward is solid orange (short
	/// dashes where the SNR is unknown) and return dashed blue, the colors of the Forward route and
	/// Return route headings, each with a dark edge so it reads on any basemap. SNR is shown by the
	/// labels on the legs, not the line color. Limited to nodes with a snapshot.
	private func rebuildTraceRouteContent() {
		let dark = colorScheme == .dark
		let key = selectedTraceRoute.map { "\($0.id)|\($0.nodePositions.count)|\(dark)" } ?? "none"
		guard key != lastTraceRouteKey else { return }
		lastTraceRouteKey = key
		guard let route = selectedTraceRoute else {
			if !tracerouteOverlays.isEmpty { tracerouteOverlays = [] }
			if !tracerouteDecorations.isEmpty { tracerouteDecorations = [] }
			tracerouteLayout = nil
			return
		}
		var overlays: [ClusterMapOverlay] = []
		var decorations: [ClusterMapDecoration] = []
		let idKey = route.persistentModelID.hashValue
		let modemPreset = ModemPresets(rawValue: UserDefaults.modemPreset) ?? .longFast
		// Node names for the endpoint circles; the lines and badges only need numbers and positions.
		let legs = TraceRouteLegs(route: route, preset: modemPreset) { num in
			guard num != 0, num != TraceRouteLegs.unknownRepeaterNum else { return nil }
			return router.cachedNodeInfo(id: num, context: context).map { TraceRouteLegs.NodeDetails(node: $0) }
		}
		let positions = route.nodePositionsByNum.compactMapValues { $0.coordinate }
		let layout = TraceRouteMapLayout(legs: legs, positions: positions)
		let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
		let forwardColor = UIColor(TraceRouteColors.forward).resolvedColor(with: traits)
		let backColor = UIColor(TraceRouteColors.back).resolvedColor(with: traits)
		let casing = UIColor.black.withAlphaComponent(dark ? 0.6 : 0.45)

		for segment in layout.segments {
			var seg = [segment.from, segment.to]
			// Forward is solid unless its SNR is unknown; return is always dashed.
			let dash: [NSNumber]? = segment.isBack ? [6, 6] : (segment.snr == nil ? [3, 6] : nil)
			overlays.append(ClusterMapOverlay(
				id: "traceroute-\(segment.id)-\(idKey)-\(dark)",
				overlay: MKPolyline(coordinates: &seg, count: 2),
				style: ClusterMapOverlayStyle(
					strokeUIColor: segment.isBack ? backColor : forwardColor,
					fillUIColor: nil,
					lineWidth: segment.isBack ? 3.5 : 4,
					lineDash: dash,
					lineCap: .round,
					directional: true,
					casingUIColor: casing,
					// Where both directions use a leg, each moves to its own side so both show.
					sideOffset: layout.sharesLeg(segment) ? 4 : 0
				)
			))
		}
		// Destination first so the origin draws on top when the two are close.
		if let stop = legs.forward.last, let coordinate = positions[stop.num] {
			decorations.append(ClusterMapDecoration(
				id: "traceroute-target-\(idKey)",
				coordinate: coordinate,
				content: AnyView(TraceRouteEndpointMarker(stop: stop, ring: TraceRouteShareStyle.destinationRing)),
				zPriority: TraceRouteZ.endpoint
			))
		}
		if let stop = legs.forward.first, let coordinate = positions[stop.num] {
			decorations.append(ClusterMapDecoration(
				id: "traceroute-origin-\(idKey)",
				coordinate: coordinate,
				content: AnyView(TraceRouteEndpointMarker(stop: stop, ring: TraceRouteShareStyle.originRing)),
				zPriority: TraceRouteZ.endpoint
			))
		}
		tracerouteOverlays = overlays
		tracerouteDecorations = decorations
		tracerouteLayout = layout
		tracerouteLayoutKey = "\(idKey)"
	}

	/// Hop number badges and SNR labels for the drawn trace route, limited to the ones that fit at
	/// the current zoom. Labels go first so the badges sit on top of them.
	private var traceRouteLabelDecorations: [ClusterMapDecoration] {
		guard let layout = tracerouteLayout, let region = visibleRegion else { return [] }
		let rect = TraceRouteMapLayout.mapRect(for: region)
		let preset = ModemPresets(rawValue: UserDefaults.modemPreset) ?? .longFast
		let labels = layout.visibleLabels(in: rect).map { label in
			ClusterMapDecoration(
				id: "traceroute-label-\(label.id)-\(tracerouteLayoutKey)",
				coordinate: label.coordinate,
				content: AnyView(MapSnrLabel(snr: label.snr, color: getSnrColor(snr: label.snr, preset: preset))),
				zPriority: TraceRouteZ.label
			)
		}
		let badges = layout.visibleBadges(in: rect).map { badge in
			ClusterMapDecoration(
				id: "traceroute-badge-\(badge.id)-\(tracerouteLayoutKey)",
				coordinate: badge.coordinate,
				content: AnyView(TraceRouteHopBadge(number: badge.number, isBack: badge.isBack)),
				zPriority: TraceRouteZ.badge
			)
		}
		return labels + badges
	}

	/// Rebuild the direct link lines and pill layout when the links, their colors or their fade
	/// changed. An unchanged line keeps its overlay object so the map doesn't redraw it.
	private func rebuildLinkContent() {
		lastLinkRefresh = Date()
		let dark = colorScheme == .dark
		let preset = ModemPresets(rawValue: UserDefaults.modemPreset) ?? .longFast
		let links = showDirectLinks && isMapVisible ? currentLinks() : []
		var parts = ["\(dark)", "\(preset.rawValue)"]
		let styled = links.map { link -> StyledLink in
			// Fade in steps so a refresh only rebuilds a line when its look changes.
			let opacity = (link.opacity * 20).rounded() / 20
			let pillFade = String(format: "%.2f,%.2f", (link.opacityAtA * 20).rounded() / 20, (link.opacityAtB * 20).rounded() / 20)
			let signature = [
				link.id,
				link.snrAtA.map { String(format: "%.1f", $0) } ?? "-",
				link.snrAtB.map { String(format: "%.1f", $0) } ?? "-",
				String(format: "%.6f,%.6f,%.6f,%.6f", link.coordinateA.latitude, link.coordinateA.longitude, link.coordinateB.latitude, link.coordinateB.longitude),
				"\(opacity)",
				pillFade
			].joined(separator: "|")
			parts.append(signature)
			return StyledLink(link: link, opacity: opacity, signature: signature)
		}
		let key = parts.joined(separator: ";")
		guard key != lastLinkKey else { return }
		lastLinkKey = key
		guard !links.isEmpty else {
			if !linkOverlays.isEmpty { linkOverlays = [] }
			linkLayout = nil
			return
		}
		let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
		var existing: [AnyHashable: ClusterMapOverlay] = [:]
		for overlay in linkOverlays { existing[overlay.id] = overlay }
		linkOverlays = styled.map { item in
			let id = "link-\(item.signature)-\(dark)-\(preset.rawValue)"
			if let overlay = existing[id] { return overlay }
			var coordinates = [item.link.coordinateA, item.link.coordinateB]
			let color = item.link.worstSnr.map { UIColor(getSnrColor(snr: $0, preset: preset)) } ?? .systemGray
			return ClusterMapOverlay(
				id: id,
				overlay: MKPolyline(coordinates: &coordinates, count: 2),
				style: ClusterMapOverlayStyle(
					strokeUIColor: color.resolvedColor(with: traits).withAlphaComponent(item.opacity),
					fillUIColor: nil,
					lineWidth: 2.5,
					// Dashed when only one direction is known.
					lineDash: item.link.isOneWay ? [2, 7] : nil,
					lineCap: .round,
					level: .aboveRoads
				)
			)
		}
		linkLayout = NodeLinkMapLayout(links: links)
	}

	/// Links between nodes that hear each other directly, where both ends have a position on the
	/// map. Two sources: nodes the connected radio heard with no hops, not over MQTT, in the last
	/// 12 hours, and saved Neighbor Info reports from the last day that didn't come over MQTT.
	private func currentLinks() -> [NodeLink] {
		guard let connectedNum = accessoryManager.activeDeviceNum, connectedNum != 0 else { return [] }
		let now = Date()
		let epoch = Date.distantPast
		// The radio's own direct links.
		let directCutoff = now.addingTimeInterval(-NodeLinks.maxAge)
		var nodes = (try? context.fetch(FetchDescriptor<NodeInfoEntity>(
			predicate: #Predicate<NodeInfoEntity> { $0.hopsAway == 0 && $0.viaMqtt == false && ($0.lastHeard ?? epoch) >= directCutoff }
		))) ?? []
		// Neighbor Info reports.
		let reports = NodeLinks.reportRows(context: context, now: now)
		// Nodes named in reports that aren't already loaded, for their positions.
		let loaded = Set(nodes.map(\.num))
		let missing = Array(Set(reports.flatMap { [$0.reporter, $0.neighbor] }).union([connectedNum]).subtracting(loaded))
		if !missing.isEmpty {
			nodes += (try? context.fetch(FetchDescriptor<NodeInfoEntity>(predicate: #Predicate<NodeInfoEntity> { missing.contains($0.num) }))) ?? []
		}
		// Ignored nodes aren't on the map. With a filter or search on, only draw links between
		// nodes the filter still shows; the connected radio always counts as shown.
		nodes = nodes.filter { !$0.ignored }
		if filters.isFiltering || !filters.searchText.isEmpty {
			let shown = Set(filteredPositions(from: mapEligiblePositions).compactMap { $0.nodePosition?.num })
			nodes = nodes.filter { $0.num == connectedNum || shown.contains($0.num) }
		}
		var positions: [Int64: CLLocationCoordinate2D] = [:]
		var rows: [NodeLinkNodeRow] = []
		for node in nodes {
			guard positions[node.num] == nil,
				  let coordinate = node.latestPosition.flatMap(linkCoordinate(for:))
			else { continue }
			positions[node.num] = coordinate
			// SNR is checked by the link builder.
			rows.append(NodeLinkNodeRow(num: node.num, hopsAway: node.hopsAway, viaMqtt: node.viaMqtt, snr: node.snr, lastHeard: node.lastHeard))
		}
		let observations = NodeLinks.directObservations(connectedNum: connectedNum, nodes: rows, now: now)
			+ NodeLinks.reportedObservations(reports, now: now)
		return NodeLinks.links(from: observations, positions: positions, now: now)
	}

	/// Where a node's pin is drawn, so a link ends on it; nil when the map hides that position.
	private func linkCoordinate(for position: PositionEntity) -> CLLocationCoordinate2D? {
		if position.isPreciseLocation { return position.nodeCoordinate }
		guard position.isReducedPrecision, !preciseLocationsOnly else { return nil }
		return position.nodeCoordinate
	}

	/// SNR pills for the direct links that fit at the current zoom.
	private var linkLabelDecorations: [ClusterMapDecoration] {
		guard let layout = linkLayout, let region = visibleRegion else { return [] }
		let rect = TraceRouteMapLayout.mapRect(for: region)
		let preset = ModemPresets(rawValue: UserDefaults.modemPreset) ?? .longFast
		return layout.visibleLabels(in: rect).map { label in
			ClusterMapDecoration(
				id: "link-label-\(label.id)",
				coordinate: label.coordinate,
				content: AnyView(MapSnrLabel(snr: label.snr, color: getSnrColor(snr: label.snr, preset: preset)).opacity(label.opacity)),
				zPriority: TraceRouteZ.linkLabel
			)
		}
	}

	/// Center/zoom the camera to fit the selected trace route's nodes, with the one-shot camera
	/// command (not the `visibleRegion` binding, which doesn't move the map and would kick off a
	/// region-binding feedback loop that re-renders `body` repeatedly). The command also replaces an
	/// initial framing still waiting to be applied, which would otherwise take the camera back off
	/// the route when the route is asked for as the map appears.
	private func frameTraceRoute() {
		guard let route = selectedTraceRoute else { return }
		let coords = route.forwardCoordinates + route.backCoordinates
		guard !coords.isEmpty else { return }
		let lats = coords.map { $0.latitude }, lons = coords.map { $0.longitude }
		guard let minLat = lats.min(), let maxLat = lats.max(),
		      let minLon = lons.min(), let maxLon = lons.max() else { return }
		let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
		let span = MKCoordinateSpan(
			latitudeDelta: max((maxLat - minLat) * 1.4, 0.02),
			longitudeDelta: max((maxLon - minLon) * 1.4, 0.02)
		)
		let region = MKCoordinateRegion(center: center, span: span)
		// The route's framing stands in for the initial one, so the positions coming in don't re-frame.
		didInitialFrame = true
		visibleRegion = region
		cameraCommand = ClusterMapCameraCommand(id: UUID(), region: region)
	}

/// Build the offline basemap as native MKOverlays (earth fill + water/park fills + arterial roads)
	/// from the decoded vector tiles, using the same slate/cream palette as the old SwiftUI map. Stable
	/// objects, rebuilt only on toggle/appearance/decode so the overlay diff is a no-op between renders.
	private func rebuildOfflineVectorOverlays() {
		let key = "\(shouldRenderOfflineMaps)|\(offlineVectors.isAvailable)|\(offlineVectors.revision)|\(colorScheme == .dark)"
		guard key != lastOfflineOverlaysKey else { return }
		lastOfflineOverlaysKey = key
		guard shouldRenderOfflineMaps, offlineVectors.isAvailable, !offlineVectors.coverageAreas.isEmpty else {
			if !offlineVectorOverlays.isEmpty { offlineVectorOverlays = [] }
			return
		}
		let dark = colorScheme == .dark
		var result: [ClusterMapOverlay] = []

		// 1) Earth base fill for each coverage box (so gaps read as land, not the Apple basemap).
		for (index, bounds) in offlineVectors.coverageAreas.enumerated() {
			var earth = [
				CLLocationCoordinate2D(latitude: bounds.minLat, longitude: bounds.minLon),
				CLLocationCoordinate2D(latitude: bounds.minLat, longitude: bounds.maxLon),
				CLLocationCoordinate2D(latitude: bounds.maxLat, longitude: bounds.maxLon),
				CLLocationCoordinate2D(latitude: bounds.maxLat, longitude: bounds.minLon)
			]
			result.append(ClusterMapOverlay(
				id: "offline-earth-\(index)",
				overlay: MKPolygon(coordinates: &earth, count: earth.count),
				style: ClusterMapOverlayStyle(strokeUIColor: nil, fillUIColor: OfflineMapPalette.earth(dark: dark), lineWidth: 0, level: .aboveRoads)
			))
		}

		// 2) Water / park fills, batched per role (parks under water).
		let fillsByRole = Dictionary(grouping: offlineVectors.polygons, by: { $0.role })
		for role in [OfflineFeatureRole.park, .green, .water] {
			guard let polys = fillsByRole[role], let fill = OfflineMapPalette.fill(role, dark: dark) else { continue }
			let shapes = polys.compactMap { poly -> MKPolygon? in
				guard poly.coordinates.count >= 3 else { return nil }
				var coords = poly.coordinates
				// Interior rings punch holes (islands in water, clearings in parks).
				let holes = poly.interiorRings.compactMap { ring -> MKPolygon? in
					guard ring.count >= 3 else { return nil }
					var holeCoords = ring
					return MKPolygon(coordinates: &holeCoords, count: holeCoords.count)
				}
				return MKPolygon(coordinates: &coords, count: coords.count, interiorPolygons: holes.isEmpty ? nil : holes)
			}
			guard !shapes.isEmpty else { continue }
			result.append(ClusterMapOverlay(
				id: "offline-fill-\(role)",
				overlay: MKMultiPolygon(shapes),
				style: ClusterMapOverlayStyle(strokeUIColor: nil, fillUIColor: fill, lineWidth: 0, level: .aboveRoads)
			))
		}

		// 2b) Rivers/streams as centerlines, under the road network.
		let linesByRole = Dictionary(grouping: offlineVectors.roads, by: { $0.role })
		// Small streams and rail sidings show only from `farBandZoom` on: a width of 0 hides an overlay.
		let bandZoom = OfflineVectorTileProvider.farBandZoom
		struct LineBand {
			let id: String
			let lines: [OfflineMapPolyline]
			let widthAtZoom: (@Sendable (Double) -> CGFloat)?
		}
		func lineBands(_ role: OfflineFeatureRole, width: CGFloat) -> [LineBand] {
			let lines = linesByRole[role] ?? []
			return [LineBand(id: "far", lines: lines.filter { OfflineVectorTileProvider.isFar(minZoom: $0.minZoom) }, widthAtZoom: nil),
					LineBand(id: "near", lines: lines.filter { !OfflineVectorTileProvider.isFar(minZoom: $0.minZoom) }, widthAtZoom: { $0 < bandZoom ? 0 : width })]
		}
		for band in lineBands(.river, width: 1.4) {
			let shapes = band.lines.compactMap { line -> MKPolyline? in
				guard line.coordinates.count >= 2 else { return nil }
				var coords = line.coordinates
				return MKPolyline(coordinates: &coords, count: coords.count)
			}
			if !shapes.isEmpty {
				result.append(ClusterMapOverlay(
					id: "offline-rivers-\(band.id)",
					overlay: MKMultiPolyline(shapes),
					style: ClusterMapOverlayStyle(strokeUIColor: OfflineMapPalette.riverStroke(dark: dark), fillUIColor: nil, lineWidth: 1.4, level: .aboveRoads,
												  widthAtZoom: band.widthAtZoom)
				))
			}
		}

		// 3) Roads, batched per role and structure into MKMultiPolylines (keeps the dense grid to a
		// few overlays). Each batch is one color and width, so what draws over what comes from the
		// order of the batches: tunnels, then roads on the ground by class, then bridges.
		func roadMultiPolyline(_ role: OfflineFeatureRole, _ structure: OfflineRoadStructure) -> MKMultiPolyline? {
			let shapes = (linesByRole[role] ?? []).filter { $0.structure == structure }.compactMap { line -> MKPolyline? in
				guard line.coordinates.count >= 2 else { return nil }
				var coords = line.coordinates
				return MKPolyline(coordinates: &coords, count: coords.count)
			}
			return shapes.isEmpty ? nil : MKMultiPolyline(shapes)
		}
		let roadClasses: [OfflineFeatureRole] = [.minorRoad, .mediumRoad, .majorRoad]
		// Tunnels first, under every road: faded and dashed, with no casing.
		for role in roadClasses {
			guard let stroke = OfflineMapPalette.tunnelStroke(role, dark: dark), let multi = roadMultiPolyline(role, .tunnel) else { continue }
			result.append(ClusterMapOverlay(
				id: "offline-road-tunnel-\(role)",
				overlay: multi,
				style: ClusterMapOverlayStyle(strokeUIColor: stroke, fillUIColor: nil, lineDash: [4, 3], lineCap: .butt, level: .aboveRoads,
											  widthAtZoom: { OfflineMapPalette.roadWidth(role, zoom: $0) })
			))
		}
		// Then the roads on the ground, and bridges over them, each a casing pass (light mode only,
		// the Apple white-road-with-outline look) and a fill pass. Widths follow the zoom, and smaller
		// roads are left out when zoomed out (see `roadWidthStops`).
		for structure in [OfflineRoadStructure.surface, .bridge] {
			let prefix = structure == .bridge ? "offline-road-bridge" : "offline-road"
			for role in roadClasses {
				guard let casing = OfflineMapPalette.roadCasing(role, dark: dark), let multi = roadMultiPolyline(role, structure) else { continue }
				result.append(ClusterMapOverlay(
					id: "\(prefix)-casing-\(role)",
					overlay: multi,
					style: ClusterMapOverlayStyle(strokeUIColor: casing, fillUIColor: nil, lineCap: .round, level: .aboveRoads,
												  widthAtZoom: { OfflineMapPalette.roadCasingWidth(role, zoom: $0) })
				))
			}
			// Fill pass — white centerlines (light) / lighter-than-land gray (dark).
			for role in roadClasses {
				guard let fill = OfflineMapPalette.roadFill(role, dark: dark), let multi = roadMultiPolyline(role, structure) else { continue }
				result.append(ClusterMapOverlay(
					id: "\(prefix)-fill-\(role)",
					overlay: multi,
					style: ClusterMapOverlayStyle(strokeUIColor: fill, fillUIColor: nil, lineCap: .round, level: .aboveRoads,
												  widthAtZoom: { OfflineMapPalette.roadWidth(role, zoom: $0) })
				))
			}
		}
		// Rail + admin boundaries (single dashed stroke, both modes).
		for role in [OfflineFeatureRole.rail, .boundary] {
			guard let color = OfflineMapPalette.line(role, dark: dark) else { continue }
			for band in lineBands(role, width: 1.0) {
				let shapes = band.lines.compactMap { line -> MKPolyline? in
					guard line.coordinates.count >= 2 else { return nil }
					var coords = line.coordinates
					return MKPolyline(coordinates: &coords, count: coords.count)
				}
				guard !shapes.isEmpty else { continue }
				result.append(ClusterMapOverlay(
					id: "offline-line-\(role)-\(band.id)",
					overlay: MKMultiPolyline(shapes),
					style: ClusterMapOverlayStyle(strokeUIColor: color, fillUIColor: nil, lineWidth: 1.0, lineDash: [2, 3], lineCap: .butt, level: .aboveRoads,
												  widthAtZoom: band.widthAtZoom)
				))
			}
		}

		offlineVectorOverlays = result.map { entry in
			var style = entry.style
			style.zOrder = ClusterMapOverlayStyle.vectorBasemapOrder
			return ClusterMapOverlay(id: entry.id, overlay: entry.overlay, style: style, owners: entry.owners)
		}
	}

	/// Build a tile overlay for each imported raster map. The vector provider skips these files,
	/// so without this they import and never draw. Rebuilt only when the set of maps, the
	/// toggle or the level changes, so the overlay objects stay stable between renders.
	private func rebuildOfflineRasterOverlays() {
		// On the hybrid map MapKit doesn't draw an above-roads tile overlay past zoom 12
		// (see the weather radar), so there the map goes over the labels.
		let level: MKOverlayLevel = selectedMapLayer == .hybrid ? .aboveLabels : .aboveRoads
		let files = offlineRegions.compactMap { region -> OfflineMapRegionFile? in
			guard let url = offlineMapManager.fileURL(for: region) else { return nil }
			return OfflineMapRegionFile(region: region, url: url)
		}
		let key = files.map { "\($0.region.id.uuidString)@\($0.url.path)" }.joined(separator: ",") + "|\(level.rawValue)"
		guard key != lastOfflineRasterKey else { return }
		lastOfflineRasterKey = key

		var result: [ClusterMapOverlay] = []
		for file in files {
			guard let source = OfflineTileSourceFactory.source(for: file.url), !source.isVectorTiles else { continue }
			let overlay = OfflineRasterTileOverlay(source: source, bounds: source.geographicBounds ?? file.region.bounds)
			var style = ClusterMapOverlayStyle(level: level)
			style.zOrder = ClusterMapOverlayStyle.rasterBasemapOrder
			result.append(ClusterMapOverlay(id: "offline-raster-\(file.region.id.uuidString)-\(level.rawValue)", overlay: overlay, style: style))
		}
		offlineRasterOverlays = result
	}

	/// Rebuild the vector overlays (accuracy circles + convex hull) from the current snapshots.
	/// Called on data change so the overlay objects are stable between renders. Ports the styling
	/// from MeshMapContent's reducedPrecisionMapCircles + convex hull.
	private func rebuildOverlays() {
		var result: [ClusterMapOverlay] = []

		// Reduced-precision accuracy circles, deduped by location + precision (lowest nodeNum wins).
		var lowestNumForKey: [ReducedPrecisionMapCircleKey: Int64] = [:]
		// The pins each circle is drawn for, so it hides while they're all clustered.
		var ownersForKey: [ReducedPrecisionMapCircleKey: [AnyHashable]] = [:]
		for snap in visiblePositionSnapshots where PositionEntity.reducedPrecisionBits ~= snap.precisionBits {
			let key = ReducedPrecisionMapCircleKey(latitudeI: snap.latitudeI, longitudeI: snap.longitudeI, precisionBits: snap.precisionBits)
			ownersForKey[key, default: []].append(AnyHashable(MeshMapItem.node(snap).id))
			if let existing = lowestNumForKey[key] {
				if snap.nodeNum < existing { lowestNumForKey[key] = snap.nodeNum }
			} else {
				lowestNumForKey[key] = snap.nodeNum
			}
		}
		for (key, nodeNum) in lowestNumForKey {
			let radius = PositionPrecision(rawValue: Int(key.precisionBits))?.precisionMeters ?? 0
			guard radius > 0 else { continue }
			let center = CLLocationCoordinate2D(latitude: Double(key.latitudeI) / 1e7, longitude: Double(key.longitudeI) / 1e7)
			let color = UIColor(hex: UInt32(nodeNum))
			result.append(ClusterMapOverlay(
				id: "circle-\(nodeNum)",
				overlay: MKCircle(center: center, radius: radius),
				style: ClusterMapOverlayStyle(strokeUIColor: .white, fillUIColor: color.withAlphaComponent(0.25), lineWidth: 1),
				owners: ownersForKey[key] ?? []
			))
		}

		// Convex hull over LoRa (non-MQTT) nodes, when enabled.
		if showConvexHull {
			let loraCoords = visiblePositionSnapshots.filter { !$0.viaMqtt }.map(\.coordinate)
			if loraCoords.count > 2 {
				var hull = loraCoords.getConvexHull()
				if hull.count >= 3 {
					result.append(ClusterMapOverlay(
						id: "convexHull",
						overlay: MKPolygon(coordinates: &hull, count: hull.count),
						style: ClusterMapOverlayStyle(strokeUIColor: .systemBlue,
													  fillUIColor: UIColor.systemIndigo.withAlphaComponent(0.4),
													  lineWidth: 3)
					))
				}
			}
		}

		mapOverlays = result
	}

	private func makePositionSnapshots(from positions: [PositionEntity]) -> [MeshMapPositionSnapshot] {
		positions.compactMap { position -> MeshMapPositionSnapshot? in
			// An imprecise node sits at the center of its precision circle. Nodes stacked on the same
			// spot open a picker when tapped, so they don't need nudging apart to be tappable.
			let coordinate = position.nodeCoordinate ?? LocationsHandler.DefaultLocation
			let precisionBits = position.precisionBits
			// Was `reducedPrecisionBits ~= precisionBits || precisionBits == 32`, which silently
			// dropped positions with precisionBits == 0 (isPreciseLocation's other "precise" sentinel)
			// from the map entirely. Use the same two predicates the rest of the file already relies
			// on so this can't drift from isPreciseLocation / isReducedPrecision again.
			guard position.isPreciseLocation || position.isReducedPrecision else { return nil }
			let node = position.nodePosition
			let nodeNum = node?.num ?? 0
				return MeshMapPositionSnapshot(
					id: nodeNum,
					coordinate: coordinate,
					latitudeI: position.latitudeI,
					longitudeI: position.longitudeI,
				precisionBits: precisionBits,
				nodeNum: nodeNum,
				longName: node?.user?.localLongName ?? "?",
				shortName: node?.user?.shortName,
				isOnline: node?.isOnline ?? false,
				viaMqtt: node?.viaMqtt ?? true,
				calculatedDelay: Double(nodeNum.magnitude % 100) / 100.0 * 0.5
			)
		}
	}

	private func densityLimitedPositions(_ positions: [PositionEntity]) -> [PositionEntity] {
		guard positions.count > denseMapPositionLimit else { return positions }
		let activeNodeNum = Int64(accessoryManager.activeDeviceNum ?? 0)
		var pinnedPositions: [PositionEntity] = []
		var onlinePositions: [PositionEntity] = []
		var regularPositions: [PositionEntity] = []
		pinnedPositions.reserveCapacity(min(positions.count, denseMapPositionLimit))
		onlinePositions.reserveCapacity(min(positions.count, denseMapPositionLimit))
		regularPositions.reserveCapacity(positions.count)

		for position in positions.sorted(by: spatiallyPrecedes) {
			let node = position.nodePosition
			if node?.num == activeNodeNum || node?.favorite == true {
				pinnedPositions.append(position)
			} else if node?.isOnline == true {
				onlinePositions.append(position)
			} else {
				regularPositions.append(position)
			}
		}

		if pinnedPositions.count >= denseMapPositionLimit {
			return Array(pinnedPositions.prefix(denseMapPositionLimit))
		}

		let onlineLimit = denseMapPositionLimit - pinnedPositions.count
		let sampledOnline = evenlySampled(onlinePositions, limit: onlineLimit)
		let regularLimit = denseMapPositionLimit - pinnedPositions.count - sampledOnline.count
		return pinnedPositions + sampledOnline + evenlySampled(regularPositions, limit: regularLimit)
	}

	private func spatiallyPrecedes(_ lhs: PositionEntity, _ rhs: PositionEntity) -> Bool {
		let lhsLatitudeBucket = lhs.latitudeI / 50_000
		let rhsLatitudeBucket = rhs.latitudeI / 50_000
		if lhsLatitudeBucket != rhsLatitudeBucket {
			return lhsLatitudeBucket < rhsLatitudeBucket
		}
		let lhsLongitudeBucket = lhs.longitudeI / 50_000
		let rhsLongitudeBucket = rhs.longitudeI / 50_000
		if lhsLongitudeBucket != rhsLongitudeBucket {
			return lhsLongitudeBucket < rhsLongitudeBucket
		}
		return (lhs.nodePosition?.num ?? 0) < (rhs.nodePosition?.num ?? 0)
	}

	private func evenlySampled(_ positions: [PositionEntity], limit: Int) -> [PositionEntity] {
		guard limit > 0, positions.count > limit else { return positions }
		let stride = Double(positions.count) / Double(limit)
		var result: [PositionEntity] = []
		result.reserveCapacity(limit)
		var nextIndex = 0.0
		for (index, position) in positions.enumerated() where Double(index) >= nextIndex {
			result.append(position)
			nextIndex += stride
			if result.count == limit { break }
		}
		return result
	}

	private func stableStringKey(_ text: String) -> Int64 {
		var key: Int64 = 0
		for scalar in text.unicodeScalars {
			combine(&key, Int64(scalar.value))
		}
		return key
	}

	private func combine(_ key: inout Int64, _ value: Int64) {
		key = key &* 31 &+ value
	}

	// moves the map to a new coordinate
	private func centerMapAt(coordinate: CLLocationCoordinate2D) {
		withAnimation(.easeInOut(duration: 0.2), {
			position = .camera(
				MapCamera(
					centerCoordinate: coordinate, // Set new center
					distance: distance,          // Preserve current zoom distance
					heading: 0,                  // align north
					pitch: 0                     // set view to top down
				)
			)
		})
	}
}

private extension PositionEntity {
	func isInMapRegion(_ region: MKCoordinateRegion, paddingMultiplier: Double) -> Bool {
		let latitude = Double(latitudeI) / 1e7
		let longitude = Double(longitudeI) / 1e7
		let latitudeDelta = max(region.span.latitudeDelta * paddingMultiplier, 0.01)
		let longitudeDelta = max(region.span.longitudeDelta * paddingMultiplier, 0.01)
		let minLatitude = region.center.latitude - latitudeDelta / 2
		let maxLatitude = region.center.latitude + latitudeDelta / 2
		guard latitude >= minLatitude && latitude <= maxLatitude else { return false }

		let minLongitude = region.center.longitude - longitudeDelta / 2
		let maxLongitude = region.center.longitude + longitudeDelta / 2
		if minLongitude < -180 {
			return longitude >= minLongitude + 360 || longitude <= maxLongitude
		}
		if maxLongitude > 180 {
			return longitude >= minLongitude || longitude <= maxLongitude - 360
		}
		return longitude >= minLongitude && longitude <= maxLongitude
	}
}

// MARK: - Node pin (full pin, or a lightweight dot in dense mode)

/// Node annotation content. Renders the full animated pin normally, or a small colored dot when the
/// map is crowded (parity with the old map's densePositionAnnotations) to keep many pins cheap.
private struct MeshMapMKNodePin: View, Equatable {
	let nodeNum: Int64
	let shortName: String?
	let isOnline: Bool
	let calculatedDelay: Double
	let dense: Bool

	var body: some View {
		if dense {
			Circle()
				.fill(Color(UIColor(hex: UInt32(nodeNum))).opacity(isOnline ? 0.9 : 0.6))
				.overlay(Circle().stroke(.white.opacity(0.85), lineWidth: 1))
				.frame(width: isOnline ? 10 : 8, height: isOnline ? 10 : 8)
		} else {
			AnimatedNodePin(
				nodeColor: UIColor(hex: UInt32(nodeNum)),
				shortName: shortName,
				hasDetectionSensorMetrics: false,
				isOnline: isOnline,
				calculatedDelay: calculatedDelay,
				showsPulse: true
			)
		}
	}
}

/// A direct link with the fade it is drawn at and the signature its overlay is keyed by.
private struct StyledLink {
	let link: NodeLink
	let opacity: Double
	let signature: String
}

// MARK: - Trace route hop badges and SNR labels

/// Stacking order for the trace route markers: all above the node pins, endpoints on top, then
/// the hop badges, then the SNR labels.
private enum TraceRouteZ {
	/// Direct link pills, under the trace route markers (the two are never shown together).
	static let linkLabel = MKAnnotationViewZPriority(rawValue: 970)
	static let label = MKAnnotationViewZPriority(rawValue: 980)
	static let badge = MKAnnotationViewZPriority(rawValue: 990)
	static let endpoint = MKAnnotationViewZPriority.max
}

/// Numbered badge for a trace route relay, in the color of its direction: filled orange on the way
/// out, sitting up and to the right of the node, and outlined blue on the way back, down and to
/// the right. A node on both paths shows both numbers.
private struct TraceRouteHopBadge: View {
	let number: Int
	let isBack: Bool

	var body: some View {
		Text(verbatim: "\(number)")
			.font(.system(size: 11, weight: .bold, design: .rounded))
			.monospacedDigit()
			// Black on the orange: white on it is too faint for digits this small.
			.foregroundStyle(isBack ? Color.primary : Color.black)
			.frame(minWidth: 18, minHeight: 18)
			.background(Circle().fill(isBack ? Color(UIColor.systemBackground) : TraceRouteColors.forward))
			.overlay(
				Circle().strokeBorder(isBack ? TraceRouteColors.back : Color.white, lineWidth: isBack ? 2 : 1.5)
			)
			.shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
			.padding(.leading, 30)
			.padding(isBack ? .top : .bottom, 30)
			.accessibilityHidden(true)
	}
}

/// A trace route's origin or destination: the node's short name in a circle of its color, with the
/// green (origin) or white (destination) ring used on the share image and in the hop chains.
private struct TraceRouteEndpointMarker: View {
	let stop: TraceRouteStop
	let ring: Color

	var body: some View {
		TraceRouteShareNodeCircle(stop: stop, size: 28, ring: ring)
			.shadow(color: .black.opacity(0.5), radius: 3, y: 1)
			.accessibilityHidden(true)
	}
}

// MARK: - Route start/finish marker

/// Small filled circle with a white border marking a route's start (green) or finish (black).
private struct RouteEndpointMarker: View {
	let color: Color

	var body: some View {
		Circle()
			.fill(color)
			.overlay(Circle().stroke(.white, lineWidth: 3))
			.frame(width: 15, height: 15)
	}
}
