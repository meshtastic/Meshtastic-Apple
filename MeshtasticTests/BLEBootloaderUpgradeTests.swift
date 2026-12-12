//
//  BLEBootloaderUpgradeTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//
//  Pins the checks that stand between a downloaded SoftDevice + bootloader package and a radio:
//  which package a board gets, what the bootloader must report before anything is written, and
//  which packages are refused. A bootloader written to the wrong board can only be undone with a
//  debug probe, so each refusal is tested.
//

import Foundation
import Testing

@testable import Meshtastic

@Suite("Bluetooth bootloader packages")
struct BLEBootloaderPackageTests {

	private func payload(
		tag: String = "2.6.1",
		base: String? = nil,
		bleRows: String
	) -> String {
		let base = base ?? "https://github.com/meshtastic/nRF52_Bootloader/releases/download/\(tag)"
		return """
		{ "manifestVersion": 1,
		  "otafixReleaseTag": "\(tag)",
		  "otafixBase": "\(base)",
		  "otafixByBoardId": { "WisBlock-RAK4631-Board": { "otafixBoardSlug": "wiscore_rak4631_board", "sha256": "\(String(repeating: "ab", count: 32))" } },
		  "otafixSupportedTargets": ["rak4631"],
		  "otafixBleDfuByTarget": { \(bleRows) } }
		"""
	}

	private func row(
		_ target: String,
		slug: String = "wiscore_rak4631_board",
		softDevice: String = "6.1.1",
		model: String = "WisBlock RAK4631",
		sha256: String = String(repeating: "cd", count: 32)
	) -> String {
		"\"\(target)\": { \"otafixBoardSlug\": \"\(slug)\", \"softDevice\": \"\(softDevice)\", \"bleModel\": \"\(model)\", \"sha256\": \"\(sha256)\" }"
	}

	@Test("The bundled seed's packages carry their boards' models and SoftDevices")
	func bundledSeed() throws {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let tag = store.releaseTag
		let rak = try #require(store.bleBootloaderPackage(forTarget: "rak4631"))
		#expect(rak.bleModel == "WisBlock RAK4631")
		#expect(rak.softDevice == .s140_6_1_1)
		#expect(rak.version == tag)
		#expect(rak.image.fileName == "wiscore_rak4631_board_bootloader-\(tag)_s140_6.1.1.zip")
		#expect(rak.image.url.absoluteString == "https://github.com/meshtastic/nRF52_Bootloader/releases/download/\(tag)/wiscore_rak4631_board_bootloader-\(tag)_s140_6.1.1.zip")
		let t1000 = try #require(store.bleBootloaderPackage(forTarget: "tracker-t1000-e"))
		#expect(t1000.bleModel == "T1000-E")
		#expect(t1000.softDevice.rawValue == "7.3.0")
		// Boards OTAFIX supports over USB but without a Bluetooth package.
		#expect(store.bleBootloaderPackage(forTarget: "seeed_wio_tracker_L1_eink") == nil)
		#expect(store.bleBootloaderPackage(forTarget: "seeed_xiao_nrf52840_kit") == nil)
	}

	/// A malformed row is dropped silently, so a synced seed could lose a board's Bluetooth
	/// upgrade without failing anything else.
	@Test("Every Bluetooth row in the bundled seed becomes a package")
	func everyBundledRowIsKept() throws {
		let url = try #require(Bundle.main.url(forResource: MaintenanceUf2ManifestStore.bundledSeedName, withExtension: "json"))
		let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
		let targets = try #require((json["otafixBleDfuByTarget"] as? [String: Any])?.keys)
		#expect(!targets.isEmpty)
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		for target in targets {
			#expect(store.bleBootloaderPackage(forTarget: target) != nil, "\(target) was dropped")
		}
	}

