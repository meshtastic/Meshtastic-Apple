//
//  RadioSetupModel.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 11/2/26.
//
//  The state of the radio setup flow: plain values copied from the connected node, the
//  draft LoRa config and names, and the saves. Nothing here holds a SwiftData object, so a
//  restart or reconnect in the middle of the flow leaves it standing.
//

import Foundation
import MeshtasticProtobufs
import SwiftData

enum RadioSetupStep: Hashable, CaseIterable {
	case intro, region, preset, name, beacons, done

	var screenName: ScreenName {
		switch self {
		case .intro: .radioSetupIntro
		case .region: .radioSetupRegion
		case .preset: .radioSetupPreset
		case .name: .radioSetupName
		case .beacons: .radioSetupBeacons
		case .done: .radioSetupDone
		}
	}
}

/// What the rows that open the flow offer for the connected radio: Set Up Radio until
/// something the flow sets beyond the region has changed from the firmware's defaults,
/// then Edit Radio Settings.
enum RadioSetupEntry: Equatable {
	/// No region, so the radio can't talk to anyone yet.
	case regionNotSet
	/// A region, with the preset, names and status still the firmware's defaults.
	case setUp
	/// The radio has been set up, so the flow edits it.
	case edit

	/// The rule, from what the store has for the radio. The LoRa values are nil until the radio
	/// sends its config, and the status is nil where `firmwareHasStatus` says the firmware has none.
	init(
		nodeNum: Int64,
		regionCode: Int?,
		usePreset: Bool?,
		modemPreset: Int?,
		longName: String?,
		shortName: String?,
		status: String?
	) {
		let changedPreset = usePreset == false || (modemPreset ?? ModemPresets.longFast.rawValue) != ModemPresets.longFast.rawValue
		let hasStatus = !(status ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		if regionCode == RegionCodes.unset.rawValue {
			self = .regionNotSet
		} else if changedPreset || hasStatus || !Self.hasDefaultNames(nodeNum: nodeNum, longName: longName, shortName: shortName) {
			self = .edit
		} else {
			self = .setUp
		}
	}

	/// Whether a radio on this firmware has a status message: it came with 2.8. The one check
	/// Connect, Settings and the flow use, each with the version it already reads. A version
	/// that isn't known counts, like the app's other version gates.
	///
	/// Firmware built without git reports a bare "2.8.0" rather than "2.8.0.abc1234", and the
	/// app stores the reported version without its last part, so that radio is stored as "2.8".
	/// Missing parts count as 0 here, or "2.8" would sort before "2.8.0" and lose its status.
	static func firmwareHasStatus(_ firmwareVersion: String?) -> Bool {
		NodeInfoEntity.firmware(firmwareVersion.map(Self.paddedToThreeParts), isAtLeast: "2.8.0")
	}

	/// "2.8" as "2.8.0" and "3" as "3.0.0". Anything else, such as a version with a build hash
	/// or one that isn't numbers, is left as it is.
	private static func paddedToThreeParts(_ version: String) -> String {
		let parts = version.split(separator: ".", omittingEmptySubsequences: false)
		guard parts.count < 3, parts.allSatisfy({ UInt($0) != nil }) else { return version }
		return version + String(repeating: ".0", count: 3 - parts.count)
	}

	/// The firmware names a new radio "Meshtastic" and the last four hex digits of its node
	/// number, with those four digits as the short name. A name not known yet counts as default.
	private static func hasDefaultNames(nodeNum: Int64, longName: String?, shortName: String?) -> Bool {
		let last4 = String(nodeNum.toHex().suffix(4))
		let defaultLong = (longName ?? "").isEmpty || longName?.lowercased() == "meshtastic \(last4)"
		let defaultShort = (shortName ?? "").isEmpty || shortName?.lowercased() == last4
		return defaultLong && defaultShort
	}

	/// The connected radio's entry. No region wins; then the live node once it has loaded, then
	/// what the store had for the radio while it connects, then Set Up Radio for a radio the app
	/// hasn't stored. `live` and `stored` are worked out without the region.
	static func forConnectedRadio(regionCode: Int?, live: RadioSetupEntry?, stored: RadioSetupEntry?) -> RadioSetupEntry {
		if regionCode == RegionCodes.unset.rawValue { return .regionNotSet }
		return live ?? stored ?? .setUp
	}
}

@MainActor @Observable
final class RadioSetupModel {
	static let shortNameBytes = 4
	/// The firmware caps a status message at 80 bytes of UTF-8.
	static let statusBytes = 80

