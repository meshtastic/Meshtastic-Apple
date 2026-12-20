//
//  ClusterMapView.swift
//  Meshtastic
//
//  A declarative, data-driven SwiftUI wrapper over UIKit's `MKMapView`. It gives a `Map`-like
//  call site (pass `items` + a `@ViewBuilder` per annotation) plus the two things SwiftUI's own
//  `Map` can't do: native MapKit clustering (`clusteringIdentifier`) with a SwiftUI cluster
//  badge, and precise annotation-view reuse with Identifiable-id diffing (no flicker on update).
//
//  Hosting approach: SwiftUI annotation (and cluster) views are hosted inside `MKAnnotationView`
//  via `UIHostingConfiguration` (iOS 16+). `MKAnnotationView` is a plain `UIView` and does not adopt
//  `UIContentConfiguration`, so we cannot assign `view.contentConfiguration = …` directly (that is a
//  cell-only API). Instead we call the public `UIHostingConfiguration().makeContentView()`, which
//  returns a self-sizing `UIView & UIContentView`, embed it once, and only swap its `.configuration`
//  on reuse — so the SwiftUI host (and any running animation, e.g. the pulse) survives recycling.
//
//  Target: iOS 17+. `PulsingCircle` inside `AnimatedNodePin` self-gates to iOS 18.
//

import MapKit
import OSLog
import SwiftUI

// MARK: - Basemap configuration

/// Declarative basemap config applied to the MKMapView (Apple basemap type + controls). The offline
/// raster `.pmtiles` overlay (when `tilesURL` is set) draws ON TOP of whatever this selects.
struct ClusterMapConfiguration: Equatable {
	var layer: MapLayer = .standard
	var showsTraffic = false
	var showsPointsOfInterest = false
	var showsUserLocation = true
	var showsScale = true
	var showsCompass = true
	var showsPitchControl = true
	/// Bottom inset (pts, from the safe area) for the custom compass + pitch controls, so callers can
	/// lift them above an on-screen button bar.
	var controlsBottomInset: CGFloat = 0
}

// MARK: - Overlays (polylines / polygons / circles)

/// How to draw a `ClusterMapOverlay` (constant-width strokes).
struct ClusterMapOverlayStyle {
	var strokeUIColor: UIColor?
	var fillUIColor: UIColor?
	var lineWidth: CGFloat = 1
	var lineDash: [NSNumber]?
	/// Offset into `lineDash` where the pattern starts. Combined with per-tier dash/width choices,
	/// this lets a line's shape (not just its stroke color) encode signal quality.
	var lineDashPhase: CGFloat = 0
	var lineCap: CGLineCap = .round
	var level: MKOverlayLevel = .aboveLabels
	/// Draw chevrons along the line pointing in the direction of travel (uses the stroke color).
	var directional: Bool = false
	/// Directional lines only: a darker edge drawn under the line and chevrons, so the color reads
	/// on any basemap.
	var casingUIColor: UIColor?
	/// Directional lines only: how far to shift the line sideways, in screen points, to the right of
	/// the direction of travel. Two lines over the same leg in opposite directions both shift to
	/// their own right, so they sit side by side.
	var sideOffset: CGFloat = 0
	/// The stroke width in points at each map zoom level, in place of `lineWidth`, set again when the
	/// zoom changes. A zoom where it is 0 hides the overlay.
	var widthAtZoom: (@Sendable (Double) -> CGFloat)?
	/// Where the overlay sits among the others at its level: lower is further down. Basemap
	/// layers use the negative values below so they stay under everything added before them.
	var zOrder: Int = 0

	/// The offline vector map: the bottom layer.
	static let vectorBasemapOrder = -3
	/// An imported raster map: over the vector map, under everything else.
	static let rasterBasemapOrder = -2
	/// An under-the-labels overlay moved up to the raster map's level: over the map, under the rest.
	static let raisedOverRasterOrder = -1

	/// Where to put an overlay among those already at its level, given their orders from the
	/// bottom up: the position of the first one that belongs above it. Nil means on top.
	static func insertionIndex(for zOrder: Int, among siblingOrders: [Int]) -> Int? {
		guard zOrder < 0 else { return nil }
		return siblingOrders.firstIndex { $0 > zOrder }
	}
}

extension ClusterMapOverlay {
	/// The same overlay drawn over the labels, just above an imported raster map. On the hybrid
	/// map the raster map sits over the labels, where it would cover anything left under them.
	/// The id changes with the level so the map view adds it again at the new one.
	func raisedOverRaster() -> ClusterMapOverlay {
		guard style.level == .aboveRoads, style.zOrder >= 0 else { return self }
		var raised = style
		raised.level = .aboveLabels
		raised.zOrder = ClusterMapOverlayStyle.raisedOverRasterOrder
		return ClusterMapOverlay(id: "\(id)-over-raster", overlay: overlay, style: raised, owners: owners)
	}
}

/// An `MKPolylineRenderer` that also draws small chevrons along the line pointing in the direction of
/// travel, at a roughly constant on-screen size + spacing. Drawn in the renderer's (north-up) map
/// space so the arrows rotate and scale with the map. Used for trace route lines, which can also
/// have a dark casing and a sideways offset (see `ClusterMapOverlayStyle`).
final class DirectionalPolylineRenderer: MKPolylineRenderer {
	var casingColor: UIColor?
	var sideOffset: CGFloat = 0

	override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
		guard let line = overlay as? MKPolyline, line.pointCount >= 2 else { return }
		let mapPoints = line.points()
		// Sizes are in screen points, converted to the renderer's space by dividing by the zoom scale.
		let shift = sideOffset / zoomScale
		var points: [CGPoint] = (0..<line.pointCount).map { point(for: mapPoints[$0]) }
		if shift != 0 {
			points = Self.offset(points, by: shift)
		}
		let path = CGMutablePath()
		path.addLines(between: points)
		let dash = lineDashPattern?.map { CGFloat($0.doubleValue) / zoomScale }
		let width = lineWidth / zoomScale
		let color = strokeColor ?? .white

		context.setLineCap(lineCap)
		context.setLineJoin(.round)
		if let casingColor {
			context.addPath(path)
			context.setStrokeColor(casingColor.cgColor)
			context.setLineWidth(width + 2.5 / zoomScale)
			if let dash { context.setLineDash(phase: lineDashPhase / zoomScale, lengths: dash) }
			context.strokePath()
		}
		context.addPath(path)
		context.setStrokeColor(color.cgColor)
		context.setLineWidth(width)
		if let dash { context.setLineDash(phase: lineDashPhase / zoomScale, lengths: dash) }
		context.strokePath()
		context.setLineDash(phase: 0, lengths: [])

		let chevrons = Self.chevrons(along: points, size: 10 / zoomScale, spacing: 156 / zoomScale)
		guard !chevrons.isEmpty else { return }
		let chevronWidth = max(lineWidth, 3) / zoomScale
		context.setLineCap(.round)
		if let casingColor {
			context.addPath(chevrons)
			context.setStrokeColor(casingColor.cgColor)
			context.setLineWidth(chevronWidth + 2.5 / zoomScale)
			context.strokePath()
		}
		context.addPath(chevrons)
		context.setStrokeColor(color.cgColor)
		context.setLineWidth(chevronWidth)
		context.strokePath()
	}

	/// The line moved `distance` to the right of travel, segment by segment. Trace route lines are
	/// one segment each, so joins between segments aren't mitered.
	private static func offset(_ points: [CGPoint], by distance: CGFloat) -> [CGPoint] {
		guard points.count >= 2 else { return points }
		var result: [CGPoint] = []
		for i in 1..<points.count {
			let a = points[i - 1], b = points[i]
			let length = hypot(b.x - a.x, b.y - a.y)
			guard length > 0 else { continue }
			// Map space has y increasing southward, like the screen, so (-dy, dx) is to the right.
			let nx = -(b.y - a.y) / length * distance, ny = (b.x - a.x) / length * distance
			if i == 1 { result.append(CGPoint(x: a.x + nx, y: a.y + ny)) }
			result.append(CGPoint(x: b.x + nx, y: b.y + ny))
		}
		return result.count >= 2 ? result : points
	}

	/// Open chevrons every `spacing` along the line, tips pointing the way of travel.
	private static func chevrons(along points: [CGPoint], size: CGFloat, spacing: CGFloat) -> CGPath {
		let path = CGMutablePath()
		guard spacing > 0, points.count >= 2 else { return path }
		var carry = spacing * 0.5
		for i in 1..<points.count {
			let a = points[i - 1], b = points[i]
			let dx = b.x - a.x, dy = b.y - a.y
			let segLength = (dx * dx + dy * dy).squareRoot()
			guard segLength > 0 else { continue }
			let ux = dx / segLength, uy = dy / segLength   // unit direction of travel
			let px = -uy, py = ux                          // perpendicular
			var d = carry
			while d < segLength {
				let tipX = a.x + ux * d, tipY = a.y + uy * d
				let backX = tipX - ux * size, backY = tipY - uy * size
				path.move(to: CGPoint(x: backX + px * size * 0.7, y: backY + py * size * 0.7))
				path.addLine(to: CGPoint(x: tipX, y: tipY))
				path.addLine(to: CGPoint(x: backX - px * size * 0.7, y: backY - py * size * 0.7))
				d += spacing
			}
			carry = d - segLength
		}
		return path
	}
}