	@Test("A fetched manifest replaces the packages, looked up by target in any case")
	func fetchedPackages() throws {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(store.apply(rawBytes: Data(payload(bleRows: row("seeed_wio_tracker_L1", slug: "wio_tracker_l1", softDevice: "7.3.0", model: "Wio Tracker L1")).utf8)))
		let package = try #require(store.bleBootloaderPackage(forTarget: "SEEED_wio_tracker_l1"))
		#expect(package.image.fileName == "wio_tracker_l1_bootloader-2.6.1_s140_7.3.0.zip")
		#expect(package.version == "2.6.1")
		#expect(store.bleBootloaderPackage(forTarget: "rak4631") == nil)
	}

	@Test("A manifest without Bluetooth packages offers none")
	func manifestWithoutPackages() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let withoutKey = payload(bleRows: "").replacingOccurrences(of: ",\n  \"otafixBleDfuByTarget\": {  }", with: "")
		#expect(store.apply(rawBytes: Data(withoutKey.utf8)))
		#expect(store.bleBootloaderPackage(forTarget: "rak4631") == nil)
	}

	@Test("A row missing a field drops only that board, and the rest of the manifest still applies")
	func malformedRowDropped() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let missingModel = "\"missing-model\": { \"otafixBoardSlug\": \"wiscore_rak4631_board\", \"softDevice\": \"6.1.1\", \"sha256\": \"\(String(repeating: "cd", count: 32))\" }"
		let rows = [missingModel, row("good")].joined(separator: ", ")
		#expect(store.apply(rawBytes: Data(payload(bleRows: rows).utf8)))
		#expect(store.bleBootloaderPackage(forTarget: "missing-model") == nil)
		#expect(store.bleBootloaderPackage(forTarget: "good") != nil)
	}

	@Test("Unsafe or unknown rows are dropped, and the rest of the manifest still applies")
	func badRowsDropped() {
		let store = MaintenanceUf2ManifestStore.isolatedForTesting()
		let rows = [
			row("unknown-sd", softDevice: "5.0.0"),
			row("bad-digest", sha256: "ABC"),
			row("traversal", slug: "../evil"),
			row("no-model", model: "  "),
			row("good")
		].joined(separator: ", ")
		#expect(store.apply(rawBytes: Data(payload(bleRows: rows).utf8)))
		#expect(store.bleBootloaderPackage(forTarget: "unknown-sd") == nil)
		#expect(store.bleBootloaderPackage(forTarget: "bad-digest") == nil)
		#expect(store.bleBootloaderPackage(forTarget: "traversal") == nil)
		#expect(store.bleBootloaderPackage(forTarget: "no-model") == nil)
		#expect(store.bleBootloaderPackage(forTarget: "good") != nil)
	}

	@Test("Packages only come from the bootloader releases, and only for a plain x.y.z release")
	func baseAndTagLocked() {
		let otherHost = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(otherHost.apply(rawBytes: Data(payload(base: "https://example.com/meshtastic/nRF52_Bootloader/releases/download/2.6.1", bleRows: row("rak4631")).utf8)))
		#expect(otherHost.bleBootloaderPackage(forTarget: "rak4631") == nil)

		let userinfo = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(userinfo.apply(rawBytes: Data(payload(base: "https://github.com@evil.com/meshtastic/nRF52_Bootloader/releases/download/2.6.1", bleRows: row("rak4631")).utf8)))
		#expect(userinfo.bleBootloaderPackage(forTarget: "rak4631") == nil)

		let suffixedTag = MaintenanceUf2ManifestStore.isolatedForTesting()
		#expect(suffixedTag.apply(rawBytes: Data(payload(tag: "0.9.3-OTAFIX2.4", bleRows: row("rak4631")).utf8)))
		#expect(suffixedTag.bleBootloaderPackage(forTarget: "rak4631") == nil)
	}
}

@Suite("Bluetooth bootloader checks")
struct BLEBootloaderCheckTests {

	/// A missing seed fails the test instead of trapping the test host.
	private func rakPackage() throws -> BLEBootloaderPackage {
		try #require(MaintenanceUf2ManifestStore.isolatedForTesting().bleBootloaderPackage(forTarget: "rak4631"))
	}

