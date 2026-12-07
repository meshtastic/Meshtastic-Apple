import Combine
import SwiftData
import OSLog
import SwiftUI

@MainActor
class Router: ObservableObject {

	@Published
	var selectedTab: NavigationState.Tab

	/// Why a map file handed to the app (Open In, AirDrop, Files) could not be imported, for the
	/// main window to show. Nil when there is nothing to say.
	@Published
	var mapImportError: String?

	/// Transient deep-link *command* for the Messages tab (carries the channelId/userNum payload).
	/// Set by `route(url:)` / restoration and consumed exactly once by the Messages view, which
	/// resolves it into a selected conversation and then clears it. Kept separate from
	/// `messagesSection` so the one-shot payload never reaches the sidebar selection and so a later
	/// tab re-appear can't re-resolve it and snap the user back into the notified conversation.
	@Published
	var messagesState: MessagesNavigationState?

	/// Durable, payload-free Messages sidebar/section selection (`.channels()` / `.directMessages()`
	/// / nil). Drives the sidebar `List` selection and the content column. Because it only ever
	/// holds payload-free values it always matches a sidebar row, keeping the collapsed
	/// `NavigationSplitView` back stack intact. Survives across tab switches; reset by `popToRoot`.
	@Published
	var messagesSection: MessagesNavigationState?

	@Published
	var mapState: MapNavigationState?

	@Published
	var settingsPath: [SettingsNavigationState] = []

	/// The control a search result asked for, cleared by the screen that honours it.
	/// Separate from `settingsPath` because the path is also how deep links and restored
	/// state name a screen, and neither singles out a control.
	///
	/// Set it through `navigate(toSetting:focusing:)` rather than directly: a request
	/// left behind by navigation that never reached the screen owning that field would
	/// be picked up later by whichever screen does own it.
	@Published
	private(set) var settingsFieldFocus: FieldIdentity?

	/// Opens a settings screen, optionally asking it to single out one control.
	/// Any earlier request is dropped, so only the most recent navigation can scroll.
	func navigate(toSetting setting: SettingsNavigationState, focusing field: FieldIdentity? = nil) {
		settingsFieldFocus = field
		settingsPath = [setting]
	}

	/// Called by the screen that honoured the request, and by any navigation that did
	/// not come from a search result.
	func clearSettingsFieldFocus() {
		settingsFieldFocus = nil
	}

	@Published
	var discoveryShowHistory: Bool = false

	/// A connect link waiting for the person to confirm. The main window asks once onboarding is
	/// out of the way, and clears it either way.
	@Published
	var connectLinkRequest: ConnectLink?

	/// A TCP radio, as `host:port`, that a confirmed connect link asked Connect to connect to.
	/// Connect clears it when it starts.
	@Published
	var pendingTCPConnection: String?

	/// Computed property that assembles the individual per-tab properties into a `NavigationState`.
	/// Provided for backward compatibility (e.g. tests) and convenience.
	var navigationState: NavigationState {
		get {
			return NavigationState(
				selectedTab: selectedTab,
				messages: messagesState,
				nodeListSelectedNodeNum: selectedNodeNum,
				map: mapState,
				settings: settingsPath.last
			)
		}
		set {
			selectedTab = newValue.selectedTab
			messagesState = newValue.messages
			messagesSection = newValue.messages?.sidebarSection
			selectedNodeNum = newValue.nodeListSelectedNodeNum
			mapState = newValue.map
			if let setting = newValue.settings {
				settingsPath = [setting]
				settingsFieldFocus = nil
			} else {
				settingsPath = []
				settingsFieldFocus = nil
			}
		}
	}

	/// The currently selected node in the NavigationSplitView detail pane.
	@Published var selectedNodeNum: Int64? {
		// A widget's request to open a node's metrics log is for that node only:
		// moving to another node, or to none, drops it, so a later visit opens plain details.
		didSet {
			if let metricsLogRequest, metricsLogRequest.nodeNum != selectedNodeNum {
				self.metricsLogRequest = nil
			}
		}
	}
	/// What a node link asks node details to show: a metrics log on top, from the Telemetry
	/// widget, or with no log the details themselves, closing a log already open for that
	/// node. Node details clears it once it has acted on it.
	@Published var metricsLogRequest: MetricsLogRequest?