/// A caller overlay (route polyline, accuracy circle, convex hull, GeoJSON shape) + its style.
/// `id` is the stable identity for diffing. MKOverlay geometry is immutable, so when an overlay's
/// shape changes the caller must pass a NEW `overlay` object for the same `id` (identity diff →
/// remove + re-add). Pass STABLE objects when unchanged (build them into @State, not in `body`).
struct ClusterMapOverlay: Identifiable {
	let id: AnyHashable
	let overlay: MKOverlay
	let style: ClusterMapOverlayStyle
	/// Item ids the overlay belongs to, such as the nodes a precision circle is drawn for. It's
	/// hidden while every one of them is inside a cluster, so a cluster badge doesn't sit on stray
	/// circles.
	var owners: [AnyHashable] = []
}

/// A standalone, non-clustering map annotation hosting an arbitrary SwiftUI view (route start/finish
/// markers, waypoints, …). Diffed by `id`; never merges into node clusters.
struct ClusterMapDecoration: Identifiable {
	let id: AnyHashable
	let coordinate: CLLocationCoordinate2D
	let content: AnyView
	/// Tapped -> caller handles it (e.g. open the waypoint form). nil = display-only (route markers).
	var onTap: (() -> Void)?
	/// Stacking order against the node pins and other decorations; nil draws at the default level.
	/// Trace route markers set a high value so they sit on top of the node pins.
	var zPriority: MKAnnotationViewZPriority?
}

// MARK: - One-shot camera command

/// A one-shot programmatic camera move. The wrapper applies each distinct command EXACTLY ONCE
/// (tracked by `id` in the coordinator), so re-renders never re-apply it and streaming data can't
/// yank the camera out from under the user. Use this — not the continuous `region` binding — to
/// drive the camera (e.g. the initial framing). After the command fires, the user owns the camera
/// and we never push the region back in.
struct ClusterMapCameraCommand: Equatable {
	let id: UUID
	let region: MKCoordinateRegion
	var animated: Bool = false

	static func == (lhs: ClusterMapCameraCommand, rhs: ClusterMapCameraCommand) -> Bool {
		lhs.id == rhs.id
	}
}

// MARK: - Public declarative API

/// A data-driven map. Pass your `items` and a `@ViewBuilder` that turns one item into its annotation
/// view; the wrapper diffs the array by `Identifiable.id`, hosts each view in an `MKAnnotationView`,
/// and (optionally) clusters them. Optionally bind a two-way camera `region` and/or supply an
/// offline `tilesURL` raster basemap.
///
/// ```swift
/// ClusterMapView(items: nodes, region: $region, clustering: true, tilesURL: topoURL) { node in
///     AnimatedNodePin(nodeColor: node.color, shortName: node.short, … )
/// } clusterContent: { count in
///     ClusterBadge(count: count)
/// }
/// ```
struct ClusterMapView<Item: Identifiable, Pin: View, Cluster: View>: UIViewRepresentable {

	/// The data source. Diffed by `Item.ID` on every `updateUIView` — only changed annotations move.
	let items: [Item]
	/// Per-item coordinate. A closure (not a key-path constraint) so items model location freely.
	let coordinate: (Item) -> CLLocationCoordinate2D
	/// Camera WRITE-BACK binding (map → SwiftUI). Supply a real binding to read the user's pans/zooms
	/// back out (e.g. to filter visible content). We never push this value back INTO the map — that's
	/// what `cameraCommand` is for — so high-frequency data updates can't fight the user's gestures.
	let region: Binding<MKCoordinateRegion?>?
	/// One-shot programmatic camera move (e.g. the initial frame), applied exactly once per distinct
	/// id. The ONLY thing that moves the camera programmatically; after it fires the user is in control.
	let cameraCommand: ClusterMapCameraCommand?
	/// When true, annotations share a `clusteringIdentifier` so MapKit collapses nearby pins.
	let clustering: Bool
	/// Builds the SwiftUI view for one item's pin.
	@ViewBuilder let pinContent: (Item) -> Pin
	/// Builds the SwiftUI cluster badge from the collapsed member count.
	@ViewBuilder let clusterContent: (Int) -> Cluster
	/// Called when the user taps an item's pin. (Tapping a cluster zooms to fit its members instead.)
	let onSelect: ((Item) -> Void)?
	/// Called when a tapped cluster's members are effectively coincident, so zoom-to-fit can't split
	/// them (it would just slam to max zoom on a still-merged stack). Hands the members to the caller
	/// for a disambiguation menu. `nil` = fall back to the normal zoom-to-fit.
	let onColocatedStack: (([Item]) -> Void)?
	/// Apple basemap type + map controls. The offline raster overlay (if any) draws on top.
	let configuration: ClusterMapConfiguration
	/// Vector overlays (accuracy circles, convex hull, routes, GeoJSON shapes). Diffed by `id`.
	let overlays: [ClusterMapOverlay]
	/// Offline coverage areas: each draws an accent border + "OFFLINE MAP" capsule.
	let coverageAreas: [GeoBounds]
	/// Standalone non-clustering decorations (route markers, waypoints) hosted over the map.
	let decorations: [ClusterMapDecoration]
	/// Tap / long-press on EMPTY map (not on a pin/marker) -> caller coordinate (create waypoint).
	let onMapTap: ((CLLocationCoordinate2D) -> Void)?
	let onMapLongPress: ((CLLocationCoordinate2D) -> Void)?
	/// Handed the underlying `MKMapView` once it's created, so a caller can drive the camera directly
	/// (e.g. a guided 3D flyover). Called once from `makeUIView`.
	let onMapCreated: ((MKMapView) -> Void)?
	/// When true, region changes are NOT written back into `region` and don't drive SwiftUI updates.
	/// Set while the caller is animating the camera itself (e.g. a flyover) so the per-frame region
	/// changes don't re-render `body` (which can spiral on Mac Catalyst with many annotations).
	let suppressRegionUpdates: Bool

	@Environment(\.colorScheme) private var colorScheme

	// MARK: Designated init (full control)

	init(
		items: [Item],
		coordinate: @escaping (Item) -> CLLocationCoordinate2D,
		region: Binding<MKCoordinateRegion?>? = nil,
		cameraCommand: ClusterMapCameraCommand? = nil,
		clustering: Bool = true,
		onSelect: ((Item) -> Void)? = nil,
		onColocatedStack: (([Item]) -> Void)? = nil,
		configuration: ClusterMapConfiguration = .init(),
		overlays: [ClusterMapOverlay] = [],
		coverageAreas: [GeoBounds] = [],
		decorations: [ClusterMapDecoration] = [],
		onMapTap: ((CLLocationCoordinate2D) -> Void)? = nil,
		onMapLongPress: ((CLLocationCoordinate2D) -> Void)? = nil,
		onMapCreated: ((MKMapView) -> Void)? = nil,
		suppressRegionUpdates: Bool = false,
		@ViewBuilder content pinContent: @escaping (Item) -> Pin,
		@ViewBuilder clusterContent: @escaping (Int) -> Cluster
	) {
		self.items = items
		self.coordinate = coordinate
		self.region = region
		self.cameraCommand = cameraCommand
		self.clustering = clustering
		self.onSelect = onSelect
		self.onColocatedStack = onColocatedStack
		self.configuration = configuration
		self.overlays = overlays
		self.coverageAreas = coverageAreas
		self.decorations = decorations
		self.onMapTap = onMapTap
		self.onMapLongPress = onMapLongPress
		self.onMapCreated = onMapCreated
		self.suppressRegionUpdates = suppressRegionUpdates
		self.pinContent = pinContent
		self.clusterContent = clusterContent
	}

	// MARK: UIViewRepresentable

	func makeCoordinator() -> Coordinator { Coordinator() }

