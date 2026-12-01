//
//  SettingsNodeSortTests.swift
//  Meshtastic
//
//  Regression coverage for the admin / configuration node Picker ordering in
//  `Settings.swift`. The CoreData→SwiftData conversion (PR #1668) collapsed a
//  multi-key `@FetchRequest` sort down to `@Query(sort: \.lastHeard, .reverse)`,
//  which dropped `favorite` as a sort key — favorited nodes stopped appearing at
//  the top of the list.
//
//  Favorite-on-top can't be a SwiftData `SortDescriptor` key (`favorite` is a
//  `Bool`, and `Bool` isn't `Comparable`), so the view restores it in memory via
//  `NodeInfoEntity.adminPickerOrder(_:)`: a stable favorites-first partition over
//  the `@Query`'s already-`lastHeard`-descending results. These tests feed that
//  helper inputs ordered the way the `@Query` delivers them (recency descending)
//  and assert favorites are hoisted while recency order is preserved within each
//  group.
//

import Foundation
import SwiftData
import Testing

@testable import Meshtastic

@MainActor
@Suite("Settings admin node sort")
struct SettingsNodeSortTests {

	/// Builds a node with the given favorite flag. `lastHeard` is set for realism but
	/// the partition helper relies on input order, not the value itself.
	private func makeNode(num: Int64, favorite: Bool, lastHeard: Date? = nil) -> NodeInfoEntity {
		let node = NodeInfoEntity()
		node.num = num
		node.id = num
		node.favorite = favorite
		node.lastHeard = lastHeard
		sharedModelContainer.mainContext.insert(node)
		return node
	}

	/// Applies the production ordering helper and returns the resulting `num` order.
	private func orderedNums(_ nodes: [NodeInfoEntity]) -> [Int64] {
		NodeInfoEntity.adminPickerOrder(nodes).map(\.num)
	}

	// MARK: - Tests

	@Test("Favorites are hoisted above non-favorites regardless of recency")
	func favoritesAboveNonFavorites() {
		// As the @Query delivers them: most-recent first. The favorite is the *older*
		// node, so a plain recency order would bury it — the partition must hoist it.
		// This is the exact regression.
		let freshPlain = makeNode(num: 7_700_002, favorite: false)
		let staleFavorite = makeNode(num: 7_700_001, favorite: true)

		#expect(orderedNums([freshPlain, staleFavorite]) == [7_700_001, 7_700_002])
	}

	@Test("Recency order is preserved within the favorites group")
	func recencyPreservedAmongFavorites() {
		// Input is already recency-descending (newer first), as the @Query provides.
		let newerFavorite = makeNode(num: 7_710_002, favorite: true)
		let olderFavorite = makeNode(num: 7_710_001, favorite: true)

		#expect(orderedNums([newerFavorite, olderFavorite]) == [7_710_002, 7_710_001])
	}

	@Test("Recency order is preserved within the non-favorites group")
	func recencyPreservedAmongNonFavorites() {
		let newerPlain = makeNode(num: 7_720_002, favorite: false)
		let olderPlain = makeNode(num: 7_720_001, favorite: false)

		#expect(orderedNums([newerPlain, olderPlain]) == [7_720_002, 7_720_001])
	}

	@Test("Full ordering: favorites first (recency preserved), then non-favorites (recency preserved)")
	func combinedOrdering() {
		// Interleaved and recency-descending within each favorite state, as the
		// @Query delivers: favNew, plainNew, favOld, plainOld.
		let favNew = makeNode(num: 7_730_002, favorite: true)
		let plainNew = makeNode(num: 7_730_004, favorite: false)
		let favOld = makeNode(num: 7_730_001, favorite: true)
		let plainOld = makeNode(num: 7_730_003, favorite: false)

		let order = orderedNums([favNew, plainNew, favOld, plainOld])
		#expect(order == [7_730_002, 7_730_001, 7_730_004, 7_730_003])
	}