	struct MetricsLogRequest: Equatable {
		let nodeNum: Int64
		let log: NodeMetricsLog?
	}

	// MARK: Node Object ID Cache

	/// In-memory cache mapping node numbers to their SwiftData `PersistentIdentifier` for O(1) lookups.
	/// Thread-safe by virtue of Router's @MainActor isolation — all access is on the main thread.
	private var nodeObjectIDCache: [Int64: PersistentIdentifier] = [:]

	/// Updates the node cache from a set of fetched nodes. Call this when the node list changes.
	func updateNodeIndex<C: Collection>(from nodes: C) where C.Element: NodeInfoEntity {
		nodeObjectIDCache = Dictionary(
			nodes.map { ($0.num, $0.persistentModelID) },
			uniquingKeysWith: { _, new in new }
		)
	}

	/// Looks up a node using the in-memory cache for O(1) performance, falling back to a SwiftData fetch.
	func cachedNodeInfo(id: Int64, context: ModelContext) -> NodeInfoEntity? {
		if let persistentID = nodeObjectIDCache[id] {
			if let node = context.model(for: persistentID) as? NodeInfoEntity {
				return node
			}
			// Stale entry (object deleted or faulted) — evict and fall back to a fresh fetch
			nodeObjectIDCache.removeValue(forKey: id)
		}
		// Cache miss — fall back to standard fetch
		let node = getNodeInfo(id: id, context: context)
		if let node {
			nodeObjectIDCache[id] = node.persistentModelID
		}
		return node
	}

	private var cancellables: Set<AnyCancellable> = []

	init(
		navigationState: NavigationState = NavigationState(
			selectedTab: .connect
		)
	) {
		self.selectedTab = navigationState.selectedTab
		self.messagesState = navigationState.messages
		self.messagesSection = navigationState.messages?.sidebarSection
		if let num = navigationState.nodeListSelectedNodeNum {
			self.selectedNodeNum = num
		}
		self.mapState = navigationState.map
		if let setting = navigationState.settings {
			self.settingsPath = [setting]
			settingsFieldFocus = nil
		}

		$selectedTab.sink { tab in
			Logger.services.info("🛣 [App] Routed to \(tab.rawValue, privacy: .public)")
		}.store(in: &cancellables)
	}

	/// A `meshtastic:` link the router handles: `meshtastic:///<path>`, or `meshtastic://meshtastic/<path>`
	/// as firmware and provisioning tools print them. Contact and channel links are handled first.
	nonisolated static func isRoutable(_ url: URL) -> Bool {
		guard url.scheme?.lowercased() == "meshtastic" else { return false }
		let host = url.host ?? ""
		return host.isEmpty || host.lowercased() == "meshtastic"
	}

	func route(url: URL) {
		guard url.scheme?.lowercased() == "meshtastic" else {
			Logger.services.error("🛣 [App] Received routing URL \(url, privacy: .public) with invalid scheme. Ignoring route.")
			return
		}
		guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
			Logger.services.error("🛣 [App] Received routing URL \(url, privacy: .public) with invalid host path. Ignoring route.")
			return
		}