	let nodeNum: Int64
	let deviceName: String
	let hardwareName: String?
	let hardwareModelId: Int32?
	let firmwareVersion: String?
	let supports2_8: Bool
	/// The strict gate: a LoRa change restarts the radio unless the live firmware says otherwise.
	let appliesWithoutReboot: Bool
	/// A licensed operator's long name is made from the call sign, so the name page is skipped.
	let isLicensed: Bool
	let longNameLimit: Int
	let isUnmessagable: Bool
	/// The radio had been set up before the flow opened, so the intro reads Edit Radio Settings.
	let isEditing: Bool

	/// What the radio reported, and the draft the pages edit.
	private(set) var loaded: Config.LoRaConfig
	var draft: Config.LoRaConfig
	private(set) var loadedLongName: String
	private(set) var loadedShortName: String
	private(set) var longName: String
	private(set) var shortName: String
	/// The status message, on 2.8. Set from the name page.
	private(set) var loadedStatus: String
	private(set) var status: String
	/// Whether the radio listens for beacons, as the beacons page last saw it. Nil before it opens.
	var listensForBeacons: Bool?

	/// The region taken from the phone's region setting when the radio had none, so the
	/// region page can say where it came from. Nil when the radio already had one or the
	/// setting gave no answer.
	private(set) var suggestedRegion: RegionCodes?

	var path: [RadioSetupStep] = []
	var isSaving = false
	var saveError: String?
	/// Set after a LoRa save on firmware that restarts for it, until the radio is back.
	var isAwaitingReconnect = false

	init(
		nodeNum: Int64,
		deviceName: String,
		hardwareName: String?,
		hardwareModelId: Int32?,
		firmwareVersion: String?,
		supports2_8: Bool,
		appliesWithoutReboot: Bool,
		isLicensed: Bool,
		longNameLimit: Int,
		loRaConfig: Config.LoRaConfig,
		longName: String,
		shortName: String,
		status: String = "",
		isUnmessagable: Bool = false
	) {
		self.nodeNum = nodeNum
		self.deviceName = deviceName
		self.hardwareName = hardwareName
		self.hardwareModelId = hardwareModelId
		self.firmwareVersion = firmwareVersion
		self.supports2_8 = supports2_8
		self.appliesWithoutReboot = appliesWithoutReboot
		self.isLicensed = isLicensed
		self.longNameLimit = longNameLimit
		self.isUnmessagable = isUnmessagable
		self.loaded = loRaConfig
		self.draft = loRaConfig
		self.loadedLongName = longName
		self.loadedShortName = shortName
		self.longName = longName
		self.shortName = shortName
		self.loadedStatus = status
		self.status = status
		self.isEditing = RadioSetupEntry(
			nodeNum: nodeNum,
			regionCode: loRaConfig.region.rawValue,
			usePreset: loRaConfig.usePreset,
			modemPreset: loRaConfig.modemPreset.rawValue,
			longName: longName,
			shortName: shortName,
			status: supports2_8 ? status : nil
		) == .edit
	}

