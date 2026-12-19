//
//  MaintenanceUF2Tests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 8/19/26.
//
//  Pins the OTAFIX bootloader map and INFO_UF2.TXT parsing (#2336). The map's
//  correctness is safety-critical — a wrong Board-ID pairing writes a
//  bootloader built for other hardware, which is unrecoverable without a debug
//  probe — so the rows are asserted against the audited set mirrored from
//  Meshtastic-Android rather than merely being internally consistent.
//

import Foundation
import Testing

@testable import Meshtastic

@Suite("OTAFIX bootloader resolution")
struct MaintenanceUF2Tests {

	/// The audited Board-ID set, mirrored from Android's OTAFIX_BY_BOARD_ID.
	/// A row appearing or vanishing here must be a deliberate change.
	private static let auditedBoardIDs: Set<String> = [
		"HT-n5262",
		"Heltec-T096-v1",
		"Heltec-T1",
		"MinewSemi-MX25LE01",
		"TRACKER L1",
		"WisBlock-RAK3401-Board",
		"WisBlock-RAK4631-Board",
		"WisMesh-Tag",
		// The Heltec Mesh Node T1's factory bootloader; the same image as "Heltec-T1".
		"mesh-node-t1",
		"muzi-Base-Board",
		"nRF52840-MeshTracker-X1",
		"nRF52840-MeshTracker-X1-v1",
		"nRF52840-Meshtastic-Generic-S140v6",
		"nRF52840-Meshtastic-Generic-S140v7",
		"nRF52840-SeeedSenseCAPSolarP1-v1",
		"nRF52840-SeeedXiao-v1",
		"nRF52840-SeeedXiaoSense-v1",
		"nRF52840-T1000-E-v1",
		"nRF52840-TEcho-v1",
		"nRF52840-ThinkNode-M3-v1",
		"nRF52840-ThinkNodeM1-v1",
		"nRF52840-ThinkNodeM6-v1",
		"nRF52840-WioTracker-L1-Pro-1W",
		"nRF52840-promicro"
	]

	@Test func mapCarriesExactlyTheAuditedBoards() {
		#expect(Set(OTAFIXBootloader.imagesByBoardID.keys) == Self.auditedBoardIDs)
	}

	/// The complete audited pairing, Board-ID → board slug in the file name, as in meshtastic/api
	/// `data/maintenanceUf2.json`. A swapped pairing passes every structural check
	/// yet writes a bootloader built for other hardware — this fixture is what fails then.
	/// Digests are not pinned: they change every release, and the download is verified
	/// against the manifest's own digest.
	private static let auditedPairings: [String: String] = [
		"HT-n5262": "heltec_t114",
		"Heltec-T096-v1": "heltec_t096",
		"Heltec-T1": "heltec_t1",
		"MinewSemi-MX25LE01": "minewsemi_mx25le01",
		"TRACKER L1": "wio_tracker_l1",
		"WisBlock-RAK3401-Board": "wiscore_rak3401",
		"WisBlock-RAK4631-Board": "wiscore_rak4631_board",
		"WisMesh-Tag": "wismesh_tag",
		"mesh-node-t1": "heltec_t1",
		"muzi-Base-Board": "muzi_base",
		"nRF52840-MeshTracker-X1": "mesh_tracker_x1",
		"nRF52840-MeshTracker-X1-v1": "mesh_tracker_x1",
		"nRF52840-Meshtastic-Generic-S140v6": "meshtastic_6.1.1",
		"nRF52840-Meshtastic-Generic-S140v7": "meshtastic_7.3.0",
		"nRF52840-SeeedSenseCAPSolarP1-v1": "sensecap_solar_p1",
		"nRF52840-SeeedXiao-v1": "xiao_nrf52840_ble",
		"nRF52840-SeeedXiaoSense-v1": "xiao_nrf52840_ble_sense",
		"nRF52840-T1000-E-v1": "t1000_e",
		"nRF52840-TEcho-v1": "lilygo_techo",
		"nRF52840-ThinkNode-M3-v1": "thinknode_m3",
		"nRF52840-ThinkNodeM1-v1": "thinknode_m1",
		"nRF52840-ThinkNodeM6-v1": "thinknode_m6",
		"nRF52840-WioTracker-L1-Pro-1W": "wio_tracker_l1_pro_1w",
		"nRF52840-promicro": "promicro_nrf52840"
	]