	func makeUIView(context: Context) -> MKMapView {
		let mapView = MKMapView()
		mapView.delegate = context.coordinator
		refreshClosures(on: context.coordinator)

		// Register the reusable view classes ONCE. With registered classes MapKit dequeues + reuses
		// them itself (incl. the cluster MapKit synthesizes); `viewFor` only reconfigures contents.
		mapView.register(HostingAnnotationView.self,
						 forAnnotationViewWithReuseIdentifier: HostingAnnotationView.reuseID)
		mapView.register(HostingClusterView.self,
						 forAnnotationViewWithReuseIdentifier: HostingClusterView.reuseID)
						mapView.register(HostingCoverageLabelView.self,
										 forAnnotationViewWithReuseIdentifier: HostingCoverageLabelView.reuseID)
										mapView.register(HostingDecorationView.self,
														 forAnnotationViewWithReuseIdentifier: HostingDecorationView.reuseID)

														// Map tap / long-press -> caller (create waypoint). The delegate rejects touches that land on an
														// annotation view so pin/marker taps still select normally instead of creating a waypoint.
														let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleMapTap(_:)))
														tap.delegate = context.coordinator
														mapView.addGestureRecognizer(tap)
														let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleMapLongPress(_:)))
														longPress.delegate = context.coordinator
														mapView.addGestureRecognizer(longPress)

		// Apple basemap type + controls.
		context.coordinator.applyConfiguration(configuration, to: mapView)
		context.coordinator.installControls(on: mapView, bottomInset: configuration.controlsBottomInset)

		// Vector overlays (circles / hull / routes / GeoJSON), diffed by id.
		context.coordinator.syncOverlays(overlays, on: mapView)
		context.coordinator.syncCoverage(areas: coverageAreas, dark: colorScheme == .dark, on: mapView)
		context.coordinator.syncDecorations(decorations, on: mapView)

		// Initial camera, if a one-shot command is already pending at creation. Guarded so we don't
		// echo it back out. (The continuous `region` binding is never pushed INTO the map.)
		if let command = cameraCommand {
			context.coordinator.appliedCameraCommandID = command.id
			context.coordinator.isApplyingExternalRegion = true
			mapView.setRegion(command.region, animated: false)
			context.coordinator.isApplyingExternalRegion = false
		}

		// Seed the annotations through the same diffing path used by updates.
		context.coordinator.sync(items: items, coordinate: coordinate,
								 clustering: clustering, on: mapView)

		// Hand the map to the caller (e.g. for a guided camera flyover).
		onMapCreated?(mapView)
		return mapView
	}

	func updateUIView(_ mapView: MKMapView, context: Context) {
		// Keep the coordinator's closures fresh so SwiftUI state captured by the builders stays
		// current on reuse (the representable is recreated each render; the coordinator persists).
		refreshClosures(on: context.coordinator)

		let coordinator = context.coordinator
		// RE-ENTRANCY GUARD. Hosting a SwiftUI pin (`UIHostingConfiguration` forces a synchronous
		// layout) and writing the region binding back are side effects that can synchronously
		// re-invalidate this representable and call updateUIView AGAIN while we're mid-mutation of
		// MapKit's annotation/overlay tables. Mutating one of those (an `NSHashTable`) during
		// MapKit's own enumeration throws NSGenericException ("Collection … was mutated while being
		// enumerated"). A nested call is always triggered by our own side effects — it carries the
		// SAME data (real data changes arrive on a later runloop tick, never re-entrantly) — so
		// skipping it drops nothing. (Repro: clear database → connect → the node flood churns
		// annotations fast enough to re-enter.)
		guard !coordinator.isApplyingUpdate else { return }
		coordinator.isApplyingUpdate = true
		defer { coordinator.isApplyingUpdate = false }

		// 0) Apple basemap type + controls (diffed; only re-applied when it actually changed).
		coordinator.applyConfiguration(configuration, to: mapView)
		coordinator.installControls(on: mapView, bottomInset: configuration.controlsBottomInset)

		// 1) Vector overlays — diffed by id (object-identity change → remove + re-add).
		coordinator.syncOverlays(overlays, on: mapView)
		coordinator.syncCoverage(areas: coverageAreas, dark: colorScheme == .dark, on: mapView)
		coordinator.syncDecorations(decorations, on: mapView)

		// 2) Diff annotations by Identifiable id — add/remove/move ONLY what changed (no flicker).
		coordinator.sync(items: items, coordinate: coordinate, clustering: clustering, on: mapView)

		// 3) Apply a one-shot camera command (e.g. the initial frame) EXACTLY ONCE. We deliberately
		//    do NOT push the `region` binding back into the map: under heavy traffic the data churns
		//    every frame, and a reactive setRegion would fight the user's pan/zoom and "re-frame" the
		//    map constantly. After the initial command fires, the user owns the camera.
		if let command = cameraCommand,
		   coordinator.appliedCameraCommandID != command.id {
			coordinator.appliedCameraCommandID = command.id
			let currentRegion = mapView.region
			coordinator.isApplyingExternalRegion = true
			mapView.setRegion(command.region, animated: command.animated)
			// `regionDidChangeAnimated` clears the guard when the move completes — for an *animated*
			// move that's only after the animation finishes, so we must NOT clear it early. Only fall
			// back to an async clear when the target equals the current region: MapKit fires no
			// callback then, so without this the guard would stick and suppress the next user pan.
			// (An unconditional async clear would race ahead of an animated move's later callback and
			// let the programmatic change leak into `regionBinding`.)
			if coordinator.regionsApproximatelyEqual(currentRegion, command.region) {
				DispatchQueue.main.async { coordinator.isApplyingExternalRegion = false }
			}
		}
	}

	/// Re-capture the SwiftUI builders + camera binding onto the (persistent) coordinator.
	private func refreshClosures(on coordinator: Coordinator) {
		coordinator.pinContent = { AnyView(pinContent($0)) }
		coordinator.clusterContent = { AnyView(clusterContent($0)) }
		coordinator.regionBinding = region
		coordinator.onSelect = onSelect
		coordinator.onColocatedStack = onColocatedStack
		coordinator.onMapTap = onMapTap
		coordinator.onMapLongPress = onMapLongPress
		coordinator.suppressRegionUpdates = suppressRegionUpdates
	}

	// MARK: - Coordinator (MKMapViewDelegate + diffing + camera sync + offline overlay)

	final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {

		/// Builds the hosted SwiftUI pin for an item. Reset each render so captured state is fresh.
		var pinContent: (Item) -> AnyView = { _ in AnyView(EmptyView()) }
		/// Builds the hosted SwiftUI cluster badge for a member count.
		var clusterContent: (Int) -> AnyView = { _ in AnyView(EmptyView()) }
		/// The camera binding, set by the representable each render so the delegate can write back.
		var regionBinding: Binding<MKCoordinateRegion?>?
		/// Called when an item pin is tapped (set each render).
		var onSelect: ((Item) -> Void)?
		/// Called when a tapped cluster is a coincident stack (see `ClusterMapView.onColocatedStack`).
		var onColocatedStack: (([Item]) -> Void)?
		/// Members closer than this (max span, meters) can't be visually separated by zooming, so a
		/// tapped cluster of them is treated as a coincident stack and routed to `onColocatedStack`
		/// instead of a max-zoom lurch. Single source of truth in `MapColocation.spreadMeters`, shared
		/// with `MeshMapMK`'s clustering-off pin-tap path.
		static var colocatedSpreadMeters: Double { MapColocation.spreadMeters }
		/// Empty-map tap / long-press handlers (create waypoint), set each render.
		var onMapTap: ((CLLocationCoordinate2D) -> Void)?
		var onMapLongPress: ((CLLocationCoordinate2D) -> Void)?
		/// While true, region-change callbacks don't write the binding (caller is driving the camera).
		var suppressRegionUpdates = false

		/// id → the backing annotation currently on the map. The single source of truth for diffing.
		private var annotationsByID: [Item.ID: ItemAnnotation<Item>] = [:]

		/// Accent rectangles drawn on each offline coverage box so each offline area reads as a
		/// deliberate feature. Rebuilt when the coverage areas or `dark` change.
		private var coverageOverlays: [MKPolygon] = []
		/// Object-identity set of the coverage borders, for O(1) lookup in `rendererFor`.
		private var coverageOverlayIDs: Set<ObjectIdentifier> = []
		/// The "OFFLINE MAP" capsule annotations; lifecycle mirrors `coverageOverlays`.
		private var coverageLabels: [OfflineCoverageLabelAnnotation] = []
		/// Applied coverage areas + dark flag, so syncCoverage only rebuilds when they change.
		private var coverageAreasApplied: [GeoBounds] = []
		private var coverageDark = false

		// Custom map controls (compass + pitch toggle); see `installControls` for where they sit.
		private weak var hostMapView: MKMapView?
		private var controlsStack: UIStackView?
		private var controlsBottomConstraint: NSLayoutConstraint?
		/// Native follow/center control; hidden when `showsUserLocation` is off so it isn't a dead button.
		/// The tracking button's glass circle; hidden while the user-location dot is off.
		private weak var userTrackingCircle: UIView?
		/// The 2D/3D button and its circle, shown only where the map can tilt.
		private weak var pitchButton: UIButton?
		private weak var pitchCircle: UIView?
		/// id → standalone decoration annotation (route markers, waypoints) currently on the map.
		private var decorationsByID: [AnyHashable: DecorationAnnotation] = [:]

		/// Last-applied basemap config, so we only touch `preferredConfiguration` when it changed
		/// (re-applying it resets the rendered map and is visibly expensive).
		private var appliedConfiguration: ClusterMapConfiguration?

		// Vector overlay diffing state.
		/// id → the caller overlay currently on the map (source of truth for overlay diffing).
		private var overlaysByID: [AnyHashable: ClusterMapOverlay] = [:]
		/// Per-MKOverlay style, keyed by object identity, for O(1) lookup in `rendererFor`.
		private var styleByOverlay: [ObjectIdentifier: ClusterMapOverlayStyle] = [:]
		/// Per-MKOverlay owners, for overlays hidden while their items are clustered.
		private var ownersByOverlay: [ObjectIdentifier: [AnyHashable]] = [:]
		/// Items inside a cluster now, refreshed as clusters form and break up.
		private var clusteredIDs: Set<AnyHashable> = []

		/// True while `updateUIView` is mutating the map. Mutating annotations/overlays hosts SwiftUI
		/// pins and writes the region binding back, either of which can synchronously re-invalidate
		/// the representable and re-enter `updateUIView` mid-mutation — mutating MapKit's annotation
		/// `NSHashTable` while it is being enumerated, which throws NSGenericException. This flag makes
		/// the re-entrant call a no-op (it carries the same data, so nothing is lost).
		var isApplyingUpdate = false

		// Camera feedback-loop guards.
		/// True while WE push an external region in (so the resulting `regionDidChange` callback
		/// doesn't write back out and ping-pong).
		var isApplyingExternalRegion = false
		/// True for the duration of a user-driven region write-back (so an interleaved update won't
		/// fight the gesture by re-applying the binding mid-pan).
		var isUpdatingRegionFromMap = false
		/// id of the last `ClusterMapCameraCommand` we applied, so each command moves the camera once
		/// and re-renders never re-apply it (the guard that keeps streaming data off the camera).
		var appliedCameraCommandID: UUID?

		/// Shared clustering identifier — all clustered item annotations use the same one so MapKit
		/// groups them. (Computed, not stored: the Coordinator is nested in the generic
		/// `ClusterMapView`, and Swift forbids static STORED properties on generic types.)
		private static var clusterID: String { "ClusterMapView.item" }

		// MARK: Basemap configuration (Apple map type + controls)

		/// Apply the Apple basemap type + control flags, diffing so it's only set when changed.
		func applyConfiguration(_ config: ClusterMapConfiguration, to mapView: MKMapView) {
			guard appliedConfiguration != config else { return }
			let firstApply = appliedConfiguration == nil
			let typeChanged = appliedConfiguration?.layer != config.layer
				|| appliedConfiguration?.showsTraffic != config.showsTraffic
				|| appliedConfiguration?.showsPointsOfInterest != config.showsPointsOfInterest
			appliedConfiguration = config

			if firstApply || typeChanged {
				let poi: MKPointOfInterestFilter = config.showsPointsOfInterest ? .includingAll : .excludingAll
				switch config.layer {
				case .standard, .offline:
					// Offline tiles are now an independent overlay (drawn on top of whatever base is
					// selected), so a stray `.offline` base value just maps to the clean Standard base.
					let standard = MKStandardMapConfiguration(elevationStyle: .flat)
					standard.pointOfInterestFilter = poi
					standard.showsTraffic = config.showsTraffic
					mapView.preferredConfiguration = standard
				case .hybrid:
					// Realistic elevation, like the Maps app: imagery only tilts with it.
					let hybrid = MKHybridMapConfiguration(elevationStyle: .realistic)
					hybrid.pointOfInterestFilter = poi
					hybrid.showsTraffic = config.showsTraffic
					mapView.preferredConfiguration = hybrid
				case .satellite:
					mapView.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .realistic)
				}
			}

			mapView.showsUserLocation = config.showsUserLocation
			// The tracking button is only meaningful when the user-location dot is shown.
			userTrackingCircle?.isHidden = !config.showsUserLocation
			mapView.showsScale = config.showsScale
			updatePitchControl(for: mapView)
			// A custom compass + pitch toggle are installed in `installControls`; the built-in
			// compass is disabled there.
			mapView.isPitchEnabled = config.showsPitchControl
		}

		// MARK: Custom controls (pitch toggle, tracking and compass)

		/// Installs (once) a pitch toggle, tracking button and compass, like the Maps app: in the
		/// map's bottom-leading safe area on a phone, lifted by `bottomInset`, and top-trailing on an
		/// iPad, a Mac and Vision Pro. Disables the built-in compass.
		func installControls(on mapView: MKMapView, bottomInset: CGFloat) {
			hostMapView = mapView
			mapView.showsCompass = false
			if controlsStack != nil {
				controlsBottomConstraint?.constant = -bottomInset
				return
			}
			let compass = MKCompassButton(mapView: mapView)
			compass.compassVisibility = .adaptive

			let pitch = UIButton(type: .system)
			pitch.tintColor = .label
			pitch.addTarget(self, action: #selector(togglePitch), for: .touchUpInside)
			let pitchCircle = Self.controlCircle(around: pitch)
			pitchButton = pitch
			self.pitchCircle = pitchCircle

			// Native follow/center control — MapKit owns the user-location camera behavior. Hidden
			// while the user-location dot is off (see applyConfiguration).
			let tracking = MKUserTrackingButton(mapView: mapView)
			tracking.tintColor = .label
			let trackingCircle = Self.controlCircle(around: tracking)
			trackingCircle.isHidden = !(appliedConfiguration?.showsUserLocation ?? true)
			userTrackingCircle = trackingCircle

			let stack = UIStackView(arrangedSubviews: [pitchCircle, trackingCircle, compass])
			stack.axis = .vertical
			stack.spacing = 10
			stack.alignment = .center
			stack.translatesAutoresizingMaskIntoConstraints = false
			mapView.addSubview(stack)
			let guide = mapView.safeAreaLayoutGuide
			if UIDevice.current.userInterfaceIdiom == .phone {
				let bottom = stack.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -bottomInset)
				NSLayoutConstraint.activate([
					stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
					bottom
				])
				controlsBottomConstraint = bottom
			} else {
				NSLayoutConstraint.activate([
					stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
					stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 12)
				])
			}
			controlsStack = stack
			updatePitchControl(for: mapView)
		}

		/// A round map button, like the Maps app's: Liquid Glass where the OS
		/// has it, a translucent disc before that.
		static func controlCircle(around control: UIView) -> UIView {
			let size: CGFloat = 48
			let container: UIView
			let content: UIView
			#if os(visionOS)
			let effect = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
			container = effect
			content = effect.contentView
			#else
			if #available(iOS 26.0, macCatalyst 26.0, *) {
				let glass = UIGlassEffect()
				glass.isInteractive = true
				let effect = UIVisualEffectView(effect: glass)
				effect.cornerConfiguration = .capsule()
				container = effect
				content = effect.contentView
			} else {
				let effect = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
				container = effect
				content = effect.contentView
			}
			#endif
			container.layer.cornerRadius = size / 2
			container.clipsToBounds = true
			container.translatesAutoresizingMaskIntoConstraints = false
			control.translatesAutoresizingMaskIntoConstraints = false
			content.addSubview(control)
			// Just under required, so a hidden circle can collapse in the stack view without
			// breaking the layout.
			let width = container.widthAnchor.constraint(equalToConstant: size)
			let height = container.heightAnchor.constraint(equalToConstant: size)
			width.priority = .required - 1
			height.priority = .required - 1
			NSLayoutConstraint.activate([
				width,
				height,
				control.centerXAnchor.constraint(equalTo: content.centerXAnchor),
				control.centerYAnchor.constraint(equalTo: content.centerYAnchor),
				control.widthAnchor.constraint(equalToConstant: size),
				control.heightAnchor.constraint(equalToConstant: size)
			])
			return container
		}

		/// Toggle the camera between flat (2D) and pitched (3D), like the old SwiftUI `MapPitchToggle`.
		/// Past this camera distance the map won't tilt (about 9,500 km, measured).
		static var pitchMaxDistance: CLLocationDistance { 9_000_000 }

		/// Shows the 2D/3D button only where the map can tilt, labeled with what a tap switches to,
		/// like the Maps app.
		func updatePitchControl(for mapView: MKMapView) {
			guard let pitchButton, let pitchCircle else { return }
			let canTilt = (appliedConfiguration?.showsPitchControl ?? true)
				&& mapView.camera.centerCoordinateDistance < Self.pitchMaxDistance
			pitchCircle.isHidden = !canTilt
			let pitched = mapView.camera.pitch > 1
			pitchButton.setImage(UIImage(systemName: pitched ? "view.2d" : "view.3d"), for: .normal)
			pitchButton.accessibilityLabel = pitched
				? String(localized: "Show the map in 2D", comment: "VoiceOver label for the map button that flattens a tilted map")
				: String(localized: "Show the map in 3D", comment: "VoiceOver label for the map button that tilts the map")
		}

		@objc func togglePitch() {
			guard let mapView = hostMapView else { return }
			let current = mapView.camera
			let pitched = current.pitch > 1
			let camera = MKMapCamera(
				lookingAtCenter: mapView.centerCoordinate,
				fromDistance: current.centerCoordinateDistance,
				pitch: pitched ? 0 : 55,
				heading: current.heading
			)
			mapView.setCamera(camera, animated: true)
		}

		// MARK: Offline basemap (mirrors PMTilesMapView's swap-on-dark pattern)

		/// Adds the offline overlay, or rebuilds it when the URL or dark flag changed. Idempotent:
		/// safe to call every `updateUIView`. The `source` is retained, so a light/dark switch only
		/// rebuilds the cheap overlay wrapper, never re-opens the archive.

		// MARK: Offline coverage decoration (accent border + "OFFLINE MAP" capsule)

		/// Draws (or clears) the accent coverage border + capsule, driven by an explicit bounds param so it
		/// aligns exactly with the caller's offline content (no tile-grid mismatch). Rebuilt only when the
		/// bounds or the dark flag change; recolors via `coverageDark`.
		func syncCoverage(areas: [GeoBounds], dark: Bool, on mapView: MKMapView) {
			if coverageAreasApplied == areas, coverageDark == dark { return }
			coverageAreasApplied = areas
			coverageDark = dark
			if !coverageOverlays.isEmpty { mapView.removeOverlays(coverageOverlays) }
			coverageOverlays = []
			coverageOverlayIDs = []
			if !coverageLabels.isEmpty { mapView.removeAnnotations(coverageLabels) }
			coverageLabels = []
			for bounds in areas {
				let corners = [
					CLLocationCoordinate2D(latitude: bounds.minLat, longitude: bounds.minLon),
					CLLocationCoordinate2D(latitude: bounds.minLat, longitude: bounds.maxLon),
					CLLocationCoordinate2D(latitude: bounds.maxLat, longitude: bounds.maxLon),
					CLLocationCoordinate2D(latitude: bounds.maxLat, longitude: bounds.minLon)
				]
				let border = MKPolygon(coordinates: corners, count: corners.count)
				coverageOverlays.append(border)
				coverageOverlayIDs.insert(ObjectIdentifier(border))
				mapView.addOverlay(border, level: .aboveLabels)
				let labelCoord = CLLocationCoordinate2D(latitude: bounds.maxLat, longitude: (bounds.minLon + bounds.maxLon) / 2)
				let label = OfflineCoverageLabelAnnotation(coordinate: labelCoord)
				coverageLabels.append(label)
				mapView.addAnnotation(label)
			}
		}

		// MARK: Overlay diffing (circles / hull / routes / GeoJSON)

		/// Reconcile caller overlays with the map by `id`. Same id + same object = unchanged. Same id
		/// + DIFFERENT object (geometry/style changed) = remove old + add new. Never touches the
		/// retained offline `tileOverlay` (that's owned by `installTileOverlay`).
		func syncOverlays(_ overlays: [ClusterMapOverlay], on mapView: MKMapView) {
			let seen = Set(overlays.map { $0.id })
			var toAdd: [ClusterMapOverlay] = []
			var toRemove: [MKOverlay] = []

			// Removals first: any tracked id not present this pass (only OUR overlays — never the
			// tileOverlay). An overlay can come back under a new id, and clearing the old id's
			// style after the new one was stored would leave it unstyled.
			for id in overlaysByID.keys where !seen.contains(id) {
				if let gone = overlaysByID.removeValue(forKey: id) {
					styleByOverlay[ObjectIdentifier(gone.overlay)] = nil
					ownersByOverlay[ObjectIdentifier(gone.overlay)] = nil
					toRemove.append(gone.overlay)
				}
			}

			for entry in overlays {
				if let existing = overlaysByID[entry.id] {
					if existing.overlay === entry.overlay { continue } // unchanged
					toRemove.append(existing.overlay)
					styleByOverlay[ObjectIdentifier(existing.overlay)] = nil
					ownersByOverlay[ObjectIdentifier(existing.overlay)] = nil
				}
				overlaysByID[entry.id] = entry
				styleByOverlay[ObjectIdentifier(entry.overlay)] = entry.style
				ownersByOverlay[ObjectIdentifier(entry.overlay)] = entry.owners.isEmpty ? nil : entry.owners
				toAdd.append(entry)
			}

			if !toRemove.isEmpty { mapView.removeOverlays(toRemove) }
			for entry in toAdd { add(entry, to: mapView) }
		}

		/// Adds an overlay at its level. A basemap layer goes under the overlays already there
		/// that belong above it; MapKit otherwise stacks in the order things were added, which
		/// would put a map imported later over the hillshade.
		private func add(_ entry: ClusterMapOverlay, to mapView: MKMapView) {
			let level = entry.style.level
			// By position in the level: inserting below a sibling puts the overlay over the labels
			// whatever level the sibling is at.
			let siblingOrders = mapView.overlays(in: level).map { styleByOverlay[ObjectIdentifier($0)]?.zOrder ?? 0 }
			if let index = ClusterMapOverlayStyle.insertionIndex(for: entry.style.zOrder, among: siblingOrders) {
				mapView.insertOverlay(entry.overlay, at: index, level: level)
			} else {
				mapView.addOverlay(entry.overlay, level: level)
			}
		}

		// MARK: Decoration diffing (standalone non-clustering markers)

		/// Reconcile standalone (non-clustering) decoration annotations by id — add/remove/move + refresh
		/// content in place, mirroring `sync` but for caller-hosted markers that must never cluster.
		func syncDecorations(_ decorations: [ClusterMapDecoration], on mapView: MKMapView) {
			var seen = Set<AnyHashable>()
			seen.reserveCapacity(decorations.count)
			var toAdd: [DecorationAnnotation] = []
			for deco in decorations {
				seen.insert(deco.id)
				if let existing = decorationsByID[deco.id] {
					existing.content = deco.content
					existing.onTap = deco.onTap
					existing.zPriority = deco.zPriority
					if !Self.coordinatesEqual(existing.coordinate, deco.coordinate) {
						existing.coordinate = deco.coordinate
					}
					if let view = mapView.view(for: existing) as? HostingDecorationView {
						view.configure(content: deco.content)
						view.zPriority = deco.zPriority ?? .defaultUnselected
					}
				} else {
					let annotation = DecorationAnnotation(id: deco.id, coordinate: deco.coordinate, content: deco.content)
					annotation.onTap = deco.onTap
					annotation.zPriority = deco.zPriority
					decorationsByID[deco.id] = annotation
					toAdd.append(annotation)
				}
			}
			let removed = decorationsByID.keys.filter { !seen.contains($0) }
			if !removed.isEmpty {
				let gone = removed.compactMap { decorationsByID.removeValue(forKey: $0) }
				mapView.removeAnnotations(gone)
			}
			if !toAdd.isEmpty { mapView.addAnnotations(toAdd) }
		}

		// MARK: Annotation diffing

		/// Reconcile on-map annotations with `items` by `Item.ID`, touching ONLY what changed.
		///
		///  • New id      → make an `ItemAnnotation`, add it.
		///  • Removed id  → remove its annotation.
		///  • Existing id → update the item in place; move the coordinate ONLY if it changed.
		///
		/// We never `removeAnnotations(all)` + re-add — that flickers and re-runs cluster layout.
		/// Moves mutate the KVO-compliant `coordinate` in place so MapKit animates the existing view.
		func sync(
			items: [Item],
			coordinate: (Item) -> CLLocationCoordinate2D,
			clustering: Bool,
			on mapView: MKMapView
		) {
			let wantClusterID: String? = clustering ? Self.clusterID : nil
			var seen = Set<Item.ID>()
			seen.reserveCapacity(items.count)
			var toAdd: [ItemAnnotation<Item>] = []
			var toReadd: [ItemAnnotation<Item>] = []

			for item in items {
				let id = item.id
				seen.insert(id)
				let coord = coordinate(item)

				if let existing = annotationsByID[id] {
					// Update in place — keeps the same MapKit view (no flicker).
					existing.item = item
					if !Self.coordinatesEqual(existing.coordinate, coord) {
						existing.coordinate = coord // KVO → MapKit animates the move
					}
					// Toggling clustering at runtime requires re-add: clusteringIdentifier is only
					// honored when the annotation is added.
					if existing.clusteringIdentifier != wantClusterID {
						existing.clusteringIdentifier = wantClusterID
						mapView.removeAnnotation(existing)
						toReadd.append(existing)
					} else if let view = mapView.view(for: existing) as? HostingAnnotationView {
						// Refresh a currently-visible view so it reflects the new item snapshot
						// (e.g. an online/offline change).
						view.configure(content: pinContent(item))
					}
				} else {
					let annotation = ItemAnnotation(item: item, coordinate: coord,
													clusteringIdentifier: wantClusterID)
					annotationsByID[id] = annotation
					toAdd.append(annotation)
				}
			}

			// Removals: any tracked id not present this pass.
			let removedIDs = annotationsByID.keys.filter { !seen.contains($0) }
			if !removedIDs.isEmpty {
				let removed = removedIDs.compactMap { annotationsByID.removeValue(forKey: $0) }
				mapView.removeAnnotations(removed)
			}
			if !toReadd.isEmpty { mapView.addAnnotations(toReadd) }
			if !toAdd.isEmpty { mapView.addAnnotations(toAdd) } // MapKit batches & clusters these
		}

		// MARK: MKMapViewDelegate — viewFor hosts SwiftUI in MKAnnotationView

		func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
			// MapKit's blue user-location dot — let MapKit own it.
			if annotation is MKUserLocation { return nil }

			// A cluster MapKit synthesized from our clustered annotations.
			if let cluster = annotation as? MKClusterAnnotation {
				let view = mapView.dequeueReusableAnnotationView(
					withIdentifier: HostingClusterView.reuseID, for: cluster) as? HostingClusterView
				view?.configure(content: clusterContent(cluster.memberAnnotations.count))
				return view
			}

			// One of our item annotations.
			// The offline coverage capsule label (standalone, non-selecting).
			// A standalone decoration (route marker / waypoint), hosted but never clustered.
			if let deco = annotation as? DecorationAnnotation {
				let view = mapView.dequeueReusableAnnotationView(
					withIdentifier: HostingDecorationView.reuseID, for: deco)
				(view as? HostingDecorationView)?.configure(content: deco.content)
				view.isEnabled = (deco.onTap != nil) // tappable for waypoints; route markers stay inert
				// Inert markers (trace route badges and labels) let taps through to the node pins under them.
				view.isUserInteractionEnabled = (deco.onTap != nil)
				view.zPriority = deco.zPriority ?? .defaultUnselected
				return view
			}

			if annotation is OfflineCoverageLabelAnnotation {
				let view = mapView.dequeueReusableAnnotationView(
					withIdentifier: HostingCoverageLabelView.reuseID, for: annotation)
				(view as? HostingCoverageLabelView)?.configure(content: makeOfflineCoverageLabel(dark: coverageDark))
				return view
			}
			
			if let item = annotation as? ItemAnnotation<Item> {
				let view = mapView.dequeueReusableAnnotationView(
					withIdentifier: HostingAnnotationView.reuseID, for: item) as? HostingAnnotationView
				// `for:` already assigned `view.annotation = item`. Mirror clusteringIdentifier onto
				// the VIEW too — MapKit reads it from the annotation view when forming clusters.
				view?.clusteringIdentifier = item.clusteringIdentifier
				view?.configure(content: pinContent(item.item))
				return view
			}

			return nil
		}

		// MARK: Selection — tap a pin → onSelect; tap a cluster → zoom to fit its members

		func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
			if let cluster = view.annotation as? MKClusterAnnotation {
				mapView.deselectAnnotation(cluster, animated: false)
				// Bounding rect of the members' coordinates.
				let rect = cluster.memberAnnotations.reduce(MKMapRect.null) { acc, member in
					acc.union(MKMapRect(origin: MKMapPoint(member.coordinate), size: MKMapSize(width: 0, height: 0)))
				}
				// How far apart are the members on the ground? If they're effectively coincident, zooming
				// to fit can't separate them, so route the members to a disambiguation menu instead.
				let metersPerPoint = MKMetersPerMapPointAtLatitude(cluster.coordinate.latitude)
				// Diagonal (corner-to-corner) of the members' bounding box, so this matches the
				// CLLocation.distance metric the clustering-off pin path uses: a 4x4 m box is ~5.7 m
				// across, not 4 m, and shouldn't be treated as an un-splittable coincident stack.
				let spreadMeters = hypot(rect.size.width, rect.size.height) * metersPerPoint
				if spreadMeters < Self.colocatedSpreadMeters, let onColocatedStack {
					let items = cluster.memberAnnotations.compactMap { ($0 as? ItemAnnotation<Item>)?.item }
					// Only present the picker for a genuine multi-node stack; a lone item (e.g. the rest of
					// the cluster was non-Item annotations) falls through to the normal zoom-to-fit so we
					// never show a one-row "Select a Node (1)". Mirrors the clustering-off `count > 1` guard.
					if items.count > 1 {
						onColocatedStack(items)
						return
					}
				}
				// Otherwise expand the cluster: zoom to the bounding rect of its members.
				if !rect.isNull {
					// Pad generously so members land well inside the viewport.
					var padded = rect.insetBy(dx: -max(rect.size.width * 0.8, 1), dy: -max(rect.size.height * 0.8, 1))
					// Floor the span (~140 m) so a TIGHT cluster still zooms in to a readable street
					// level instead of an imperceptible nudge — otherwise a stubborn "2" never breaks.
					let pointsPerMeter = MKMapPointsPerMeterAtLatitude(cluster.coordinate.latitude)
					let minSpan = 140.0 * pointsPerMeter
					if padded.size.width < minSpan || padded.size.height < minSpan {
						let span = max(minSpan, max(padded.size.width, padded.size.height))
						padded = MKMapRect(x: padded.midX - span / 2, y: padded.midY - span / 2, width: span, height: span)
					}
					mapView.setVisibleMapRect(padded, animated: true)
				}
				return
			}
			if let deco = view.annotation as? DecorationAnnotation {
				deco.onTap?()
				mapView.deselectAnnotation(deco, animated: false)
				return
			}
			if let annotation = view.annotation as? ItemAnnotation<Item> {
				onSelect?(annotation.item)
				// Immediate deselect so re-tapping the SAME pin fires again (sheet binding de-dups).
				mapView.deselectAnnotation(annotation, animated: false)
			}
		}

		// MARK: Map gestures (create waypoint) + delegate
		@objc func handleMapTap(_ gesture: UITapGestureRecognizer) {
			guard gesture.state == .ended, let mapView = gesture.view as? MKMapView else { return }
			onMapTap?(mapView.convert(gesture.location(in: mapView), toCoordinateFrom: mapView))
		}
		@objc func handleMapLongPress(_ gesture: UILongPressGestureRecognizer) {
			guard gesture.state == .began, let mapView = gesture.view as? MKMapView else { return }
			onMapLongPress?(mapView.convert(gesture.location(in: mapView), toCoordinateFrom: mapView))
		}
		/// Reject the gesture when the touch lands on an annotation view, so tapping a pin/marker selects
		/// it (and doesn't also create a waypoint); empty-map touches pass through.
		func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
			guard let mapView = gestureRecognizer.view as? MKMapView else { return true }
			var hit = mapView.hitTest(touch.location(in: mapView), with: nil)
			while let view = hit, view !== mapView {
				if view is MKAnnotationView { return false }
				hit = view.superview
			}
			return true
		}
		func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
			true // coexist with MapKit's own pan/zoom recognizers
		}

		// MARK: Overlay renderer

		func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
			// Offline coverage border — accent rectangle, recolored per appearance.
			if coverageOverlayIDs.contains(ObjectIdentifier(overlay)), let polygon = overlay as? MKPolygon {
				let renderer = MKPolygonRenderer(polygon: polygon)
				renderer.strokeColor = coverageDark ? .systemCyan : .systemBlue
				renderer.fillColor = .clear
				renderer.lineWidth = 4
				renderer.lineJoin = .round
				return renderer
			}
			// Raster tile overlays (imported maps, hillshade, weather radar) — MapKit's tile renderer.
			if let tileOverlay = overlay as? MKTileOverlay {
				let renderer = MKTileOverlayRenderer(tileOverlay: tileOverlay)
				if tileOverlay is WeatherRadarTileOverlay { renderer.alpha = WeatherRadar.opacity }
				return renderer
			}
			// An imported KML ground overlay: an image between four edges.
			if overlay is GroundImageOverlay {
				return GroundImageOverlayRenderer(overlay: overlay)
			}
			// Styled caller overlay (circle / polyline / polygon), style looked up by object identity.
			let style = styleByOverlay[ObjectIdentifier(overlay)] ?? ClusterMapOverlayStyle()
			let renderer: MKOverlayPathRenderer
			switch overlay {
			case let circle as MKCircle: renderer = MKCircleRenderer(circle: circle)
			case let polygon as MKPolygon: renderer = MKPolygonRenderer(polygon: polygon)
			case let polyline as MKPolyline:
				if style.directional {
					let directional = DirectionalPolylineRenderer(polyline: polyline)
					directional.casingColor = style.casingUIColor
					directional.sideOffset = style.sideOffset
					renderer = directional
				} else {
					renderer = MKPolylineRenderer(polyline: polyline)
				}
			case let multi as MKMultiPolyline: renderer = MKMultiPolylineRenderer(multiPolyline: multi)
			case let multi as MKMultiPolygon: renderer = MKMultiPolygonRenderer(multiPolygon: multi)
			default: return MKOverlayRenderer(overlay: overlay)
			}
			renderer.strokeColor = style.strokeUIColor
			renderer.fillColor = style.fillUIColor
			renderer.lineWidth = style.lineWidth
			renderer.lineDashPattern = style.lineDash
			renderer.lineDashPhase = style.lineDashPhase
			renderer.lineCap = style.lineCap
			renderer.alpha = isHiddenByCluster(overlay) ? 0 : 1
			if let widthAtZoom = style.widthAtZoom {
				applyZoomWidth(widthAtZoom, to: renderer, zoom: zoomLevel(of: mapView))
			}
			return renderer
		}

		// MARK: Widths that follow the zoom

		/// The map zoom at the center of the view, from the map distance across 100 points there.
		/// Unlike `visibleMapRect`, whose width grows as the map turns, this stays put when the
		/// map is rotated.
		private func zoomLevel(of mapView: MKMapView) -> Double {
			let center = CGPoint(x: mapView.bounds.midX, y: mapView.bounds.midY)
			let span: CGFloat = 100
			let left = MKMapPoint(mapView.convert(CGPoint(x: center.x - span / 2, y: center.y), toCoordinateFrom: mapView))
			let right = MKMapPoint(mapView.convert(CGPoint(x: center.x + span / 2, y: center.y), toCoordinateFrom: mapView))
			let mapDistance = hypot(right.x - left.x, right.y - left.y)
			guard mapDistance > 0, mapDistance.isFinite else { return 0 }
			return OfflineMapPalette.zoomLevel(zoomScale: span / mapDistance)
		}

		/// Sets a renderer's width for `zoom`; true when that changed it.
		@discardableResult
		private func applyZoomWidth(_ widthAtZoom: (Double) -> CGFloat, to renderer: MKOverlayPathRenderer, zoom: Double) -> Bool {
			let width = widthAtZoom(zoom)
			let alpha: CGFloat = width > 0 ? 1 : 0
			guard abs(renderer.lineWidth - width) > 0.01 || renderer.alpha != alpha else { return false }
			renderer.lineWidth = width
			renderer.alpha = alpha
			return true
		}

		/// Sets the zoom-width overlays (the offline map's roads) for the zoom the map has settled at.
		/// MapKit's own line renderers are kept, so they draw with the rest of the map; the width
		/// steps when a zoom gesture ends. Only a renderer whose width changed is redrawn, so a pan
		/// redraws nothing and a small zoom across a road's first stop still shows it.
		func refreshZoomWidths(on mapView: MKMapView) {
			let zoom = zoomLevel(of: mapView)
			for entry in overlaysByID.values {
				guard let widthAtZoom = entry.style.widthAtZoom,
					  let renderer = mapView.renderer(for: entry.overlay) as? MKOverlayPathRenderer,
					  applyZoomWidth(widthAtZoom, to: renderer, zoom: zoom) else { continue }
				renderer.setNeedsDisplay()
			}
		}

		// MARK: Overlays of clustered items

		private func isHiddenByCluster(_ overlay: MKOverlay) -> Bool {
			guard let owners = ownersByOverlay[ObjectIdentifier(overlay)] else { return false }
			return owners.allSatisfy(clusteredIDs.contains)
		}

		/// Hides the overlays whose items have all gone into clusters, and shows them again when the
		/// clusters break up.
		func refreshClusteredOverlays(on mapView: MKMapView) {
			guard !ownersByOverlay.isEmpty else { return }
			let clustered = Set(mapView.annotations
				.compactMap { $0 as? MKClusterAnnotation }
				.flatMap(\.memberAnnotations)
				.compactMap { ($0 as? ItemAnnotation<Item>).map { AnyHashable($0.identifier) } })
			guard clustered != clusteredIDs else { return }
			clusteredIDs = clustered
			for entry in overlaysByID.values where !entry.owners.isEmpty {
				mapView.renderer(for: entry.overlay)?.alpha = isHiddenByCluster(entry.overlay) ? 0 : 1
			}
		}

		/// Clusters form and break up as views come and go.
		func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
			refreshClusteredOverlays(on: mapView)
		}

		// MARK: Camera write-back (user gestures → region binding), loop-guarded

		func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
			updatePitchControl(for: mapView)
			refreshClusteredOverlays(on: mapView)
			refreshZoomWidths(on: mapView)
			// Ignore the callback caused by our own external write (guard #1).
			guard !isApplyingExternalRegion else {
				isApplyingExternalRegion = false
				return
			}
			// Caller is driving the camera (e.g. a flyover) — don't write the binding / re-render.
			guard !suppressRegionUpdates else { return }
			guard let regionBinding else { return }
			let newRegion = mapView.region
			// Skip no-op writes so we don't thrash SwiftUI state (guard #2).
			if let current = regionBinding.wrappedValue,
			   regionsApproximatelyEqual(current, newRegion) { return }
			isUpdatingRegionFromMap = true
			defer { isUpdatingRegionFromMap = false }
			regionBinding.wrappedValue = newRegion
		}

		// MARK: Helpers

		static func coordinatesEqual(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
			// ~1e-7° (~1 cm) is below MapKit's display resolution — don't churn on float noise.
			abs(a.latitude - b.latitude) < 1e-7 && abs(a.longitude - b.longitude) < 1e-7
		}

		/// Loose equality so float jitter from MapKit doesn't count as "the binding changed".
		/// (`MKCoordinateRegion` is intentionally not made `Equatable` — a fuzzy global `==` would
		/// silently weaken every guard that uses it.)
		func regionsApproximatelyEqual(_ a: MKCoordinateRegion, _ b: MKCoordinateRegion) -> Bool {
			let centerTolerance = 1e-5, spanTolerance = 1e-5
			return abs(a.center.latitude - b.center.latitude) < centerTolerance &&
				   abs(a.center.longitude - b.center.longitude) < centerTolerance &&
				   abs(a.span.latitudeDelta - b.span.latitudeDelta) < spanTolerance &&
				   abs(a.span.longitudeDelta - b.span.longitudeDelta) < spanTolerance
		}
	}
}