	/// Copies what the flow needs from the node in the store. Nil when the node is not there.
	convenience init?(nodeNum: Int64, context: ModelContext, accessoryManager: AccessoryManager) {
		guard let node = getNodeInfo(id: nodeNum, context: context) else { return nil }
		// The live session's version, through the status check Connect and Settings use. The
		// status came with 2.8, the same floor as the flow's other 2.8 pages.
		let supports2_8 = RadioSetupEntry.firmwareHasStatus(accessoryManager.capabilityFirmwareVersion)
		var lora = node.loRaConfig.map { Config.LoRaConfig(entity: $0) } ?? Config.LoRaConfig()
		if node.loRaConfig == nil {
			// A radio that has not sent its config yet runs on a preset, like the firmware default.
			lora.usePreset = true
		}
		let hardwareModelId = node.user?.hwModelId ?? 0
		self.init(
			nodeNum: nodeNum,
			deviceName: node.user?.longName ?? String(localized: "Connected radio", comment: "Radio setup; name shown when the radio has none"),
			hardwareName: node.user?.hwDisplayName ?? node.user?.hwModel,
			hardwareModelId: hardwareModelId > 0 ? hardwareModelId : nil,
			firmwareVersion: node.metadata?.firmwareVersion ?? accessoryManager.connectedVersion,
			supports2_8: supports2_8,
			appliesWithoutReboot: accessoryManager.appliesLoRaConfigWithoutReboot,
			isLicensed: node.user?.isLicensed ?? false,
			longNameLimit: NodeNameLimits.longNameBytes(storesCompactNames: supports2_8),
			loRaConfig: lora,
			longName: node.user?.longName ?? "",
			shortName: node.user?.shortName ?? "",
			status: supports2_8
				? NodeNameLimits.trimmed(
					NodeInfoEntity.statusMessagePrefill(configured: node.statusMessageConfig?.nodeStatus, live: node.nodeStatus),
					toBytes: Self.statusBytes)
				: "",
			isUnmessagable: node.user?.unmessagable ?? false
		)
		let suggested = RegionCodes.suggested(for: .current)
		applySuggestedRegion(suggested, regionInfo: suggested.flatMap { accessoryManager.loRaRegionPresets[$0.protoEnumValue()] })
	}

	// MARK: - What the pages show

	var region: RegionCodes? { RegionCodes(rawValue: draft.region.rawValue) }
	var preset: ModemPresets? { ModemPresets(rawValue: draft.modemPreset.rawValue) }

	/// A region this app can write back. The radio may report one from newer firmware.
	var isRegionSupported: Bool {
		LoRaRegionValidation.supportedRegion(rawValue: draft.region.rawValue) != nil
	}

	var hasChosenRegion: Bool { isRegionSupported && draft.region != .unset }

	var hasLoRaChanges: Bool {
		draft.region != loaded.region || draft.modemPreset != loaded.modemPreset || draft.usePreset != loaded.usePreset
	}

	var restartsOnLoRaSave: Bool { hasLoRaChanges && !appliesWithoutReboot }

	var hasNameChanges: Bool { longName != loadedLongName || shortName != loadedShortName }

	var hasStatusChanges: Bool { supports2_8 && status != loadedStatus }

	var canSaveName: Bool {
		!longName.trimmingCharacters(in: .whitespaces).isEmpty && !shortName.isEmpty && !isAwaitingReconnect
	}

	/// The hardware and firmware the radio reported, for the intro page.
	var radioSummary: String? {
		var parts: [String] = []
		if let hardwareName { parts.append(hardwareName) }
		if let firmwareVersion {
			parts.append(String.localizedStringWithFormat(
				String(localized: "Firmware %@", comment: "Radio setup intro; the argument is the version"), firmwareVersion))
		}
		return parts.isEmpty ? nil : parts.joined(separator: " · ")
	}

	var presetSummary: String {
		guard draft.usePreset else {
			return String(localized: "Custom", comment: "LoRa preset shown when the radio uses its own modem settings")
		}
		return preset?.description ?? ModemPresets.longFast.description
	}