	@Test("A never-heard favorite still sorts above a recently-heard non-favorite")
	func favoriteNeverHeardStillFirst() {
		// The @Query orders nil lastHeard last, so a never-heard favorite arrives
		// after the fresh non-favorite; the partition must still hoist it.
		let freshPlain = makeNode(num: 7_740_002, favorite: false, lastHeard: Date(timeIntervalSince1970: 1_700_000_000))
		let favoriteNeverHeard = makeNode(num: 7_740_001, favorite: true, lastHeard: nil)

		#expect(orderedNums([freshPlain, favoriteNeverHeard]) == [7_740_001, 7_740_002])
	}

	@Test("Ordering is a no-op when nodes are already favorites-first")
	func alreadyOrderedIsStable() {
		let fav = makeNode(num: 7_750_001, favorite: true)
		let plain = makeNode(num: 7_750_002, favorite: false)

		#expect(orderedNums([fav, plain]) == [7_750_001, 7_750_002])
	}

	@Test("Empty input yields empty output")
	func emptyInput() {
		#expect(orderedNums([]) == [])
	}

	@Test("Deleted nodes are excluded before picker properties are read")
	func deletedNodesAreExcluded() throws {
		let context = sharedModelContainer.mainContext
		let liveNode = makeNode(num: 7_760_001, favorite: false)
		let deletedNode = makeNode(num: 7_760_002, favorite: true)
		try context.save()
		context.delete(deletedNode)
		try context.save()

		#expect(orderedNums([liveNode, deletedNode]) == [7_760_001])
	}

	@Test("Detached nodes are excluded before picker properties are read")
	func detachedNodesAreExcluded() {
		let liveNode = makeNode(num: 7_770_001, favorite: false)
		let detachedNode = NodeInfoEntity()
		detachedNode.num = 7_770_002
		detachedNode.favorite = true

		#expect(detachedNode.modelContext == nil)
		#expect(orderedNums([liveNode, detachedNode]) == [7_770_001])
	}

	@Test("Managed state is captured before Settings renders its retained node list")
	func managedStateSnapshot() throws {
		let context = sharedModelContainer.mainContext
		let node = makeNode(num: 7_780_001, favorite: false)
		let deviceConfig = DeviceConfigEntity()
		deviceConfig.isManaged = true
		node.deviceConfig = deviceConfig
		try context.save()

		let snapshot = try #require(SettingsNodeSnapshot(node: node))
		context.delete(deviceConfig)
		try context.save()

		#expect(snapshot.num == node.num)
		#expect(snapshot.isManaged)
		#expect(SettingsNodeSnapshot(node: node)?.isManaged == false)
	}

	@Test("Node snapshot remains readable after its source entity is destroyed")
	func nodeSnapshotSurvivesSourceEntityLoss() throws {
		let container = try ModelContainer(
			for: Schema(MeshtasticSchema.allModels),
			configurations: ModelConfiguration(isStoredInMemoryOnly: true)
		)
		let context = container.mainContext
		let node = NodeInfoEntity()
		node.num = 7_790_001
		let deviceConfig = DeviceConfigEntity()
		deviceConfig.isManaged = true
		node.deviceConfig = deviceConfig
		context.insert(node)
		try context.save()

		let snapshot = try #require(SettingsNodeSnapshot(node: node))
		// `ModelContext.reset()` is not public API on every supported SDK (this test
		// failed to compile on the Xcode 26.x toolchain). Deleting the source entity
		// invalidates it the same way for this test's purpose — reading a deleted
		// model is precisely the trap the snapshot exists to avoid.
		context.delete(node)
		try context.save()

		#expect(snapshot.num == 7_790_001)
		#expect(snapshot.isManaged)
	}

	// MARK: - Set Up Radio row