		if components.path == "/messages" {
			routeMessages(components)
		} else if components.path == "/connect" {
			selectedTab = .connect
		} else if components.path == "/connections" {
			routeConnections(components)
		} else if components.path == "/nodes" {
			routeNodes(components)
		} else if components.path == "/map" {
			routeMap(components)
		} else if components.path.hasPrefix("/settings") {
			routeSettings(components)
		} else {
			Logger.services.warning("🛣 [App] Failed to route url: \(url, privacy: .public)")
		}
	}

	// MARK: Routing Helpers

	private func routeMessages(
		_ components: URLComponents
	) {
		let channelId = components.queryItems?
			.first(where: { $0.name == "channelId" })?
			.value
			.flatMap(Int32.init)
		let userNum = components.queryItems?
			.first(where: { $0.name == "userNum" })?
			.value
			.flatMap(Int64.init)
		let messageId = components.queryItems?
			.first(where: { $0.name == "messageId" })?
			.value
			.flatMap(Int64.init)

		let state: MessagesNavigationState? = if let channelId {
			.channels(channelId: channelId, messageId: messageId)
		} else if let userNum {
			.directMessages(userNum: userNum, messageId: messageId)
		} else {
			nil
		}
		selectedTab = .messages
		messagesState = state
		messagesSection = state?.sidebarSection
	}

	/// A connect link. A good one waits for the person to confirm; one with a missing, malformed or
	/// unknown address opens Connect without connecting.
	private func routeConnections(_ components: URLComponents) {
		guard let link = ConnectLink.parse(components) else {
			Logger.services.warning("🛣 [App] Connect link has no usable address; opening Connect")
			selectedTab = .connect
			return
		}
		connectLinkRequest = link
	}

	private func routeNodes(_ components: URLComponents) {
		let nodeId = components.queryItems?
			.first(where: { $0.name == "nodenum" })?
			.value
			.flatMap(Int64.init)

		let log = components.queryItems?
			.first(where: { $0.name == "metrics" })?
			.value
			.flatMap(NodeMetricsLog.init(rawValue:))

		selectedTab = .nodes
		if let nodeId {
			selectedNodeNum = nodeId
			metricsLogRequest = MetricsLogRequest(nodeNum: nodeId, log: log)
		} else {
			selectedNodeNum = nil
			metricsLogRequest = nil
		}
	}

	func navigateToNodeDetail(nodeNum: Int64) {
		Logger.services.info("🛣 [App] Direct route to node detail \(nodeNum, privacy: .public)")
		selectedTab = .nodes
		selectedNodeNum = nodeNum
	}

	func popToRoot(tab: NavigationState.Tab) {
		switch tab {
		case .messages:
			messagesState = nil
			messagesSection = nil
		case .nodes:
			selectedNodeNum = nil
			metricsLogRequest = nil
		case .map:
			mapState = nil
		case .settings:
			settingsPath = []
			settingsFieldFocus = nil
		default:
			break
		}
	}

	/// Drops every detail stack in this window. Leaves `selectedTab` alone so a
	/// store reset can unmount doomed model objects without dragging every
	/// window onto the same tab.
	func popAllStacks() {
		popToRoot(tab: .messages)
		popToRoot(tab: .nodes)
		popToRoot(tab: .map)
		popToRoot(tab: .settings)
		discoveryShowHistory = false
	}

	/// `meshtastic:///map?spatial=1[&nodenum=N]` asks for the spatial map volume. On visionOS that is
	/// the whole route: the main window opens the volume and stays on its tab. Elsewhere there is no
	/// volume and the URL routes like `/map`.
	@Published private(set) var spatialMapRequest: SpatialMapOpenRequest?

	func claimSpatialMapRequest() -> SpatialMapOpenRequest? {
		guard let spatialMapRequest else { return nil }
		self.spatialMapRequest = nil
		return spatialMapRequest
	}

	nonisolated static func spatialMapRequest(in components: URLComponents) -> SpatialMapOpenRequest? {
		let spatial = components.queryItems?.first(where: { $0.name == "spatial" })?.value
		guard spatial == "1" || spatial == "true" else { return nil }
		let nodeNum = components.queryItems?
			.first(where: { $0.name == "nodenum" })?
			.value
			.flatMap(Int64.init)
		return SpatialMapOpenRequest(nodeNum: nodeNum)
	}

	private func routeMap(_ components: URLComponents) {
		#if os(visionOS)
		if let request = Self.spatialMapRequest(in: components) {
			spatialMapRequest = request
			return
		}
		#endif
		let nodeId = components.queryItems?
			.first(where: { $0.name == "nodenum" })?
			.value
			.flatMap(Int64.init)
		let waypointId = components.queryItems?
			.first(where: { $0.name == "waypointId" })?
			.value
			.flatMap(Int64.init)
		let traceRouteId = components.queryItems?
			.first(where: { $0.name == "tracerouteId" })?
			.value
			.flatMap(Int64.init)

		// `coverage=1` opens the coverage estimate form for the node.
		let wantsCoverage = components.queryItems?.contains { $0.name == "coverage" && $0.value == "1" } == true

		selectedTab = .map
		mapState = if let nodeId, wantsCoverage {
			.coverageEstimate(nodeId)
		} else if let nodeId {
			.selectedNode(nodeId)
		} else if let waypointId {
			.waypoint(waypointId)
		} else if let traceRouteId {
			.traceRoute(traceRouteId)
		} else {
			nil
		}
	}

	/// Imports a GeoJSON, KML or KMZ map overlay handed to the app as a file URL — e.g. via "Open in Meshtastic"
	/// from the Share Sheet, the Files app, or a drag-and-drop — reusing the same pipeline as the
	/// in-app file picker. Called from `onOpenURL` for file URLs, which is a distinct path from
	/// `route(url:)` (that only handles `meshtastic://` scheme URLs).
	func importMapFile(url: URL) {
		if OfflineMapImportValidator.format(for: url) != nil {
			importOfflineMap(url: url)
			return
		}
		selectedTab = .map

		Task {
			do {
				let metadata = try await MapDataManager.shared.processUploadedFile(from: url)
				Logger.services.info("🗺️ [App] Imported '\(metadata.originalName, privacy: .public)' (\(metadata.overlayCount, privacy: .public) overlays) via Open In.")
			} catch {
				Logger.services.error("🗺️ [App] Open In map import failed: \(error.localizedDescription, privacy: .public)")
				mapImportError = error.localizedDescription
			}
		}
	}

	/// Imports an offline basemap handed to the app through Files, AirDrop, or Open In.
	func importOfflineMap(url: URL) {
		selectedTab = .map
		let hasAccess = url.startAccessingSecurityScopedResource()
		Task { @MainActor in
			defer {
				if hasAccess { url.stopAccessingSecurityScopedResource() }
			}
			do {
				let region = try await OfflineMapManager.shared.importOfflineMap(from: url)
				Logger.services.info("🗺️ [Offline] Imported '\(region.name, privacy: .private)' via Open In.")
			} catch {
				Logger.services.error("🗺️ [Offline] Map archive import failed: \(error.localizedDescription, privacy: .private)")
			}
		}
	}

	private func routeSettings(_ components: URLComponents) {
		let segments = components.path
			.split(separator: "/")
			.dropFirst()
			.map(String.init)

		let settingFromPath = segments.first
			.flatMap(SettingsNavigationState.init(rawValue:))

		selectedTab = .settings
		if let settingFromPath {
			settingsPath = [settingFromPath]
			settingsFieldFocus = nil
		} else {
			settingsPath = []
			settingsFieldFocus = nil
		}

		if settingFromPath == .localMeshDiscovery && segments.count > 1 && segments[1] == "history" {
			discoveryShowHistory = true
		}
	}
}