// MARK: - Convenience initializer: default cluster badge

extension ClusterMapView where Cluster == ClusterBadge {
	/// `Map`-like init that uses the built-in count badge for clusters, so callers only supply the pin.
	init(
		items: [Item],
		coordinate: @escaping (Item) -> CLLocationCoordinate2D,
		region: Binding<MKCoordinateRegion?>? = nil,
		cameraCommand: ClusterMapCameraCommand? = nil,
		clustering: Bool = true,
		onSelect: ((Item) -> Void)? = nil,
		onColocatedStack: (([Item]) -> Void)? = nil,
		configuration: ClusterMapConfiguration = .init(),
		overlays: [ClusterMapOverlay] = [],
		coverageAreas: [GeoBounds] = [],
		decorations: [ClusterMapDecoration] = [],
		onMapTap: ((CLLocationCoordinate2D) -> Void)? = nil,
		onMapLongPress: ((CLLocationCoordinate2D) -> Void)? = nil,
		onMapCreated: ((MKMapView) -> Void)? = nil,
		suppressRegionUpdates: Bool = false,
		@ViewBuilder content pinContent: @escaping (Item) -> Pin
	) {
		self.init(items: items,
				  coordinate: coordinate,
				  region: region,
				  cameraCommand: cameraCommand,
				  clustering: clustering,
				  onSelect: onSelect,
				  onColocatedStack: onColocatedStack,
				  configuration: configuration,
				  overlays: overlays,
				coverageAreas: coverageAreas,
				decorations: decorations,
				onMapTap: onMapTap,
				onMapLongPress: onMapLongPress,
				onMapCreated: onMapCreated,
				suppressRegionUpdates: suppressRegionUpdates,
				  content: pinContent,
				  clusterContent: { ClusterBadge(count: $0) })
	}
}