	@Test("The SoftDevice and version are read from the firmware revision")
	func parsesFirmwareRevision() {
		let identity = BLEBootloaderIdentity(model: "WisBlock RAK4631\0\0", firmwareRevision: "0.9.2-OTAFIX2.5 s140 6.1.1 ")
		#expect(identity.model == "WisBlock RAK4631")
		#expect(identity.softDevice == "6.1.1")
		#expect(identity.version == BootloaderVersion(major: 0, minor: 9, patch: 2))
		#expect(BLEBootloaderIdentity(model: nil, firmwareRevision: "2.6.1 S140 7.3.0").softDevice == "7.3.0")
		#expect(BLEBootloaderIdentity(model: nil, firmwareRevision: "2.6.1").softDevice == nil)
		#expect(BLEBootloaderIdentity(model: "", firmwareRevision: nil).model == nil)
	}

	@Test("The bootloader that is exactly this board and SoftDevice passes")
	func matchingBootloaderPasses() throws {
		let rak = try rakPackage()
		let identity = BLEBootloaderIdentity(model: "WisBlock RAK4631", firmwareRevision: "0.9.2 s140 6.1.1")
		try BLEBootloaderCheck.verify(identity, against: rak)
	}

	@Test("Another board, another SoftDevice, a different case, or no answer is refused")
	func mismatchesRefused() throws {
		let rak = try rakPackage()
		let cases: [BLEBootloaderIdentity] = [
			BLEBootloaderIdentity(model: "T1000-E", firmwareRevision: "0.9.2 s140 6.1.1"),
			BLEBootloaderIdentity(model: "WisBlock RAK4631", firmwareRevision: "0.9.2 s140 7.3.0"),
			BLEBootloaderIdentity(model: "wisblock rak4631", firmwareRevision: "0.9.2 s140 6.1.1"),
			BLEBootloaderIdentity(model: "WisBlock RAK4631", firmwareRevision: nil),
			BLEBootloaderIdentity(model: nil, firmwareRevision: "0.9.2 s140 6.1.1")
		]
		for identity in cases {
			#expect(throws: BLEBootloaderRefusal.self) {
				try BLEBootloaderCheck.verify(identity, against: rak)
			}
		}
	}

	@Test("A bootloader on the package's release or newer is current; older or unknown is not")
	func currentBootloader() throws {
		let rak = try rakPackage()
		let release = try #require(BootloaderVersion(tag: rak.version))
		#expect(BLEBootloaderCheck.isCurrent(BLEBootloaderIdentity(model: nil, firmwareRevision: "\(rak.version) s140 6.1.1"), for: rak))
		#expect(BLEBootloaderCheck.isCurrent(BLEBootloaderIdentity(model: nil, firmwareRevision: "\(release.major + 1).0.0 s140 6.1.1"), for: rak))
		#expect(!BLEBootloaderCheck.isCurrent(BLEBootloaderIdentity(model: nil, firmwareRevision: "2.6.1 s140 6.1.1"), for: rak))
		#expect(!BLEBootloaderCheck.isCurrent(BLEBootloaderIdentity(model: nil, firmwareRevision: "0.9.2-OTAFIX2.5 s140 6.1.1"), for: rak))
		#expect(!BLEBootloaderCheck.isCurrent(BLEBootloaderIdentity(model: nil, firmwareRevision: nil), for: rak))
	}

	@Test("A WisMesh Tag on its stock RAK4631 bootloader takes the Tag's own build, and the RAK4631's package doesn't take a Tag's")
	func wismeshTagStockBootloader() throws {
		let tag = try #require(MaintenanceUf2ManifestStore.isolatedForTesting().bleBootloaderPackage(forTarget: "rak_wismeshtag"))
		let rak = try #require(MaintenanceUf2ManifestStore.isolatedForTesting().bleBootloaderPackage(forTarget: "rak4631"))
		let stock = BLEBootloaderIdentity(model: "WisBlock RAK4631", firmwareRevision: "\(tag.version) s140 6.1.1")
		let own = BLEBootloaderIdentity(model: "WisMesh Tag", firmwareRevision: "\(tag.version) s140 6.1.1")
		try BLEBootloaderCheck.verify(stock, against: tag, acceptingStock: true)
		try BLEBootloaderCheck.verify(own, against: tag, acceptingStock: true)
		try BLEBootloaderCheck.verify(own, against: tag)
		#expect(throws: BLEBootloaderRefusal.self) { try BLEBootloaderCheck.verify(own, against: rak, acceptingStock: true) }
		// After the write only the Tag's own build passes.
		#expect(throws: BLEBootloaderRefusal.self) { try BLEBootloaderCheck.verify(stock, against: tag) }
		#expect(BLEBootloaderCheck.isStock(stock, for: tag))
		#expect(!BLEBootloaderCheck.isStock(own, for: tag))
		#expect(!BLEBootloaderCheck.isStock(stock, for: rak))
		// The SoftDevice still has to match.
		let otherSoftDevice = BLEBootloaderIdentity(model: "WisBlock RAK4631", firmwareRevision: "\(tag.version) s140 7.3.0")
		#expect(throws: BLEBootloaderRefusal.self) {
			try BLEBootloaderCheck.verify(otherSoftDevice, against: tag, acceptingStock: true)
		}
		#expect(!BLEBootloaderCheck.isStock(otherSoftDevice, for: tag))
		// The stock build on the latest release still gets the Tag's own; the Tag's own is current.
		#expect(!BLEBootloaderCheck.isCurrent(stock, for: tag))
		#expect(BLEBootloaderCheck.isCurrent(own, for: tag))
	}

	@Test("A SenseCAP Solar Node P1 on its stock XIAO nRF52840 bootloader takes the Solar's own build")
	func solarNodeStockBootloader() throws {
		let solar = try #require(MaintenanceUf2ManifestStore.isolatedForTesting().bleBootloaderPackage(forTarget: "seeed_solar_node"))
		let stock = BLEBootloaderIdentity(model: "XIAO nRF52840", firmwareRevision: "0.9.2 s140 7.3.0")
		try BLEBootloaderCheck.verify(stock, against: solar, acceptingStock: true)
		#expect(BLEBootloaderCheck.isStock(stock, for: solar))
		#expect(!BLEBootloaderCheck.isCurrent(stock, for: solar))
		// After the write only the Solar's own build passes, and the SoftDevice still has to match.
		#expect(throws: BLEBootloaderRefusal.self) { try BLEBootloaderCheck.verify(stock, against: solar) }
		let otherSoftDevice = BLEBootloaderIdentity(model: "XIAO nRF52840", firmwareRevision: "0.9.2 s140 6.1.1")
		#expect(throws: BLEBootloaderRefusal.self) {
			try BLEBootloaderCheck.verify(otherSoftDevice, against: solar, acceptingStock: true)
		}
		// Other Seeed boards don't take the XIAO bootloader.
		let l1 = try #require(MaintenanceUf2ManifestStore.isolatedForTesting().bleBootloaderPackage(forTarget: "seeed_wio_tracker_L1"))
		#expect(throws: BLEBootloaderRefusal.self) { try BLEBootloaderCheck.verify(stock, against: l1, acceptingStock: true) }
	}

	@Test("Stock models come from the manifest row, trimmed, without blanks, repeats or the board's own model")
	func stockModelsComeFromTheManifestRow() throws {
		let row = BLEBootloaderRow(
			slug: "wismesh_tag",
			softDevice: "6.1.1",
			bleModel: "WisMesh Tag",
			sha256: String(repeating: "a", count: 64),
			stockBleModels: [" WisBlock RAK4631 ", "", "WisMesh Tag", "WisBlock RAK4631"]
		)
		let package = try #require(OTAFIXBootloader.blePackage(
			row,
			releaseTag: "2.6.3",
			base: "https://github.com/meshtastic/nRF52_Bootloader/releases/download/2.6.3"
		))
		#expect(package.acceptedModels == ["WisMesh Tag", "WisBlock RAK4631"])
		let plain = BLEBootloaderRow(slug: "wismesh_tag", softDevice: "6.1.1", bleModel: "WisMesh Tag", sha256: row.sha256)
		let own = try #require(OTAFIXBootloader.blePackage(plain, releaseTag: "2.6.3", base: "https://github.com/meshtastic/nRF52_Bootloader/releases/download/2.6.3"))
		#expect(own.acceptedModels == ["WisMesh Tag"])
	}

	@Test("The install wait runs about ten minutes and says the radio may be on USB once it is late")
	@MainActor
	func installWaitAndUSBHint() {
		typealias Timing = BLEBootloaderUpgradeModel.Timing
		#expect(Timing.swapFirstLook + Timing.swapTimeout == .seconds(600))
		#expect(!BLEBootloaderUpgradeModel.showsUSBHint(after: .seconds(60)))
		#expect(BLEBootloaderUpgradeModel.showsUSBHint(after: Timing.usbHintAfter))
		// Shown well before the wait gives up, so there is time to unplug and restart the radio.
		#expect(Timing.usbHintAfter < Timing.swapFirstLook + Timing.swapTimeout - .seconds(300))
	}

	@Test("A package with a known SoftDevice and bootloader split passes")
	func packageWithSizesPasses() throws {
		try BLEBootloaderCheck.verifyPackage(softDevice: 151_016, bootloader: 39_000, application: 0, parts: 1)
	}

	@Test("A package without the split, with an application, or in two parts is refused")
	func badPackagesRefused() {
		#expect(throws: BLEBootloaderRefusal.packageSizesUnknown) {
			try BLEBootloaderCheck.verifyPackage(softDevice: 190_015, bootloader: 1, application: 0, parts: 1)
		}
		#expect(throws: BLEBootloaderRefusal.packageNotBootloader) {
			try BLEBootloaderCheck.verifyPackage(softDevice: 151_016, bootloader: 39_000, application: 200_000, parts: 1)
		}
		#expect(throws: BLEBootloaderRefusal.packageNotBootloader) {
			try BLEBootloaderCheck.verifyPackage(softDevice: 151_016, bootloader: 39_000, application: 0, parts: 2)
		}
		#expect(throws: BLEBootloaderRefusal.packageNotBootloader) {
			try BLEBootloaderCheck.verifyPackage(softDevice: 0, bootloader: 39_000, application: 0, parts: 1)
		}
	}

	@Test("This radio's own bootloader wins over any other")
	func choosesOwnRadio() {
		let mine = UUID(), other = UUID()
		let candidates = [found(other), found(mine)]
		#expect(BLEBootloaderChoice.choose(from: candidates, preferred: [mine]) == .found(found(mine)))
	}

	@Test("A single unknown Legacy bootloader is taken; two are refused as ambiguous")
	func singleOrAmbiguous() {
		let one = found(UUID())
		#expect(BLEBootloaderChoice.choose(from: [one], preferred: [UUID()]) == .found(one))
		#expect(BLEBootloaderChoice.choose(from: [found(UUID()), found(UUID())], preferred: []) == .ambiguous)
		#expect(BLEBootloaderChoice.choose(from: [], preferred: []) == BLEBootloaderChoice.none)
	}

	@Test("A bootloader already advertising before the restart is never taken as this radio's")
	func bystandersNeverTaken() {
		let mine = UUID()
		let bystander = found(UUID())
		let newcomer = found(UUID())
		#expect(BLEBootloaderChoice.choose(from: [bystander], preferred: [mine], bystanders: [bystander.identifier]) == BLEBootloaderChoice.none)
		#expect(BLEBootloaderChoice.choose(from: [bystander, newcomer], preferred: [mine], bystanders: [bystander.identifier]) == .found(newcomer))
		// This radio's own identifier still wins.
		#expect(BLEBootloaderChoice.choose(from: [found(mine)], preferred: [mine], bystanders: [mine]) == .found(found(mine)))
	}

	@Test("Other Secure DFU devices are ignored; this radio answering with Secure DFU is reported")
	func secureHandling() {
		let mine = UUID()
		let stranger = found(UUID(), secure: true)
		let legacy = found(UUID())
		#expect(BLEBootloaderChoice.choose(from: [stranger, legacy], preferred: [mine]) == .found(legacy))
		#expect(BLEBootloaderChoice.choose(from: [stranger], preferred: [mine]) == BLEBootloaderChoice.none)
		let mineSecure = found(mine, secure: true)
		#expect(BLEBootloaderChoice.choose(from: [mineSecure, legacy], preferred: [mine]) == .secure(mineSecure))
	}

	private func found(_ identifier: UUID, secure: Bool = false) -> BLEBootloaderLink.Found {
		BLEBootloaderLink.Found(identifier: identifier, name: nil, isSecure: secure)
	}
}

