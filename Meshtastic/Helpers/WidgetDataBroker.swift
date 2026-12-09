//
//  WidgetDataBroker.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 10/16/26.
//
//  Builds WidgetSnapshots from the database and tells WidgetKit when to reload.
//  Runs only in the app process; the widget extension just reads the snapshot.
//
//  Reload budget: WidgetKit allows roughly 40-70 background reloads per widget
//  per day, so refreshes are debounced (a node DB dump is one write, not
//  hundreds) and each widget kind has a minimum reload interval. Widgets render
//  ages with relative dates, so nothing looks frozen between reloads.
//

import Combine
import Foundation
import OSLog
import SwiftData
import WidgetKit

@MainActor
final class WidgetDataBroker {
	static let shared = WidgetDataBroker()

	/// Widget kind identifiers. The widgets ship in later pull requests;
	/// reloading a kind nobody has added yet is a no-op.
	enum Kind: String, CaseIterable {
		case stats = "MeshLocalStats"
		case tracker = "MeshNodeTracker"
		case messages = "MeshMessages"
		case map = "MeshNodeMap"
		case telemetry = "MeshTelemetry"
	}

	enum Trigger: Hashable {
		case connection   // connect, disconnect, state changes
		case config       // config complete, DB dump saved, channel saves
		case messages     // ingest or mark-read (via .meshMessagesDidChange)
		case localStats   // 15-minute LocalStats telemetry
		case displayNames // a node's local display name changed
		case telemetry  // environment, power or air quality telemetry from any node
	}

	private var cancellables = Set<AnyCancellable>()
	private var pendingRefresh: Task<Void, Never>?
	/// The build in progress. Builds run one at a time so an older one can't finish last and
	/// overwrite a newer snapshot.
	private var buildInFlight: Task<Void, Never>?
	/// Triggers that arrived during the current debounce window. The reload plan
	/// is the union over all of them — keeping only the newest trigger dropped
	/// the earlier triggers' reload kinds.
	private var pendingTriggers: Set<Trigger> = []
	/// When the oldest pending trigger arrived, so a steady stream of triggers
	/// can't postpone the write past the ceiling.
	private var pendingSince: Date?
	private var lastReload: [Kind: Date] = [:]
	/// A map reload that was due while a map render was in flight.
	private var mapReloadDeferred = false
	/// An Environment reload held back by its floor, sent when the floor has passed.
	private var deferredTelemetryReload: Task<Void, Never>?
	/// Nodes with environment, power or air quality readings, newest first, so the Telemetry widget can offer
	/// nodes outside the recently heard ones. Nil until the first build looks them up; after
	/// that, saved readings keep it current without scanning telemetry again.
	private var telemetryNodeNums: [Int64]?
	/// How many nodes the snapshot carries for their environment readings alone.
	nonisolated static let telemetryNodeLimit = 12
	/// LocalStats are keyed to the radio that produced them so a radio switch
	/// can't show the previous radio's counters as the new one's.
	private var latestLocalStats: LocalStatsSnapshot?
	private var latestLocalStatsNodeNum: Int64?
	/// Keeps DM-partner resolution working for the snapshot written right after
	/// a disconnect clears activeDeviceNum.
	private var lastKnownRadioNum: Int64?
	/// Connection flap damping: a reconnect storm fires updateState repeatedly,
	/// but only a change of (state, radio) earns the immediate reload plan — a
	/// radio switch that settles inside one debounce window must still reload.
	private var lastWrittenConnectionKey: String?
	/// Message-reload damping: immediate only when unread counts or the newest
	/// message actually changed, so a busy channel can't exhaust the budget.
	private var lastWrittenMessagesKey: String?

	private init() {
		// Widgets name nodes by local display names, so a rename rebuilds them.
		NotificationCenter.default.addObserver(forName: NodeDisplayNameStore.didChangeNotification, object: nil, queue: .main) { _ in
			MainActor.assumeIsolated { WidgetDataBroker.shared.refresh(.displayNames) }
		}
	}

	/// Called once at app launch. Message changes funnel through the existing
	/// .meshMessagesDidChange notification, which covers ingest and mark-read.
	func start() {
		NotificationCenter.default.publisher(for: .meshMessagesDidChange)
			.debounce(for: .seconds(2), scheduler: DispatchQueue.main)
			.sink { [weak self] _ in self?.refresh(.messages) }
			.store(in: &cancellables)
	}