// MARK: - Backing MKAnnotation that carries the item by identity

/// One MapKit annotation per caller item. MapKit requires `MKAnnotation` to be a class, so this is
/// a reference type carrying the strongly-typed `item` plus its stable id. `coordinate` is
/// `@objc dynamic` so mutating it in place is KVO-observed by MapKit and animates the existing view.
private final class ItemAnnotation<Item: Identifiable>: NSObject, MKAnnotation {
	@objc dynamic var coordinate: CLLocationCoordinate2D
	/// Current item, replaced in place on update so the hosted view refreshes without the annotation
	/// losing its MapKit identity (and thus its on-screen view + cluster membership).
	var item: Item
	let identifier: Item.ID
	/// Non-nil enables clustering for this annotation; MapKit groups equal identifiers.
	var clusteringIdentifier: String?

	init(item: Item, coordinate: CLLocationCoordinate2D, clusteringIdentifier: String?) {
		self.item = item
		self.identifier = item.id
		self.coordinate = coordinate
		self.clusteringIdentifier = clusteringIdentifier
		super.init()
	}
}

/// Type-erased hook so `HostingAnnotationView` can read `clusteringIdentifier` off any
/// `ItemAnnotation<…>` without naming the concrete `Item`.
private protocol AnyClusteredAnnotation {
	var anyClusteringIdentifier: String? { get }
}
extension ItemAnnotation: AnyClusteredAnnotation {
	var anyClusteringIdentifier: String? { clusteringIdentifier }
}