@Suite("Bluetooth bootloader firmware reinstall")
struct BLEBootloaderReinstallTests {

	private let files: [FirmwareFile]

	init() throws {
		let hardware = DeviceHardwareEntity()
		hardware.platformioTarget = "tracker-t1000-e"
		hardware.architecture = "nrf52840"
		files = try [
			("v2.7.26.54e0d8d", ReleaseType.stable),
			("v2.8.2.d5f1619", .alpha),
			("v2.8.3.65961e2", .alpha)
		].flatMap { version, type in
			let release = FirmwareReleaseEntity()
			release.versionId = version
			release.releaseType = type.rawValue
			return try [
				FirmwareFile(firmware: release, hardware: hardware, type: .otaZip),
				FirmwareFile(firmware: release, hardware: hardware, type: .uf2)
			]
		}
	}

	@Test("The version the radio runs is reinstalled, alpha or stable")
	func reinstallsRunningVersion() {
		let alpha = BLEBootloaderReinstall.firmware(current: "2.8.2.d5f1619", files: files)
		#expect(alpha?.versionId == "v2.8.2.d5f1619")
		#expect(alpha?.firmwareType == .otaZip)
		#expect(BLEBootloaderReinstall.firmware(current: "2.7.26", files: files)?.versionId == "v2.7.26.54e0d8d")
	}