	@Test func everyPairingMatchesTheAuditedFixture() throws {
		#expect(OTAFIXBootloader.imagesByBoardID.count == Self.auditedPairings.count)
		for (boardID, board) in Self.auditedPairings {
			let image = try #require(OTAFIXBootloader.image(forBoardID: boardID), "missing \(boardID)")
			#expect(
				image.fileName == "update-\(board)_bootloader-\(OTAFIXBootloader.releaseTag)_nosd.uf2",
				"\(boardID) must map to the \(board) image"
			)
		}
	}

	/// Boards whose stock bootloader reports another board's Board-ID get their own build even
	/// when the manifest fetch fails. Pairings from meshtastic/api `data/maintenanceUf2.json`.
	@Test func targetOverridesResolveWithoutAFetch() throws {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let tag = store.releaseTag
		let pro = try #require(store.image(forBoardID: "TRACKER L1", platformioTarget: "seeed_wio_tracker_L1_Pro_1W"))
		#expect(pro.fileName == "update-wio_tracker_l1_pro_1w_bootloader-\(tag)_nosd.uf2")
		let wismeshTag = try #require(store.image(forBoardID: "WisBlock-RAK4631-Board", platformioTarget: "rak_wismeshtag"))
		#expect(wismeshTag.fileName == "update-wismesh_tag_bootloader-\(tag)_nosd.uf2")
	}

	@Test func supportedTargetsMatchTheAuditedSetExactly() {
		#expect(OTAFIXBootloader.supportedTargets == [
			"rak4631",
			"rak_wismeshtag",
			"rak_wismesh_pocket",
			"t-echo",
			"heltec-mesh-node-t114",
			"nrf52_promicro_diy_tcxo",
			"thinknode_m1",
			"thinknode_m3",
			"thinknode_m6",
			"tracker-t1000-e",
			"seeed_wio_tracker_L1",
			"seeed_wio_tracker_L1_eink",
			"seeed_wio_tracker_L1_Pro_1W",
			"seeed_solar_node",
			"seeed_xiao_nrf52840_kit",
			"seeed_mesh_tracker_X1",
			"muzi-base",
			"heltec-mesh-node-t096",
			"heltec-mesh-node-t1"
		])
	}

	@Test func everyRowIsInternallyConsistent() throws {
		for (boardID, image) in OTAFIXBootloader.imagesByBoardID {
			// Release-pinned URL that ends in its own file name.
			#expect(image.url.absoluteString.contains(OTAFIXBootloader.releaseTag), "\(boardID) URL is not release-pinned")
			#expect(image.url.lastPathComponent == image.fileName, "\(boardID) URL/fileName mismatch")
			#expect(image.fileName.hasPrefix("update-"), "\(boardID) is not a self-update image")
			#expect(image.fileName.hasSuffix("_nosd.uf2"), "\(boardID) image must not carry a SoftDevice")
			// Pinned digest is well-formed lowercase hex.
			#expect(image.sha256.count == 64, "\(boardID) digest length")
			#expect(image.sha256.allSatisfy { $0.isHexDigit && (!$0.isLetter || $0.isLowercase) }, "\(boardID) digest format")
			// fileName is interpolated into a path on the drive; keep it inert.
			#expect(!image.fileName.contains("/") && !image.fileName.contains(".."), "\(boardID) unsafe file name")
		}
	}

	/// The split OTAFIX's own README warns about: the two XIAO variants differ
	/// only by Board-ID, and each must resolve to its own image.
	@Test func xiaoVariantsResolveToDistinctImages() throws {
		let ble = try #require(OTAFIXBootloader.image(forBoardID: "nRF52840-SeeedXiao-v1"))
		let sense = try #require(OTAFIXBootloader.image(forBoardID: "nRF52840-SeeedXiaoSense-v1"))
		#expect(ble.fileName != sense.fileName)
		#expect(ble.sha256 != sense.sha256)
	}

	@Test func unknownBoardIDRefuses() {
		#expect(OTAFIXBootloader.image(forBoardID: "nRF52840-SomeNewBoard-v1") == nil)
		#expect(OTAFIXBootloader.image(forBoardID: "") == nil)
	}

	@Test func boardIDLookupTrimsWhitespace() {
		#expect(OTAFIXBootloader.image(forBoardID: "  WisBlock-RAK4631-Board ") != nil)
	}

	// MARK: - INFO_UF2.TXT parsing

	@Test func parsesTheCanonicalInfoFile() {
		let text = "UF2 Bootloader 0.4.3 lib/nrfx (v2.0.0) lib/tinyusb (0.10.1-293-gaf8e5a90) lib/uf2 (remotes/origin/configupdate-9-gadbb8c7)\r\nModel: WisBlock RAK4631 Board\r\nBoard-ID: WisBlock-RAK4631-Board\r\nDate: Dec 1 2021\r\n"
		#expect(OTAFIXBootloader.parseBoardID(fromInfoText: text) == "WisBlock-RAK4631-Board")
	}

	@Test func parsingIsCaseInsensitiveAndTrims() {
		#expect(OTAFIXBootloader.parseBoardID(fromInfoText: "board-id:   HT-n5262  \n") == "HT-n5262")
	}

	@Test func missingBoardIDLineIsNil() {
		#expect(OTAFIXBootloader.parseBoardID(fromInfoText: "Model: Something\r\nDate: Jan 1 2024\r\n") == nil)
		#expect(OTAFIXBootloader.parseBoardID(fromInfoText: "") == nil)
	}

	@Test func emptyBoardIDValueIsNil() {
		#expect(OTAFIXBootloader.parseBoardID(fromInfoText: "Board-ID:\r\n") == nil)
	}

	// MARK: - Last-Fault

	private static let infoWithFault = "UF2 Bootloader 2.6.0\r\nModel: WisBlock RAK4631 Board\r\nBoard-ID: WisBlock-RAK4631-Board\r\nDate: Oct 20 2026\r\nFactory-Erase: UF2 family 0x4D455348\r\nSoftDevice: S140 6.1.1\r\nLast-Fault: id=0x1 pc=0xf4a2c info=0x8\r\n"

	@Test func parsesTheLastFaultLine() {
		#expect(OTAFIXBootloader.parseLastFault(fromInfoText: Self.infoWithFault) == BootloaderFault(id: 0x1, pc: 0xF4A2C, info: 0x8))
	}

	@Test func otherInfoLinesStillParseAlongsideTheFault() {
		#expect(OTAFIXBootloader.parseBoardID(fromInfoText: Self.infoWithFault) == "WisBlock-RAK4631-Board")
		#expect(NRF52FactoryErase.parseSoftDevice(fromInfoText: Self.infoWithFault) == .s140_6_1_1)
		#expect(NRF52FactoryErase.parseFactoryEraseFamily(fromInfoText: Self.infoWithFault) == 0x4D45_5348)
	}

	@Test func lastFaultAcceptsZeroAndAnyCase() {
		#expect(OTAFIXBootloader.parseLastFault(fromInfoText: "last-fault: ID=0x0 PC=0X0 info=0xDEADBEEF\n") == BootloaderFault(id: 0, pc: 0, info: 0xDEAD_BEEF))
	}

	@Test func lastFaultSummaryMatchesTheBootloaderFormat() {
		#expect(BootloaderFault(id: 0x1, pc: 0xF4A2C, info: 0).summary == "id=0x1 pc=0xf4a2c info=0x0")
	}

	@Test func missingOrPartialLastFaultIsNil() {
		#expect(OTAFIXBootloader.parseLastFault(fromInfoText: "Board-ID: X\r\nSoftDevice: S140 7.3.0\r\n") == nil)
		#expect(OTAFIXBootloader.parseLastFault(fromInfoText: "Last-Fault: id=0x1 pc=0x2\r\n") == nil)
		#expect(OTAFIXBootloader.parseLastFault(fromInfoText: "Last-Fault: id=0x1 pc=0xzz info=0x3\r\n") == nil)
		#expect(OTAFIXBootloader.parseLastFault(fromInfoText: "Last-Fault:\r\n") == nil)
	}

	// MARK: - UX gate

	@Test func supportedTargetsMatchTheAuditedSet() {
		// Positive cases from OTAFIX's supported list…
		#expect(OTAFIXBootloader.supportsTarget("rak4631"))
		#expect(OTAFIXBootloader.supportsTarget("t-echo"))
		#expect(OTAFIXBootloader.supportsTarget("tracker-t1000-e"))
		// …and products that share a build target but have no OTAFIX bootloader
		// stay excluded (they'd refuse at Board-ID resolution anyway).
		#expect(!OTAFIXBootloader.supportsTarget("canaryone"))
		#expect(!OTAFIXBootloader.supportsTarget("tbeam"))
		#expect(!OTAFIXBootloader.supportsTarget(""))
	}

	// MARK: - Digest verification

	@Test func checksumMatchGatesTheImage() {
		let data = Data("meshtastic".utf8)
		// SHA-256 of "meshtastic"
		let good = MaintenanceUF2(
			url: URL(string: "https://example.invalid/a.uf2")!,
			fileName: "a.uf2",
			sha256: "eb5cb6dab3bf5bf095a9173a0491a63abb8889dc20f808d5245399017a5ac03d"
		)
		let bad = MaintenanceUF2(
			url: URL(string: "https://example.invalid/a.uf2")!,
			fileName: "a.uf2",
			sha256: String(repeating: "0", count: 64)
		)
		#expect(good.matches(data))
		#expect(!bad.matches(data))
		#expect(!good.matches(Data("meshtastic2".utf8)))
	}
}