// MARK: - Hosting annotation views (SwiftUI inside MKAnnotationView via UIHostingConfiguration)
//
// NOTE: `MKAnnotationView` is NOT a `contentConfiguration` host (only cells / list content views
// are), so `view.contentConfiguration = UIHostingConfiguration { … }` does NOT compile against it.
// We instead call `UIHostingConfiguration().makeContentView()` — a public iOS-16 API returning a
// self-sizing `UIView & UIContentView` — and embed THAT once, swapping only its `.configuration`
// on reuse so the SwiftUI host (and any running animation) survives recycling.

/// Common base: keeps one hosting content view alive and re-applies a fresh `UIHostingConfiguration`
/// on each `configure(content:)`, sizing the annotation view to the SwiftUI content.
private class HostingAnnotationViewBase: MKAnnotationView {
	/// The persistent `UIView & UIContentView` made from a `UIHostingConfiguration`.
	private var hostContentView: (UIView & UIContentView)?
	/// The view's size as a share of what it draws. MapKit clusters views whose frames touch, so a
	/// smaller frame lets pins overlap before they merge. The content draws past the frame, and
	/// taps anywhere on it still land.
	var collisionScale: CGFloat = 1

	override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
		super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
		// Let the SwiftUI content extend beyond the view's nominal bounds (e.g. the 50pt pulse halo).
		clipsToBounds = false
		collisionMode = .circle
		backgroundColor = .clear
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	/// (Re)host `content`. Builds the hosting content view once; afterwards just swaps its
	/// `configuration`, so the SwiftUI host persists across reuse.
	func configure(content: AnyView) {
		let configuration = UIHostingConfiguration { content }.margins(.all, 0)
		if let hostContentView {
			hostContentView.configuration = configuration
		} else {
			let view = configuration.makeContentView()
			view.translatesAutoresizingMaskIntoConstraints = false
			addSubview(view)
			NSLayoutConstraint.activate([
				view.centerXAnchor.constraint(equalTo: centerXAnchor),
				view.centerYAnchor.constraint(equalTo: centerYAnchor)
			])
			hostContentView = view
		}
		// Size the annotation view to the hosted content so hit-testing / anchoring are correct.
		let target = hostContentView?.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
			?? CGSize(width: 40, height: 40)
		// Resize about the center: MapKit has already placed the center on the coordinate, and
		// changing the frame from its old corner would move the pin until the next layout.
		bounds = CGRect(origin: .zero, size: CGSize(width: max(target.width * collisionScale, 1),
													height: max(target.height * collisionScale, 1)))
		centerOffset = .zero // MapKit places the view's CENTER on the coordinate — what we want.
	}