	var nameSummary: String {
		guard !longName.isEmpty else { return String(localized: "Not set", comment: "Radio setup summary") }
		return shortName.isEmpty ? longName : "\(longName) (\(shortName))"
	}

	var statusSummary: String {
		status.isEmpty ? String(localized: "Not set", comment: "Radio setup summary") : status
	}

	var usBandwidthWarning: String? {
		ModemPresets.usBandwidthWarning(region: region, preset: preset, supports2_8: supports2_8)
	}

	func availablePresets(regionInfo: RegionPresetInfo?) -> [ModemPresets] {
		ModemPresets.available(forRegion: region, current: preset, supports2_8: supports2_8, regionInfo: regionInfo)
	}

	// MARK: - Choices

	/// Picks a region and, on 2.8, the preset that goes with it: Long Turbo for a fresh US
	/// radio, or the region's recommended preset when the current one is not legal there. A fresh
	/// radio runs on a preset; a configured one keeps its mode, so custom modem settings
	/// survive a region change until a preset is chosen on the next page.
	func selectRegion(_ region: RegionCodes, regionInfo: RegionPresetInfo?) {
		let factoryFresh = loaded.region == .unset
		draft.region = region.protoEnumValue()
		if factoryFresh {
			draft.usePreset = true
		}
		if let next = ModemPresets.presetToSelect(
			forRegion: draft.region,
			factoryFresh: factoryFresh,
			supports2_8: supports2_8,
			usePreset: draft.usePreset,
			regionInfo: regionInfo,
			currentPreset: preset) {
			draft.modemPreset = next.protoEnumValue()
		}
	}

	/// Starts the draft on `region` when the radio has none, and remembers it so the region
	/// page asks for a confirmation rather than a choice. A radio that already has a region
	/// keeps it.
	func applySuggestedRegion(_ region: RegionCodes?, regionInfo: RegionPresetInfo?) {
		guard let region, loaded.region == .unset,
			  RegionCodes.selectable(supports2_8: supports2_8).contains(region) else { return }
		suggestedRegion = region
		selectRegion(region, regionInfo: regionInfo)
	}

	func selectPreset(_ preset: ModemPresets) {
		draft.modemPreset = preset.protoEnumValue()
		draft.usePreset = true
	}

	func setLongName(_ typed: String) {
		longName = NodeNameLimits.trimmed(typed.withoutVariationSelectors, toBytes: longNameLimit)
	}

	func setShortName(_ typed: String) {
		shortName = NodeNameLimits.trimmed(typed.withoutVariationSelectors, toBytes: Self.shortNameBytes)
	}

	func setStatus(_ typed: String) {
		status = NodeNameLimits.trimmed(typed, toBytes: Self.statusBytes)
	}

	// MARK: - Steps

	/// The page after `step`. Licensed operators skip the name page: their long name is made
	/// from the call sign in User Config. The beacons page is for firmware 2.8 and later.
	static func nextStep(after step: RadioSetupStep, isLicensed: Bool, supports2_8: Bool = false) -> RadioSetupStep? {
		let afterName: RadioSetupStep = supports2_8 ? .beacons : .done
		switch step {
		case .intro: return .region
		case .region: return .preset
		case .preset: return isLicensed ? afterName : .name
		case .name: return afterName
		case .beacons: return .done
		case .done: return nil
		}
	}

	func advance(from step: RadioSetupStep) {
		guard let next = Self.nextStep(after: step, isLicensed: isLicensed, supports2_8: supports2_8) else { return }
		path.append(next)
	}

	// MARK: - Saves

	private static var notConnectedMessage: String {
		String(localized: "Your radio is not connected. Reconnect and try again.", comment: "Radio setup save error")
	}

	/// The connected radio's user record, fetched at save time so a reconnect in the middle
	/// of the flow never leaves a stale object in hand.
	private func connectedUser(_ accessoryManager: AccessoryManager, _ context: ModelContext) -> UserEntity? {
		guard accessoryManager.isConnected, accessoryManager.activeDeviceNum == nodeNum,
			  let node = getNodeInfo(id: nodeNum, context: context) else { return nil }
		return node.user
	}