	/// LocalStats arrive on the MeshPackets actor; it passes plain values here,
	/// along with the radio they belong to.
	func updateLocalStats(_ stats: LocalStatsSnapshot, nodeNum: Int64) {
		// The firmware replays buffered packets after the node DB dump (#2582);
		// never let a replayed, older LocalStats overwrite fresher counters.
		if nodeNum == latestLocalStatsNodeNum,
		   let current = latestLocalStats,
		   stats.statsAt < current.statsAt {
			return
		}
		latestLocalStats = stats
		latestLocalStatsNodeNum = nodeNum
		refresh(.localStats)
	}

	/// Called after environment telemetry from `nodes` is saved.
	func telemetryReadingsSaved(from nodes: Set<Int64>) {
		if let known = telemetryNodeNums {
			telemetryNodeNums = Array((Array(nodes) + known.filter { !nodes.contains($0) }).prefix(Self.telemetryNodeLimit))
		}
		refresh(.telemetry)
	}

	func refresh(_ trigger: Trigger) {
		pendingTriggers.insert(trigger)
		// Trailing debounce: coalesce the burst, then build once with every
		// trigger that arrived during the window. A 5 s ceiling (same as
		// MeshPackets.scheduleDebouncedSave) keeps a steady stream — a node DB
		// dump changes connection state per node — from postponing forever.
		let since = pendingSince ?? Date()
		pendingSince = since
		let delay = min(2.0, max(0, 5.0 - Date().timeIntervalSince(since)))
		pendingRefresh?.cancel()
		pendingRefresh = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
			guard !Task.isCancelled, let self else { return }
			self.pendingSince = nil
			// Mid node database download, every node changes what the widgets show. Keep the
			// triggers and look again shortly; the download's save usually refreshes first, and
			// this still builds if that save fails.
			if AccessoryManager.shared.nodeDatabaseDumpInProgress {
				self.retry(after: 5)
				return
			}
			await self.buildInFlight?.value
			guard !Task.isCancelled else { return }
			let triggers = self.pendingTriggers
			self.pendingTriggers = []
			let build = Task { @MainActor in await self.buildAndStore(triggers) }
			self.buildInFlight = build
			await build.value
		}
	}

	/// Runs the debounce again for the triggers still pending, after `delay` seconds.
	private func retry(after delay: TimeInterval) {
		Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
			guard let self, let trigger = self.pendingTriggers.first else { return }
			self.refresh(trigger)
		}
	}

	// MARK: - Snapshot build

	private func buildAndStore(_ triggers: Set<Trigger>) async {
		// Before first unlock the store is provisional; skip and let the next
		// trigger rebuild. Class C file writes would fail here anyway.
		guard !PersistenceController.shared.isProvisionalPendingFirstUnlock else { return }

		let accessoryManager = AccessoryManager.shared
		let connectionState = Self.connectionState(for: accessoryManager)
		// Radio identity must survive disconnects and relaunches so channel
		// names, DM partners and the radio's own name stay right while offline:
		// live value, then this process's last connect, then the persisted
		// preferred peripheral the rest of the codebase falls back to.
		let liveRadioNum = accessoryManager.activeDeviceNum
		if let liveRadioNum { lastKnownRadioNum = liveRadioNum }
		let persistedNum = Int64(UserDefaults.preferredPeripheralNum)
		let radioNum = liveRadioNum ?? lastKnownRadioNum ?? (persistedNum > 0 ? persistedNum : nil)

		// Drop stats that belong to a different radio than the one resolved now.
		if let statsNode = latestLocalStatsNodeNum, statsNode != radioNum {
			latestLocalStats = nil
			latestLocalStatsNodeNum = nil
		}

		// The reads run on a context of their own, off the main thread: they only read, and
		// they return plain values, so nothing here touches a model object afterwards.
		let container = PersistenceController.shared.container
		let generation = PersistenceController.shared.containerGeneration
		let needsStoredStats = latestLocalStats == nil
		await TrackedWidgetNodes.shared.refresh()
		// Nil if iOS hasn't answered yet; the last snapshot's missing list stands until it does.
		let trackers = TrackedWidgetNodes.shared
		let tracked = trackers.nums.map { $0.union(trackers.telemetryNums ?? []) }
		let telemetryNodes = telemetryNodeNums
		let data = await Task.detached(priority: .utility) {
			Self.readDatabase(container: container, radioNum: radioNum, tracked: tracked ?? [], telemetryNodes: telemetryNodes, needsStoredStats: needsStoredStats)
		}.value
		// The store was reset while reading; what was read belongs to the old one. Build again
		// from the new store.
		guard generation == PersistenceController.shared.containerGeneration else {
			pendingTriggers.formUnion(triggers)
			retry(after: 0)
			return
		}

		if telemetryNodeNums == nil {
			telemetryNodeNums = data.telemetryNodes
		}

		// Fall back to the newest stored LocalStats telemetry when none has
		// arrived in this session yet (fresh connect). One that arrived while
		// reading is newer and wins.
		if latestLocalStats == nil, let stored = data.storedLocalStats, let radioNum {
			latestLocalStats = stored
			latestLocalStatsNodeNum = radioNum
		}

		let nodes = data.nodes
		let previous = WidgetSnapshotStore.load()
		let missing = tracked == nil
			? previous?.missingTrackedNodes ?? []
			: Self.missingTrackedNodes(data.missingTracked, previous: previous)
		let unreadChannels = data.unreadChannels
		let unreadDMs = data.unreadDMs
		let recent = data.recentMessages

		let snapshot = WidgetSnapshot(
			generatedAt: .now,
			connectionState: connectionState,
			radioNodeNum: radioNum,
			radioLongName: data.radioLongName,
			radioShortName: data.radioShortName,
			radioBatteryLevel: data.radioBatteryLevel,
			localStats: latestLocalStats,
			nodes: nodes,
			totalNodeCount: data.totalNodeCount,
			unreadChannelMessages: unreadChannels,
			unreadDirectMessages: unreadDMs,
			recentMessages: recent,
			missingTrackedNodes: missing.isEmpty ? nil : missing,
			channels: data.channels.isEmpty ? nil : data.channels
		)
		WidgetSnapshotStore.save(snapshot)
		MeshLiveActivityManager.shared.meshStatusDidUpdate(snapshot)
		// The map renderer throttles itself; it only redraws when pins moved.
		WidgetMapRenderer.shared.refresh(nodes: nodes, radioNum: radioNum)
		// Catches up after launch or install; the save hook covers new routes.
		WidgetTraceRouteRenderer.shared.refresh()

		let connectionKey = "\(connectionState.rawValue)|\(radioNum ?? -1)"
		let connectionChanged = connectionKey != lastWrittenConnectionKey
		lastWrittenConnectionKey = connectionKey

		let messagesKey = "\(unreadChannels)|\(unreadDMs)|\(recent.first?.messageId ?? 0)"
		let messagesChanged = messagesKey != lastWrittenMessagesKey
		lastWrittenMessagesKey = messagesKey

		reloadKinds(for: triggers, connectionChanged: connectionChanged, messagesChanged: messagesChanged)
	}

	/// What the snapshot needs from the database, as plain values.
	private struct DatabaseRead: Sendable {
		var radioLongName: String?
		var radioShortName: String?
		var radioBatteryLevel: Int32?
		var storedLocalStats: LocalStatsSnapshot?
		var nodes: [NodeSnapshot] = []
		/// Tracked node numbers with no node in the database.
		var missingTracked: [Int64] = []
		var totalNodeCount = 0
		var unreadChannels = 0
		var unreadDMs = 0
		var recentMessages: [MessageSnapshot] = []
		var channels: [ChannelSnapshot] = []
		var telemetryNodes: [Int64] = []
	}

	nonisolated private static func readDatabase(container: ModelContainer, radioNum: Int64?, tracked: Set<Int64>, telemetryNodes: [Int64]?, needsStoredStats: Bool) -> DatabaseRead {
		let context = ModelContext(container)
		var read = DatabaseRead()
		let radioNode = radioNum.flatMap { getNodeInfo(id: $0, context: context) }
		read.radioLongName = radioNode?.user?.localLongName
		read.radioShortName = radioNode?.user?.shortName
		read.radioBatteryLevel = radioNode?.batteryLevel

		// Fetched with the backfill-aware helper, never the telemetries inverse
		// relationship — ingest deliberately leaves it nil and faulting it loads
		// every row (#2485), and rows from pre-nodeNum builds are only reachable
		// through the helper until the backfill completes.
		if needsStoredStats, let radioNum {
			var statsDescriptor = FetchDescriptor<TelemetryEntity>(
				predicate: TelemetryEntity.predicate(forNode: radioNum, metricsType: 4),
				sortBy: [SortDescriptor(\.time, order: .reverse)]
			)
			statsDescriptor.fetchLimit = 1
			// Rows with no timestamp (pre-dating current ingest) are skipped —
			// a .distantPast statsAt renders as a multi-millennium age.
			if let stored = try? context.fetch(statsDescriptor).first, let statsTime = stored.time {
				read.storedLocalStats = LocalStatsSnapshot(
					statsAt: statsTime,
					uptimeSeconds: stored.uptimeSeconds,
					channelUtilization: stored.channelUtilization,
					airUtilTx: stored.airUtilTx,
					packetsSent: stored.numPacketsTx,
					packetsReceived: stored.numPacketsRx,
					packetsReceivedBad: stored.numPacketsRxBad,
					packetsReceivedDupe: stored.numRxDupe,
					packetsRelayed: stored.numTxRelay,
					packetsRelayCanceled: stored.numTxRelayCanceled,
					nodesOnline: stored.numOnlineNodes,
					nodesTotal: stored.numTotalNodes
				)
			}
		}

		let preset = (radioNode?.loRaConfig?.modemPreset).flatMap { ModemPresets(rawValue: Int($0)) }
		read.telemetryNodes = telemetryNodes ?? fetchTelemetryNodeNums(context: context)
		read.nodes = fetchNodeSnapshots(context: context, preset: preset, radioNum: radioNum, tracked: tracked, telemetryNodes: read.telemetryNodes)
		let present = Set(read.nodes.map(\.num))
		read.missingTracked = tracked.subtracting(present).sorted()
		read.totalNodeCount = (try? context.fetchCount(FetchDescriptor<NodeInfoEntity>())) ?? read.nodes.count
		let unread = fetchUnreadCounts(context: context)
		(read.unreadChannels, read.unreadDMs) = (unread.channels, unread.dms)
		read.recentMessages = fetchRecentMessages(context: context, radioNum: radioNum)
		if let radioNum {
			read.channels = fetchChannelNames(context: context, radioNum: radioNum)
				.sorted { $0.key < $1.key }
				.map { ChannelSnapshot(index: $0.key, name: $0.value, unread: unread.byChannel[$0.key] ?? 0) }
		}
		return read
	}

	/// Tracked nodes that aren't in the database, named as the last snapshot had
	/// them; one never seen gets the hex name the app uses for unnamed nodes.
	nonisolated static func missingTrackedNodes(_ nums: [Int64], previous: WidgetSnapshot?) -> [MissingNodeSnapshot] {
		nums.map { num in
			if let node = previous?.nodes.first(where: { $0.num == num }) {
				return MissingNodeSnapshot(num: num, longName: node.longName, shortName: node.shortName)
			}
			if let node = previous?.missingTrackedNodes?.first(where: { $0.num == num }) {
				return node
			}
			let hex = String(format: "%08x", UInt32(truncatingIfNeeded: num))
			return MissingNodeSnapshot(num: num, longName: "Node \(hex)", shortName: String(hex.suffix(4)))
		}
	}

	private static func connectionState(for manager: AccessoryManager) -> WidgetConnectionState {
		if manager.isConnected { return .connected }
		if manager.isConnecting { return .connecting }
		return .disconnected
	}

	/// The nodes with the newest environment, power or air quality telemetry. Telemetry has no index to sort by,
	/// so this runs once per launch; saved readings keep the list current after that.
	nonisolated private static func fetchTelemetryNodeNums(context: ModelContext) -> [Int64] {
		var descriptor = FetchDescriptor<TelemetryEntity>(
			// Environment, power and air quality.
			predicate: #Predicate<TelemetryEntity> { $0.metricsType >= 1 && $0.metricsType <= 3 },
			sortBy: [SortDescriptor(\.time, order: .reverse)]
		)
		descriptor.fetchLimit = 500
		var nums: [Int64] = []
		for row in (try? context.fetch(descriptor)) ?? [] where row.nodeNum != 0 && !nums.contains(row.nodeNum) {
			nums.append(row.nodeNum)
			if nums.count == telemetryNodeLimit { break }
		}
		return nums
	}

	nonisolated private static func fetchNodeSnapshots(context: ModelContext, preset: ModemPresets?, radioNum: Int64?, tracked: Set<Int64>, telemetryNodes: [Int64]) -> [NodeSnapshot] {
		// Two fetches: favorites by the scalar flag (so an offline favorite is
		// never lost to the recency window), then the most recently heard.
		// No `user != nil` in either predicate — optional-relationship nil
		// comparisons in #Predicate crash SwiftData on iOS 26; filter in Swift.
		//
		// Every fetch loads the node's user with it. This context never hears about another
		// context's deletes, so a user left as a fault traps when its name is read if the node
		// was removed meanwhile; a user loaded here reads its stored values.
		var favoritesDescriptor = FetchDescriptor<NodeInfoEntity>(
			predicate: #Predicate<NodeInfoEntity> { $0.favorite == true },
			sortBy: [SortDescriptor(\.lastHeard, order: .reverse)]
		)
		favoritesDescriptor.relationshipKeyPathsForPrefetching = [\.user]
		let favorites = ((try? context.fetch(favoritesDescriptor)) ?? [])
			.filter { $0.user != nil }

		var recentDescriptor = FetchDescriptor<NodeInfoEntity>(
			sortBy: [SortDescriptor(\.lastHeard, order: .reverse)]
		)
		recentDescriptor.fetchLimit = 60
		recentDescriptor.relationshipKeyPathsForPrefetching = [\.user]
		let recent = ((try? context.fetch(recentDescriptor)) ?? [])
			.filter { $0.user != nil && !$0.favorite }

		let ordered = favorites + recent
		var selected = Array(ordered.prefix(24))
		// The tracker measures distance from the radio's own node, so the radio
		// must survive the cap even when favorites alone fill it.
		if let radioNum, !selected.contains(where: { $0.num == radioNum }) {
			var radioDescriptor = FetchDescriptor<NodeInfoEntity>(
				predicate: #Predicate<NodeInfoEntity> { $0.num == radioNum }
			)
			radioDescriptor.relationshipKeyPathsForPrefetching = [\.user]
			if let radioNode = try? context.fetch(radioDescriptor).first, radioNode.user != nil {
				selected.append(radioNode)
			}
		}
		// A node on a Node Tracker or Telemetry widget is always there, however long ago it
		// was heard.
		for num in tracked where !selected.contains(where: { $0.num == num }) {
			var trackedDescriptor = FetchDescriptor<NodeInfoEntity>(
				predicate: #Predicate<NodeInfoEntity> { $0.num == num }
			)
			trackedDescriptor.relationshipKeyPathsForPrefetching = [\.user]
			if let trackedNode = try? context.fetch(trackedDescriptor).first {
				selected.append(trackedNode)
			}
		}
		// Nodes with telemetry readings, so the Telemetry widget can offer them even when
		// they haven't been heard lately.
		for num in telemetryNodes where !selected.contains(where: { $0.num == num }) {
			var environmentDescriptor = FetchDescriptor<NodeInfoEntity>(
				predicate: #Predicate<NodeInfoEntity> { $0.num == num }
			)
			environmentDescriptor.relationshipKeyPathsForPrefetching = [\.user]
			if let environmentNode = try? context.fetch(environmentDescriptor).first, environmentNode.user != nil {
				selected.append(environmentNode)
			}
		}
		return selected.map { node in
			// Same display gate the app uses for signal: SNR present and not MQTT.
			let hasSignal = node.snr != 0 && !node.viaMqtt
			let rating: Int? = (hasSignal && preset != nil)
				? getLoRaSignalStrength(snr: node.snr, rssi: node.rssi, preset: preset!).rawValue
				: nil
			// nodeCoordinate nil-guards the 0/0 a positionless node stores —
			// the raw latitude accessor returns 0, not nil.
			let coordinate = node.latestPosition?.nodeCoordinate
			return NodeSnapshot(
				num: node.num,
				longName: node.user?.localLongName ?? "Unknown".localized,
				shortName: node.user?.shortName ?? "?",
				colorSeed: UInt32(truncatingIfNeeded: node.num),
				batteryLevel: node.batteryLevel,
				snr: hasSignal ? node.snr : nil,
				rssi: hasSignal ? node.rssi : nil,
				signalRating: rating,
				lastHeard: node.lastHeard,
				isOnline: node.isOnline,
				hopsAway: node.hopsAway,
				latitude: coordinate?.latitude,
				longitude: coordinate?.longitude,
				isFavorite: node.favorite,
				telemetry: telemetrySnapshot(context: context, node: node)
			)
		}
	}

	/// The node's newest environment, air quality and power telemetry rows, fetched by node
	/// number like `latestEnvironmentMetrics` rather than through the telemetries relationship
	/// (#2485). Nil when none of them has a reading the widget shows.
	nonisolated private static func telemetrySnapshot(context: ModelContext, node: NodeInfoEntity) -> TelemetrySnapshot? {
		let nodeNum = node.num
		func latest(_ metricsType: Int32) -> TelemetryEntity? {
			var descriptor = FetchDescriptor<TelemetryEntity>(
				predicate: TelemetryEntity.predicate(forNode: nodeNum, metricsType: metricsType),
				sortBy: [SortDescriptor(\.time, order: .reverse)]
			)
			descriptor.fetchLimit = 1
			return (try? context.fetch(descriptor).first).flatMap { $0.time == nil ? nil : $0 }
		}
		let environmentRow = latest(1)
		let airQualityRow = latest(3)
		let powerRow = latest(2)
		guard let time = [environmentRow, airQualityRow, powerRow].compactMap({ $0?.time }).max() else { return nil }
		// A NaN from a sensor can't be written as JSON, and would stop the whole snapshot saving.
		func finite(_ value: Float?) -> Float? { value.flatMap { $0.isFinite ? $0 : nil } }
		let channels = 0..<TelemetryEntity.powerChannelCount
		let telemetry = TelemetrySnapshot(
			time: time,
			temperature: finite(environmentRow?.temperature),
			relativeHumidity: finite(environmentRow?.relativeHumidity),
			barometricPressure: finite(environmentRow?.barometricPressure),
			gasResistance: finite(environmentRow?.gasResistance),
			iaq: environmentRow?.iaq,
			lux: finite(environmentRow?.lux),
			windSpeed: finite(environmentRow?.windSpeed),
			windDirection: environmentRow?.windDirection,
			windGust: finite(environmentRow?.windGust),
			rainfall1H: finite(environmentRow?.rainfall1H),
			soilTemperature: finite(environmentRow?.soilTemperature),
			soilMoisture: environmentRow?.soilMoisture,
			radiation: finite(environmentRow?.radiation),
			weight: finite(environmentRow?.weight),
			pm10Standard: airQualityRow?.pm10Standard,
			pm25Standard: airQualityRow?.pm25Standard,
			pm100Standard: airQualityRow?.pm100Standard,
			co2: airQualityRow?.co2,
			// The stored NowCast AQI, the value the node list row shows, and only while it is current.
			aqi: NodeListRowSummary.displayedAirQualityAQI(node.airQualityAQI, expiry: node.airQualityAQIExpiry),
			aqiExpiry: node.airQualityAQIExpiry,
			vocIndex: finite(airQualityRow?.vocIndex),
			powerVoltages: powerRow.map { row in channels.map { finite(row.powerVoltage(channel: $0)) } },
			powerCurrents: powerRow.map { row in channels.map { finite(row.powerCurrent(channel: $0)) } },
			powerChannelNames: powerRow == nil ? nil : channels.map { PowerChannelLabel.name($0, in: node.powerChannelLabels) }
		)
		// Rows with none of the widget's readings, such as one with only distance, aren't one.
		return telemetry.reportedMetrics.isEmpty ? nil : telemetry
	}

	/// Same fetch-and-split approach as AppState.refreshBadgeCount — comparing an
	/// optional relationship to nil inside a #Predicate crashes SwiftData on iOS 26.
	/// Unread messages: on channels, in direct messages, and on each channel by index.
	private struct UnreadCounts {
		let channels: Int
		let dms: Int
		let byChannel: [Int32: Int]
	}

	nonisolated private static func fetchUnreadCounts(context: ModelContext) -> UnreadCounts {
		var descriptor = FetchDescriptor<MessageEntity>(
			predicate: #Predicate<MessageEntity> { $0.isEmoji == false && $0.read == false }
		)
		// Loaded with the messages, rather than one at a time below.
		descriptor.relationshipKeyPathsForPrefetching = [\.toUser]
		let unread = (try? context.fetch(descriptor)) ?? []
		let channelMessages = unread.filter { $0.toUser == nil }
		let dms = unread.filter { $0.toUser != nil && !$0.admin }.count
		let byChannel = Dictionary(grouping: channelMessages, by: \.channel).mapValues(\.count)
		return UnreadCounts(channels: channelMessages.count, dms: dms, byChannel: byChannel)
	}

	/// The radio's channel names by index, fetched rather than read through
	/// `myInfo.channels`: a channel refresh on the main context deletes and replaces every
	/// channel, and this context never learns of those deletes, so following the relationship
	/// could read a deleted channel and trap. A fetch returns only channels that still exist.
	nonisolated static func fetchChannelNames(context: ModelContext, radioNum: Int64) -> [Int32: String] {
		let descriptor = FetchDescriptor<ChannelEntity>(
			predicate: #Predicate<ChannelEntity> { $0.myInfoChannel?.myNodeNum == radioNum && $0.role > 0 }
		)
		var names: [Int32: String] = [:]
		for channel in (try? context.fetch(descriptor)) ?? [] {
			let fallback = channel.index == 0 ? String(localized: "Primary", comment: "ChannelRoles.description") : channelLabel(channel.index)
			names[channel.index] = (channel.name?.isEmpty ?? true) ? fallback : channel.name!
		}
		return names
	}

	nonisolated private static func channelLabel(_ index: Int32) -> String {
		String(localized: "Channel \(index)", comment: "A label for a channel index. The argument is the channel index.")
	}

	nonisolated private static func fetchRecentMessages(context: ModelContext, radioNum: Int64?) -> [MessageSnapshot] {
		func fetch(_ predicate: Predicate<MessageEntity>, limit: Int) -> [MessageEntity] {
			var descriptor = FetchDescriptor<MessageEntity>(predicate: predicate, sortBy: [SortDescriptor(\.messageTimestamp, order: .reverse)])
			descriptor.fetchLimit = limit
			return (try? context.fetch(descriptor)) ?? []
		}
		let channelNames = radioNum.map { fetchChannelNames(context: context, radioNum: $0) } ?? [:]

		// The newest messages, which carry the direct messages, then each channel's own
		// newest so a busy channel can't push a quiet one out, then the unread ones so
		// Unread Only has them however far back they are. messageId uniqueness is only
		// enforced per save, so a sent message and its mesh echo can coexist briefly;
		// they're deduped below.
		var fetched = fetch(#Predicate { $0.isEmoji == false && $0.admin == false }, limit: 200)
		for index in channelNames.keys {
			fetched += fetch(#Predicate { $0.channel == index && $0.isEmoji == false && $0.admin == false }, limit: 20)
		}
		fetched += fetch(#Predicate { $0.read == false && $0.isEmoji == false && $0.admin == false }, limit: 100)
		fetched.sort { $0.messageTimestamp > $1.messageTimestamp }

		var seenIds = Set<Int64>()
		var snapshots: [MessageSnapshot] = []
		// Per conversation (each channel by index, and all direct messages together),
		// the five newest, and up to five more unread ones older than those.
		var latestCount: [Int32: Int] = [:]
		var unreadCount: [Int32: Int] = [:]
		let directKey: Int32 = -1
		for message in fetched {
			let conversation = message.toUser == nil ? message.channel : directKey
			let isLatest = latestCount[conversation, default: 0] < 5
			let isExtraUnread = !isLatest && !message.read && unreadCount[conversation, default: 0] < 5
			guard isLatest || isExtraUnread,
				  let fromUser = message.fromUser,
				  seenIds.insert(message.messageId).inserted else { continue }
			if isLatest {
				latestCount[conversation, default: 0] += 1
			} else {
				unreadCount[conversation, default: 0] += 1
			}
			let kind: MessageSnapshot.Kind
			if let toUser = message.toUser {
				// Show the conversation partner, not ourselves, for sent DMs.
				let partner = fromUser.num == radioNum ? toUser.num : fromUser.num
				kind = .directMessage(userNum: partner)
			} else {
				let name = channelNames[message.channel] ?? channelLabel(message.channel)
				kind = .channel(index: message.channel, name: name)
			}
			snapshots.append(MessageSnapshot(
				messageId: message.messageId,
				kind: kind,
				senderShortName: fromUser.shortName ?? "?",
				senderLongName: fromUser.localLongName ?? "Unknown".localized,
				senderColorSeed: UInt32(truncatingIfNeeded: fromUser.num),
				text: message.messagePayload ?? "",
				timestamp: Date(timeIntervalSince1970: TimeInterval(message.messageTimestamp)),
				isUnread: !message.read
			))
		}
		return snapshots
	}

	// MARK: - Reloads

	/// Minimum seconds between reloads, per kind, unioned across the window's
	/// triggers (smallest floor wins). A connection trigger only earns the
	/// immediate plan when (state, radio) actually changed — BLE reconnect
	/// storms fire updateState far more often than the state value moves — and
	/// a messages trigger only when the unread counts or newest message moved,
	/// so a busy channel can't exhaust the WidgetKit reload budget.
	private func reloadKinds(for triggers: Set<Trigger>, connectionChanged: Bool, messagesChanged: Bool) {
		var floors: [Kind: TimeInterval] = [:]
		func merge(_ plan: [(Kind, TimeInterval)]) {
			for (kind, floor) in plan {
				floors[kind] = min(floors[kind] ?? .infinity, floor)
			}
		}
		// WidgetMapRenderer reloads the map kind when it writes a new image. The
		// map's counts and connection tag come from this snapshot, so it also
		// reloads here, at long floors: a connection change right away, the
		// online count at most every 15 minutes.
		for trigger in triggers {
			switch trigger {
			case .connection:
				merge(connectionChanged
					? [(.stats, 0), (.tracker, 0), (.messages, 0), (.map, 0)]
					: [(.stats, 300), (.tracker, 300), (.messages, 300), (.map, 900)])
			case .config:
				merge([(.stats, 60), (.tracker, 60), (.map, 900), (.telemetry, 60)])
			case .messages:
				merge(messagesChanged
					? [(.messages, 0), (.tracker, 300)]
					: [(.messages, 300), (.tracker, 300)])
			case .localStats:
				merge([(.stats, 300), (.tracker, 300), (.map, 900)])
			case .displayNames:
				// Names show in every widget, message senders included.
				merge([(.stats, 60), (.tracker, 60), (.messages, 60), (.map, 900), (.telemetry, 60)])
			case .telemetry:
				// Weather stations report every few minutes at most; a reading a few
				// minutes late is fine and keeps the reload budget.
				merge([(.telemetry, 300)])
			}
		}
		for (kind, floor) in floors {
			let last = lastReload[kind] ?? .distantPast
			let wait = floor - Date().timeIntervalSince(last)
			guard wait <= 0 else {
				// A reading inside the floor would otherwise wait for the next one, or for the
				// widget's own stale reload two hours on; send it once the floor has passed.
				if kind == .telemetry, deferredTelemetryReload == nil {
					deferredTelemetryReload = Task { @MainActor [weak self] in
						try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
						guard !Task.isCancelled, let self else { return }
						self.reload(.telemetry)
					}
				}
				continue
			}
			// A map render in progress reloads the map itself when it's written,
			// with the counts too; reloading now would spend a second reload on
			// the old image. If the render fails it sends this one instead.
			if kind == .map, WidgetMapRenderer.shared.isRendering {
				mapReloadDeferred = true
				continue
			}
			reload(kind)
		}
	}

	/// Called by WidgetMapRenderer when a render ends without writing, so a map
	/// reload held back for it still goes out.
	func sendDeferredMapReload() {
		guard mapReloadDeferred else { return }
		reload(.map)
	}

	/// Reloads a widget kind and records it, so every reload of the kind counts
	/// toward its floor, whoever asked for it.
	func reload(_ kind: Kind) {
		if kind == .map { mapReloadDeferred = false }
		if kind == .telemetry {
			deferredTelemetryReload?.cancel()
			deferredTelemetryReload = nil
		}
		lastReload[kind] = Date()
		WidgetCenter.shared.reloadTimelines(ofKind: kind.rawValue)
	}
}
