//
//  MaintenanceUf2ManifestStoreTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 8/27/26.
//
//  Pins the API-refresh half of the maintenance manifest: a valid payload
//  replaces the live board map and erase rows, and anything that fails decoding
//  or structural validation is a no-op that keeps the bundled seed.
//  Validation is structural, not content pinning — the fetch is trusted like the
//  firmware downloads are, but a payload that could produce an unsafe write path
//  or an unverifiable digest is refused wholesale.
//
//  Every test runs against an isolated store, never `shared`: the singleton is
//  read by the seed-pinning suites, which run in parallel with this one.
//

import Foundation
import Testing

@testable import Meshtastic

@Suite("Maintenance UF2 manifest store")
struct MaintenanceUf2ManifestStoreTests {

	private func validPayload(
		tag: String = "0.9.3-OTAFIX2.4",
		digest: String = String(repeating: "ab", count: 32),
		version: Int = 1,
		erase: String = ""
	) -> String {
		"""
		{ "manifestVersion": \(version),
		  "otafixReleaseTag": "\(tag)",
		  "otafixBase": "https://github.com/meshtastic/nRF52_Bootloader/releases/download/\(tag)",
		  "otafixByBoardId": { "WisBlock-RAK4631-Board": { "otafixBoardSlug": "wiscore_rak4631_board", "sha256": "\(digest)" } },
		  "otafixSupportedTargets": ["rak4631"]\(erase) }
		"""
	}

	private static let eraseBlock = """
		,
		  "erase": {
		    "nrf52": { "7.3.0": { "fileName": "nrf_erase_sd7_3.uf2", "sha256": "\(String(repeating: "cd", count: 32))", "expectedFirstTargetAddress": 159744 } },
		    "nrf52Bootloader": { "fileName": "meshtastic_factory_erase.uf2", "sha256": "\(String(repeating: "ef", count: 32))", "expectedFamilyId": 1296388936 }
		  }
		"""