	@Test("Without the running version, the newest stable that isn't older is used")
	func prefersStable() {
		#expect(BLEBootloaderReinstall.firmware(current: "2.7.15.567b8ea", files: files)?.versionId == "v2.7.26.54e0d8d")
	}

	@Test("With no stable to move to, the nearest newer alpha is used, never an older release")
	func neverMovesBack() {
		#expect(BLEBootloaderReinstall.firmware(current: "2.8.1.8e6a88d", files: files)?.versionId == "v2.8.2.d5f1619")
		#expect(BLEBootloaderReinstall.firmware(current: "2.9.0", files: files) == nil)
		#expect(BLEBootloaderReinstall.firmware(current: nil, files: files) == nil)
	}

	@Test("A file known to be missing on the server is never picked")
	func skipsUnavailable() throws {
		let missing = try #require(files.first { $0.versionId == "v2.7.26.54e0d8d" && $0.firmwareType == .otaZip })
		missing.status = .unavailable
		defer { missing.status = .notDownloaded }
		#expect(BLEBootloaderReinstall.firmware(current: "2.7.26.54e0d8d", files: files)?.versionId != "v2.7.26.54e0d8d")
	}

	@Test("A nightly build is only used when it is the running version")
	func skipsNightly() throws {
		let hardware = DeviceHardwareEntity()
		hardware.platformioTarget = "tracker-t1000-e"
		hardware.architecture = "nrf52840"
		let release = FirmwareReleaseEntity()
		release.versionId = "v2.8.4.aaaaaaa"
		release.releaseType = ReleaseType.nightly.rawValue
		let nightly = try FirmwareFile(firmware: release, hardware: hardware, type: .otaZip)
		#expect(BLEBootloaderReinstall.firmware(current: "2.8.3.65961e2", files: files + [nightly])?.versionId == "v2.8.3.65961e2")
		#expect(BLEBootloaderReinstall.firmware(current: "2.8.4.aaaaaaa", files: files + [nightly])?.versionId == "v2.8.4.aaaaaaa")
		#expect(BLEBootloaderReinstall.firmware(current: "2.8.3.9999999", files: [nightly]) == nil)
	}
}