	/// Writes the region and preset when they changed. Returns whether the flow may move on.
	@discardableResult
	func saveLoRa(using accessoryManager: AccessoryManager, context: ModelContext) async -> Bool {
		guard hasLoRaChanges else { return true }
		guard let user = connectedUser(accessoryManager, context) else {
			saveError = Self.notConnectedMessage
			return false
		}
		isSaving = true
		saveError = nil
		defer { isSaving = false }
		do {
			UserDefaults.modemPreset = draft.modemPreset.rawValue
			_ = try await accessoryManager.saveLoRaConfig(config: draft, fromUser: user, toUser: user)
			// On 2.8 the change applies live, so ask for the node database to pick up the
			// radio's answers for the new settings.
			accessoryManager.refreshNodeDatabaseAfterLoRaChange()
			isAwaitingReconnect = !appliesWithoutReboot
			loaded = draft
			return true
		} catch {
			saveError = error.localizedDescription
			return false
		}
	}

	/// Writes the names when they changed. Returns whether the flow may move on.
	@discardableResult
	func saveName(using accessoryManager: AccessoryManager, context: ModelContext) async -> Bool {
		guard hasNameChanges else { return true }
		guard let user = connectedUser(accessoryManager, context) else {
			saveError = Self.notConnectedMessage
			return false
		}
		isSaving = true
		saveError = nil
		defer { isSaving = false }
		var owner = User()
		owner.longName = longName
		owner.shortName = shortName
		owner.isUnmessagable = isUnmessagable
		do {
			_ = try await accessoryManager.saveUser(config: owner, fromUser: user, toUser: user)
			loadedLongName = longName
			loadedShortName = shortName
			return true
		} catch {
			saveError = error.localizedDescription
			return false
		}
	}

	/// Writes the status message when it changed, on 2.8. Returns whether the flow may move on.
	@discardableResult
	func saveStatus(using accessoryManager: AccessoryManager, context: ModelContext) async -> Bool {
		guard hasStatusChanges else { return true }
		guard let user = connectedUser(accessoryManager, context) else {
			saveError = Self.notConnectedMessage
			return false
		}
		isSaving = true
		saveError = nil
		defer { isSaving = false }
		var config = ModuleConfig.StatusMessageConfig()
		config.nodeStatus = status
		do {
			_ = try await accessoryManager.saveStatusMessageModuleConfig(config: config, fromUser: user, toUser: user)
			// The node list shows the new status now rather than at the next broadcast.
			if let node = user.userNode {
				node.nodeStatus = status.isEmpty ? nil : status
				node.statusMessageConfig?.nodeStatus = status
				try? context.save()
			}
			loadedStatus = status
			return true
		} catch {
			saveError = error.localizedDescription
			return false
		}
	}

	/// Turns listening for beacons on or off, keeping the rest of the radio's beacon settings.
	/// Needs the radio's beacon config in the store.
	func setListening(_ listen: Bool, using accessoryManager: AccessoryManager, context: ModelContext) async {
		guard let user = connectedUser(accessoryManager, context) else {
			saveError = Self.notConnectedMessage
			return
		}
		guard let stored = user.userNode?.meshBeaconConfig else { return }
		var values = MeshBeaconConfigValues(entity: stored)
		values.flags = MeshBeaconFlags.setting(values.flags, MeshBeaconFlags.listenEnabled, to: listen)
		isSaving = true
		saveError = nil
		defer { isSaving = false }
		do {
			_ = try await accessoryManager.saveMeshBeaconModuleConfig(config: values.config, fromUser: user, toUser: user)
			listensForBeacons = listen
		} catch {
			saveError = error.localizedDescription
		}
	}
}