	/// Taps land anywhere on the drawn content, which can be larger than the frame.
	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		if let hostContentView, hostContentView.frame.contains(point) { return true }
		return super.point(inside: point, with: event)
	}
}

/// How much of a pin or cluster badge counts when MapKit decides what to merge. Half the circle:
/// pins can overlap by half before they merge, so the map groups only pins that would cover each
/// other's names.
enum ClusterMapCollision {
	static let scale: CGFloat = 0.5
}

/// Hosts an arbitrary SwiftUI pin. Registered with the map so MapKit dequeues / reuses it.
private final class HostingAnnotationView: HostingAnnotationViewBase {
	static let reuseID = "ClusterMapView.pin"

	override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
		super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
		collisionScale = ClusterMapCollision.scale
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	/// MapKit reads `clusteringIdentifier` off the annotation VIEW when forming clusters; mirror the
	/// annotation's identifier onto the view whenever the (reused) annotation is reassigned.
	override var annotation: MKAnnotation? {
		didSet {
			if let clustered = annotation as? AnyClusteredAnnotation {
				clusteringIdentifier = clustered.anyClusteringIdentifier
			}
		}
	}
}

/// Hosts an arbitrary SwiftUI cluster badge.
private final class HostingClusterView: HostingAnnotationViewBase {
	static let reuseID = "ClusterMapView.cluster"