	/// A radio as Settings snapshots it: its LoRa config, the firmware it reports and its status.
	/// No user record, so its names count as the firmware's defaults.
	private func makeRadio(
		num: Int64,
		region: RegionCodes = .us,
		preset: ModemPresets = .longFast,
		firmware: String = "2.8.0",
		status: String? = nil
	) throws -> NodeInfoEntity {
		let context = sharedModelContainer.mainContext
		let node = makeNode(num: num, favorite: false)
		let loRaConfig = LoRaConfigEntity()
		loRaConfig.regionCode = Int32(region.rawValue)
		loRaConfig.modemPreset = Int32(preset.rawValue)
		context.insert(loRaConfig)
		node.loRaConfig = loRaConfig
		let metadata = DeviceMetadataEntity()
		metadata.firmwareVersion = firmware
		context.insert(metadata)
		node.metadata = metadata
		node.nodeStatus = status
		try context.save()
		return node
	}

	@Test("The connected radio reads Edit Radio Settings once its preset has changed")
	func connectedRadioWithChangedPreset() throws {
		let node = try makeRadio(num: 7_800_001, preset: .longTurbo)

		let snapshot = try #require(SettingsNodeSnapshot(node: node, connectedNum: 7_800_001))
		#expect(snapshot.radioSetupEntry == .edit)
	}

	@Test("Only the connected radio's snapshot works out the setup row")
	func otherNodesHaveNoSetupEntry() throws {
		let node = try makeRadio(num: 7_800_002, preset: .longTurbo)

		let snapshot = try #require(SettingsNodeSnapshot(node: node, connectedNum: 7_800_099))
		#expect(snapshot.radioSetupEntry == nil)
	}

	@Test("A connected radio with no region reads as region not set")
	func connectedRadioWithoutRegion() throws {
		// Settings passes the stored LoRa region, and its row reads Set Up Radio for this too.
		let node = try makeRadio(num: 7_800_003, region: .unset)

		let snapshot = try #require(SettingsNodeSnapshot(node: node, connectedNum: 7_800_003))
		#expect(snapshot.radioSetupEntry == .regionNotSet)
	}

	@Test("A status only counts on firmware 2.8")
	func statusCountsFromFirmware28() throws {
		let older = try makeRadio(num: 7_800_004, firmware: "2.7.15", status: "On the trail")
		let current = try makeRadio(num: 7_800_005, firmware: "2.8.0", status: "On the trail")

		let olderSnapshot = try #require(SettingsNodeSnapshot(node: older, connectedNum: 7_800_004))
		let currentSnapshot = try #require(SettingsNodeSnapshot(node: current, connectedNum: 7_800_005))
		#expect(olderSnapshot.radioSetupEntry == .setUp)
		#expect(currentSnapshot.radioSetupEntry == .edit)
	}

	@Test("A firmware stored as a bare 2.8 still counts its status")
	func statusCountsForBare28() throws {
		// Firmware built without git reports "2.8.0", which the app stores as "2.8".
		let node = try makeRadio(num: 7_800_008, firmware: "2.8", status: "On the trail")

		let snapshot = try #require(SettingsNodeSnapshot(node: node, connectedNum: 7_800_008))
		#expect(snapshot.radioSetupEntry == .edit)
	}

	@Test("Rebuilding the snapshots for another connected radio moves the setup row's label")
	func setupEntryFollowsTheConnectedRadio() throws {
		let radioA = try makeRadio(num: 7_800_006, preset: .longTurbo)
		let radioB = try makeRadio(num: 7_800_007)

		let withA = SettingsNodeSnapshot.snapshots(of: [radioA, radioB], connectedNum: 7_800_006)
		#expect(withA.map(\.radioSetupEntry) == [RadioSetupEntry.edit, nil])
		let withB = SettingsNodeSnapshot.snapshots(of: [radioA, radioB], connectedNum: 7_800_007)
		#expect(withB.map(\.radioSetupEntry) == [nil, RadioSetupEntry.setUp])
	}
}