/// The open windows' routers.
///
/// A node switch has to pop detail views on every window before it touches the
/// store, and that pop has to happen in the call, not on a later `onChange`:
/// the views are still mounted, holding model objects the reset is about to
/// destroy. Each window registers the router it owns. This does not own a tab.
///
/// Not itself main-actor isolated: `AppState` is created and passed into the
/// packet actor, and a main-actor type cannot live on it. Every method hops
/// to the main actor before touching a router. The dictionary is only used
/// from those methods.
final class SceneRouters: @unchecked Sendable {
	private var routers: [UUID: Router] = [:]
	/// Stacks that aren't a router's: the page stack of a panel in the immersive space, whose
	/// pages hold the same model objects a detail view does.
	private var stacks: [UUID: @MainActor () -> Void] = [:]

	@MainActor
	@discardableResult
	func register(_ router: Router) -> UUID {
		let id = UUID()
		routers[id] = router
		return id
	}

	/// Registers a stack to pop with the routers' stacks.
	@MainActor
	@discardableResult
	func register(stack popAll: @escaping @MainActor () -> Void) -> UUID {
		let id = UUID()
		stacks[id] = popAll
		return id
	}

	@MainActor
	func unregister(_ id: UUID) {
		routers.removeValue(forKey: id)
		stacks.removeValue(forKey: id)
	}

	@MainActor
	func popAllStacks() {
		for router in Array(routers.values) {
			router.popAllStacks()
		}
		for popAll in Array(stacks.values) {
			popAll()
		}
	}
}