	override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
		super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
		displayPriority = .defaultHigh // clusters win over individual pins when they overlap
		collisionScale = ClusterMapCollision.scale
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - Offline coverage label (the "OFFLINE MAP" capsule, hosted like a pin)

/// Standalone, non-clustering, non-selectable annotation marking the offline coverage area with the
/// "OFFLINE MAP" capsule tab (mirrors the SwiftUI map's label).
/// Standalone, non-clustering annotation carrying an arbitrary SwiftUI view by value.
private final class DecorationAnnotation: NSObject, MKAnnotation {
	let id: AnyHashable
	@objc dynamic var coordinate: CLLocationCoordinate2D
	var content: AnyView
	var onTap: (() -> Void)?
	var zPriority: MKAnnotationViewZPriority?
	init(id: AnyHashable, coordinate: CLLocationCoordinate2D, content: AnyView) {
		self.id = id; self.coordinate = coordinate; self.content = content
	}
}

/// Hosts a caller decoration's SwiftUI view. Never clusters.
private final class HostingDecorationView: HostingAnnotationViewBase {
	static let reuseID = "ClusterMapView.decoration"
	override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
		super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
		// isEnabled is set per-decoration in viewFor (tappable for waypoints, inert for route markers).
	}
	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class OfflineCoverageLabelAnnotation: NSObject, MKAnnotation {
	@objc dynamic var coordinate: CLLocationCoordinate2D
	init(coordinate: CLLocationCoordinate2D) { self.coordinate = coordinate }
}

/// Hosts the offline coverage capsule label. Not a tap target and never decluttered away.
private final class HostingCoverageLabelView: HostingAnnotationViewBase {
	static let reuseID = "ClusterMapView.coverageLabel"
	override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
		super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
		isEnabled = false           // a label, not selectable
		displayPriority = .required // never hidden by decluttering
	}
	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// The "OFFLINE MAP" capsule view shown on the offline coverage area, matching the SwiftUI map.
private func makeOfflineCoverageLabel(dark: Bool) -> AnyView {
	let accent: Color = dark ? .cyan : .blue
	return AnyView(
		Text("OFFLINE MAP")
			.font(.system(size: 11, weight: .heavy))
			.tracking(0.5)
			.foregroundStyle(.white)
			.padding(.horizontal, 8)
			.padding(.vertical, 4)
			.background(Capsule().fill(accent))
			.shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
	)
}

// MARK: - Default cluster badge (a SwiftUI view, hosted just like the pins)

/// The built-in cluster count badge used by the convenience initializer.
struct ClusterBadge: View {
	let count: Int

	var body: some View {
		Text("\(count)")
			.font(.system(size: 15, weight: .bold, design: .rounded))
			.foregroundStyle(.white)
			.padding(8)
			.frame(minWidth: 34, minHeight: 34)
			.background(
				Circle().fill(Color.accentFill)
					.overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 2))
			)
			.shadow(color: .black.opacity(0.25), radius: 2, y: 1)
	}
}