	/// Reported with bootloader and erase results, to tell a board missing from the bundled
	/// copy from one missing from the API's.
	@Test func theSourceIsBundledUntilAFetchedManifestIsApplied() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(store.source == .bundled)
		#expect(!store.apply(rawBytes: Data("{}".utf8)))
		#expect(store.source == .bundled)
		#expect(store.apply(rawBytes: Data(validPayload().utf8)))
		#expect(store.source == .fetched)
	}

	/// A lookup says which manifest answered it, hit or miss.
	@Test func aLookupCarriesTheSourceOfTheManifestThatAnswered() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(store.imageWithSource(forBoardID: "no-such-board").image == nil)
		#expect(store.imageWithSource(forBoardID: "no-such-board").source == .bundled)
		#expect(store.apply(rawBytes: Data(validPayload().utf8)))
		let hit = store.imageWithSource(forBoardID: "WisBlock-RAK4631-Board")
		#expect(hit.image != nil)
		#expect(hit.source == .fetched)
		#expect(store.eraseSetWithSource.source == .fetched)
	}

	/// A refused drive can be any folder, so its Board-ID is bounded before it is reported.
	@Test func aRefusedDrivesBoardIDIsBoundedBeforeItIsReported() {
		#expect(UF2DriveRefusal.reportable(boardID: "mesh-node-t1") == "mesh-node-t1")
		#expect(UF2DriveRefusal.reportable(boardID: "TRACKER L1") == "TRACKER L1")
		#expect(UF2DriveRefusal.reportable(boardID: "a/b@c\u{1F600}") == "a?b?c?")
		#expect(UF2DriveRefusal.reportable(boardID: String(repeating: "x", count: 500)).count == 48)
	}

	@Test func validPayloadReplacesTheLiveMap() throws {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(store.apply(rawBytes: Data(validPayload().utf8)))
		#expect(store.releaseTag == "0.9.3-OTAFIX2.4")
		let image = try #require(store.image(forBoardID: "WisBlock-RAK4631-Board"))
		#expect(image.fileName == "update-wiscore_rak4631_board_bootloader-0.9.3-OTAFIX2.4_nosd.uf2")
		#expect(store.supportedTargets == ["rak4631"])
	}

	/// The nightly sync writes the bundled seed as served, so this is what catches a seed the app
	/// would refuse, leaving every board without an image until a fetch succeeds.
	@Test func theBundledSeedPassesTheValidatorAndSeedsTheStore() throws {
		let url = try #require(Bundle.main.url(forResource: MaintenanceUf2ManifestStore.bundledSeedName, withExtension: "json"))
		#expect(MaintenanceUf2ManifestStore.isolatedForTesting().apply(rawBytes: try Data(contentsOf: url)))

		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(!store.releaseTag.isEmpty)
		#expect(!store.imagesByBoardID.isEmpty)
		#expect(!store.supportedTargets.isEmpty)
		#expect(store.eraseSet.nrf52BySoftDevice.keys.sorted() == ["6.1.1", "7.3.0"])
		#expect(store.eraseSet.nrf52Bootloader?.expectedFamilyID == 0x4D45_5348)
		#expect(store.bleBootloaderPackage(forTarget: "rak4631") != nil)
	}

	/// The throttle lives with the manifest, so a new store (a relaunch) always fetches once.
	@Test func aNewStoreAlwaysAllowsOneRefreshThenThrottles() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let start = Date()
		#expect(store.claimRefreshAttempt(now: start))
		#expect(!store.claimRefreshAttempt(now: start.addingTimeInterval(60)))
		#expect(store.claimRefreshAttempt(now: start.addingTimeInterval(MaintenanceUf2RefreshPolicy.minimumAttemptInterval)))
		#expect(MaintenanceUf2ManifestStore.isolatedForTesting().claimRefreshAttempt(now: start.addingTimeInterval(60)))
	}

	@Test func eraseRowsResolveToTheAPIAssetRoute() throws {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(store.apply(rawBytes: Data(validPayload(erase: Self.eraseBlock).utf8)))

		let softDevice = try #require(store.eraseSet.nrf52BySoftDevice["7.3.0"])
		#expect(softDevice.image.url.absoluteString
			== "https://api.meshtastic.org/resource/maintenanceUf2/asset/nrf_erase_sd7_3.uf2")
		#expect(softDevice.expectedFirstTargetAddress == 0x27000)

		let bootloader = try #require(store.eraseSet.nrf52Bootloader)
		#expect(bootloader.expectedFamilyID == 0x4D45_5348)
		#expect(bootloader.expectedFirstTargetAddress == nil)
	}

	/// A manifest with no erase set at all is structurally valid — it simply leaves the erase
	/// flow with nothing to offer, which the view reports rather than guessing an image.
	@Test func aManifestWithoutAnEraseSetIsValidAndEmptiesTheEraseRows() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(store.apply(rawBytes: Data(validPayload().utf8)))
		#expect(store.eraseSet.nrf52BySoftDevice.isEmpty)
		#expect(store.eraseSet.nrf52Bootloader == nil)
	}

	/// The load-bearing one. Erase file names come from the server and are appended to the
	/// user-picked drive URL before the write, so a row naming a path must never be applied.
	@Test func anEraseRowWithATraversingFileNameIsRefused() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let before = store.releaseTag
		let traversal = validPayload(erase: Self.eraseBlock)
			.replacingOccurrences(of: "meshtastic_factory_erase.uf2", with: "../../evil.uf2")
		#expect(!store.apply(rawBytes: Data(traversal.utf8)))
		#expect(store.releaseTag == before, "a refused payload must keep the current manifest")
	}

	/// A row we cannot cross-check against the downloaded bytes is dropped, not trusted: the
	/// digest proves the bytes, but only the address (or family) proves the pairing.
	@Test func eraseRowsMissingTheirHeaderContractAreDropped() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let noContract = validPayload(erase: Self.eraseBlock)
			.replacingOccurrences(of: ", \"expectedFirstTargetAddress\": 159744", with: "")
			.replacingOccurrences(of: ", \"expectedFamilyId\": 1296388936", with: "")
		#expect(store.apply(rawBytes: Data(noContract.utf8)), "structurally valid — the rows just cannot be used")
		#expect(store.eraseSet.nrf52BySoftDevice.isEmpty)
		#expect(store.eraseSet.nrf52Bootloader == nil)
	}

	/// The start address is pinned per SoftDevice in code. A 7.3.0 row carrying 6.1.1's address
	/// (0x26000) is internally consistent but would erase part of the SoftDevice, so it is dropped.
	@Test func aSoftDeviceRowWithTheWrongStartAddressIsDropped() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let swapped = validPayload(erase: Self.eraseBlock)
			.replacingOccurrences(of: "\"expectedFirstTargetAddress\": 159744", with: "\"expectedFirstTargetAddress\": 155648")
		#expect(store.apply(rawBytes: Data(swapped.utf8)))
		#expect(store.eraseSet.nrf52BySoftDevice["7.3.0"] == nil)
		#expect(store.eraseSet.nrf52Bootloader != nil)
	}

	@Test func aRowForAnUnknownSoftDeviceIsDropped() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let unknown = validPayload(erase: Self.eraseBlock).replacingOccurrences(of: "\"7.3.0\"", with: "\"7.4.0\"")
		#expect(store.apply(rawBytes: Data(unknown.utf8)))
		#expect(store.eraseSet.nrf52BySoftDevice.isEmpty)
	}

	@Test func garbageAndInvalidPayloadsAreNoOps() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let before = store.releaseTag
		// Not JSON at all.
		#expect(!store.apply(rawBytes: Data("not json".utf8)))
		// A manifest version this build does not know how to read.
		#expect(!store.apply(rawBytes: Data(validPayload(version: 2).utf8)))
		// Digest is not 64 lowercase hex.
		#expect(!store.apply(rawBytes: Data(validPayload(digest: "ZZ").utf8)))
		// Board slug that would traverse out of the drive path.
		let unsafeSlug = validPayload().replacingOccurrences(of: "wiscore_rak4631_board", with: "../evil")
		#expect(!store.apply(rawBytes: Data(unsafeSlug.utf8)))
		// Plain-HTTP download base.
		let httpBase = validPayload().replacingOccurrences(of: "https://", with: "http://")
		#expect(!store.apply(rawBytes: Data(httpBase.utf8)))
		// Release tag that would traverse the URL path.
		#expect(!store.apply(rawBytes: Data(validPayload(tag: "../v9").utf8)))
		#expect(store.releaseTag == before, "a refused payload must keep the current manifest")
	}

	private func overridePayload(overrideSlug: String = "wio_tracker_l1_pro_1w", overrideDigest: String = String(repeating: "cd", count: 32)) -> String {
		"""
		{ "manifestVersion": 1,
		  "otafixReleaseTag": "2.6.0",
		  "otafixBase": "https://github.com/meshtastic/nRF52_Bootloader/releases/download/2.6.0",
		  "otafixByBoardId": {
		    "TRACKER L1": {
		      "otafixBoardSlug": "wio_tracker_l1",
		      "sha256": "\(String(repeating: "ab", count: 32))",
		      "targetOverrides": { "seeed_wio_tracker_L1_Pro_1W": { "otafixBoardSlug": "\(overrideSlug)", "sha256": "\(overrideDigest)" } }
		    }
		  },
		  "otafixSupportedTargets": ["seeed_wio_tracker_L1", "seeed_wio_tracker_L1_Pro_1W"] }
		"""
	}

	@Test func aTargetOverrideWinsForItsTargetOnly() throws {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(store.apply(rawBytes: Data(overridePayload().utf8)))

		let proImage = try #require(store.image(forBoardID: "TRACKER L1", platformioTarget: "seeed_wio_tracker_L1_Pro_1W"))
		#expect(proImage.fileName == "update-wio_tracker_l1_pro_1w_bootloader-2.6.0_nosd.uf2")
		#expect(proImage.sha256 == String(repeating: "cd", count: 32))

		let caseFolded = try #require(store.image(forBoardID: "TRACKER L1", platformioTarget: " SEEED_WIO_TRACKER_L1_PRO_1W "))
		#expect(caseFolded == proImage)

		for target in [nil, "", "seeed_wio_tracker_L1"] {
			let image = try #require(store.image(forBoardID: "TRACKER L1", platformioTarget: target))
			#expect(image.fileName == "update-wio_tracker_l1_bootloader-2.6.0_nosd.uf2", "target \(target ?? "nil")")
		}
	}

	@Test func aTargetAloneNeverSelectsAnImage() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(store.apply(rawBytes: Data(overridePayload().utf8)))
		#expect(store.image(forBoardID: "nRF52840-Unknown", platformioTarget: "seeed_wio_tracker_L1_Pro_1W") == nil)
	}

	@Test func anUnsafeOverrideRefusesTheManifest() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let before = store.releaseTag
		#expect(!store.apply(rawBytes: Data(overridePayload(overrideSlug: "../evil").utf8)))
		#expect(!store.apply(rawBytes: Data(overridePayload(overrideSlug: "wio_é").utf8)))
		#expect(!store.apply(rawBytes: Data(overridePayload(overrideDigest: "ZZ").utf8)))
		#expect(store.releaseTag == before)
	}
}
