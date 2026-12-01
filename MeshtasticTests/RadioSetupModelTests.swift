//
//  RadioSetupModelTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 11/2/26.
//
import Foundation
import SwiftData
import Testing
import MeshtasticProtobufs
@testable import Meshtastic

@Suite("RadioSetupModel")
@MainActor
struct RadioSetupModelTests {

	private func model(
		region: RegionCodes = .unset,
		preset: ModemPresets = .longFast,
		usePreset: Bool = true,
		supports2_8: Bool = true,
		appliesWithoutReboot: Bool = true,
		isLicensed: Bool = false,
		longName: String = "Meshtastic 1234",
		shortName: String = "1234",
		status: String = ""
	) -> RadioSetupModel {
		var lora = Config.LoRaConfig()
		lora.usePreset = usePreset
		lora.region = region.protoEnumValue()
		lora.modemPreset = preset.protoEnumValue()
		return RadioSetupModel(
			nodeNum: 0x1234, deviceName: "Meshtastic 1234", hardwareName: "T-Beam", hardwareModelId: 4,
			firmwareVersion: "2.8.0", supports2_8: supports2_8, appliesWithoutReboot: appliesWithoutReboot,
			isLicensed: isLicensed, longNameLimit: 24, loRaConfig: lora, longName: longName, shortName: shortName,
			status: status)
	}

	// MARK: Steps

	@Test func pagesRunRegionPresetNameDone() {
		#expect(RadioSetupModel.nextStep(after: .intro, isLicensed: false) == .region)
		#expect(RadioSetupModel.nextStep(after: .region, isLicensed: false) == .preset)
		#expect(RadioSetupModel.nextStep(after: .preset, isLicensed: false) == .name)
		#expect(RadioSetupModel.nextStep(after: .name, isLicensed: false) == .done)
		#expect(RadioSetupModel.nextStep(after: .done, isLicensed: false) == nil)
	}

	@Test func licensedOperatorsSkipTheNamePage() {
		#expect(RadioSetupModel.nextStep(after: .preset, isLicensed: true) == .done)
	}

	@Test("On firmware 2.8 the beacons page comes after the name, or after the preset when licensed")
	func testBeaconsStepOn28() {
		#expect(RadioSetupModel.nextStep(after: .name, isLicensed: false, supports2_8: true) == .beacons)
		#expect(RadioSetupModel.nextStep(after: .preset, isLicensed: true, supports2_8: true) == .beacons)
		#expect(RadioSetupModel.nextStep(after: .beacons, isLicensed: false, supports2_8: true) == .done)
		#expect(RadioSetupModel.nextStep(after: .name, isLicensed: false, supports2_8: false) == .done)
	}

	@Test func advancePushesTheNextPage() {
		let model = model()
		model.advance(from: .intro)
		model.advance(from: .region)
		#expect(model.path == [.region, .preset])
		model.advance(from: .done)
		#expect(model.path == [.region, .preset])
	}

	@Test func everyStepHasItsOwnScreenName() {
		#expect(Set(RadioSetupStep.allCases.map(\.screenName)).count == RadioSetupStep.allCases.count)
	}

	@Test func theIntroReadsEditOnceTheRadioHasBeenSetUp() {
		#expect(!model().isEditing, "no region yet")
		#expect(!model(region: .us).isEditing, "a region alone")
		#expect(model(region: .us, longName: "Base Camp").isEditing)
	}

	@Test func eachSettingTheFlowSetsMeansEditing() {
		#expect(!model(region: .us, supports2_8: false, status: "On the trail").isEditing, "no status before 2.8")
		#expect(model(region: .us, status: "On the trail").isEditing)
		#expect(!model(region: .us, isLicensed: true).isEditing, "licensed with only a region set")
		#expect(model(region: .us, preset: .longTurbo).isEditing)
		#expect(model(region: .us, usePreset: false).isEditing, "custom modem settings")
	}

	@Test func theIntroPageTitleAndTextFollowTheModel() {
		let setUp = RadioSetupIntroPage(model: model(region: .us), onNotNow: {})
		#expect(setUp.title == "Set Up Your Radio")
		#expect(String(setUp.intro.characters) == "A few settings get your radio talking on the mesh. You can change them later in Settings.")
		let edit = RadioSetupIntroPage(model: model(region: .us, longName: "Base Camp"), onNotNow: {})
		#expect(edit.title == "Edit Radio Settings")
		#expect(String(edit.intro.characters) == "Check or change the settings your radio uses on the mesh.")
	}

	// MARK: Region and preset

	@Test func nothingChangesUntilTheUserDoes() {
		let model = model(region: .us, preset: .longTurbo)
		#expect(!model.hasLoRaChanges)
		#expect(!model.hasNameChanges)
		#expect(model.hasChosenRegion)
		#expect(!model.restartsOnLoRaSave)
	}

	@Test func anUnsetRegionCannotContinue() {
		#expect(!model().hasChosenRegion)
		#expect(model().isRegionSupported, "unset is a region this app knows, just not one to keep")
	}

	@Test func aRegionFromNewerFirmwareIsNotSupported() {
		var lora = Config.LoRaConfig()
		lora.usePreset = true
		lora.region = .UNRECOGNIZED(999)
		let model = RadioSetupModel(
			nodeNum: 1, deviceName: "Radio", hardwareName: nil, hardwareModelId: nil, firmwareVersion: nil,
			supports2_8: true, appliesWithoutReboot: true, isLicensed: false, longNameLimit: 24,
			loRaConfig: lora, longName: "", shortName: "")
		#expect(!model.isRegionSupported)
		#expect(!model.hasChosenRegion)
		#expect(model.region == nil)
	}

	@Test func thePhonesRegionStartsTheDraftWhenTheRadioHasNone() {
		let fresh = model()
		fresh.applySuggestedRegion(.us, regionInfo: nil)
		#expect(fresh.suggestedRegion == .us)
		#expect(fresh.region == .us)
		#expect(fresh.preset == .longTurbo, "the fresh-US rule applies to the suggestion too")
		#expect(fresh.hasLoRaChanges)
		#expect(fresh.hasChosenRegion)
	}

	@Test func aRadioWithARegionKeepsIt() {
		let configured = model(region: .eu868)
		configured.applySuggestedRegion(.us, regionInfo: nil)
		#expect(configured.suggestedRegion == nil)
		#expect(configured.region == .eu868)
		#expect(!configured.hasLoRaChanges)
		let fresh = model()
		fresh.applySuggestedRegion(nil, regionInfo: nil)
		#expect(fresh.suggestedRegion == nil)
		#expect(!fresh.hasChosenRegion)
	}

	@Test func theSuggestionComesFromTheLocalesRegion() {
		#expect(RegionCodes.suggested(for: Locale(identifier: "en_US")) == .us)
		#expect(RegionCodes.suggested(for: Locale(identifier: "de_DE")) == .eu868)
		#expect(RegionCodes.suggested(for: Locale(identifier: "en_AU")) == .anz)
		#expect(RegionCodes.suggested(for: Locale(identifier: "en")) == nil)
		#expect(RegionCodes.suggested(forCountryCode: "ca") == .us)
		#expect(RegionCodes.suggested(forCountryCode: "BR") == .br902)
		#expect(RegionCodes.suggested(forCountryCode: "ZA") == .eu868)
		#expect(RegionCodes.suggested(forCountryCode: "AQ") == nil)
	}

	@Test func aFreshUSRadioMovesToLongTurbo() {
		let model = model()
		model.selectRegion(.us, regionInfo: nil)
		#expect(model.region == .us)
		#expect(model.preset == .longTurbo)
		#expect(model.draft.usePreset)
		#expect(model.hasLoRaChanges)
	}

	@Test func aPresetTheRegionForbidsFallsBackToItsDefault() {
		let model = model(region: .us, preset: .longTurbo)
		let narrow = RegionPresetInfo(presets: [.narrowFast, .narrowSlow], defaultPreset: .narrowFast, licensedOnly: false)
		model.selectRegion(.euN868, regionInfo: narrow)
		#expect(model.preset == .narrowFast)
	}

	@Test func aLegalPresetIsKeptWhenTheRegionChanges() {
		let model = model(region: .us, preset: .shortFast)
		model.selectRegion(.anz, regionInfo: nil)
		#expect(model.preset == .shortFast)
		let anz = RegionPresetInfo(presets: [.longFast, .shortFast], defaultPreset: .longFast, licensedOnly: false)
		model.selectRegion(.anz, regionInfo: anz)
		#expect(model.preset == .shortFast)
	}

	@Test func customModemSettingsSurviveARegionChange() {
		var lora = Config.LoRaConfig()
		lora.usePreset = false
		lora.region = .us
		lora.modemPreset = .longFast
		lora.bandwidth = 125
		let custom = RadioSetupModel(
			nodeNum: 1, deviceName: "Radio", hardwareName: nil, hardwareModelId: nil, firmwareVersion: nil,
			supports2_8: true, appliesWithoutReboot: true, isLicensed: false, longNameLimit: 24,
			loRaConfig: lora, longName: "", shortName: "")
		let anz = RegionPresetInfo(presets: [.longTurbo], defaultPreset: .longTurbo, licensedOnly: false)
		custom.selectRegion(.anz, regionInfo: anz)
		#expect(!custom.draft.usePreset, "only the region changed")
		#expect(custom.preset == .longFast, "no preset rule runs while the radio is on custom settings")
		#expect(custom.hasLoRaChanges)
		#expect(custom.presetSummary == "Custom")
		custom.selectPreset(.longTurbo)
		#expect(custom.draft.usePreset, "choosing a preset is the explicit switch")
	}

	@Test func oldFirmwareNeverChangesThePreset() {
		let model = model(supports2_8: false)
		model.selectRegion(.us, regionInfo: nil)
		#expect(model.preset == .longFast)
	}

	@Test func theRestartWarningFollowsTheFirmwareGate() {
		let restarting = model(appliesWithoutReboot: false)
		restarting.selectRegion(.us, regionInfo: nil)
		#expect(restarting.restartsOnLoRaSave)
		let live = model(appliesWithoutReboot: true)
		live.selectRegion(.us, regionInfo: nil)
		#expect(!live.restartsOnLoRaSave)
	}

	@Test func availablePresetsFollowTheSharedRule() {
		let model = model(region: .eu868, preset: .longTurbo)
		let presets = model.availablePresets(regionInfo: nil)
		#expect(presets == ModemPresets.available(forRegion: .eu868, current: .longTurbo, supports2_8: true, regionInfo: nil))
		#expect(presets.last == .longTurbo, "what the radio is on stays visible")
	}

	@Test func theUSWarningOnlyNamesNonTurboPresets() {
		#expect(model(region: .us, preset: .longFast).usBandwidthWarning != nil)
		#expect(model(region: .us, preset: .longTurbo).usBandwidthWarning == nil)
	}

	// MARK: Names

	@Test func namesAreTrimmedToTheRadiosLimits() {
		let model = model()
		model.setLongName(String(repeating: "a", count: 30))
		#expect(model.longName.utf8.count == 24)
		model.setShortName("ABCDE")
		#expect(model.shortName == "ABCD")
		model.setShortName("🙂🙂")
		#expect(model.shortName == "🙂")
		#expect(model.hasNameChanges)
	}

	@Test func theNameSaveNeedsBothNamesAndAConnectedRadio() {
		let model = model()
		#expect(model.canSaveName)
		model.setShortName("")
		#expect(!model.canSaveName)
		model.setShortName("AB")
		model.isAwaitingReconnect = true
		#expect(!model.canSaveName)
	}

	@Test func summariesReadBackWhatWasChosen() {
		let chosen = model(region: .us, preset: .longTurbo)
		#expect(chosen.presetSummary == ModemPresets.longTurbo.description)
		#expect(chosen.nameSummary == "Meshtastic 1234 (1234)")
		#expect(chosen.radioSummary == "T-Beam · Firmware 2.8.0")
		let unnamed = model(longName: "", shortName: "")
		#expect(unnamed.nameSummary == "Not set")
	}

	// MARK: Status and beacons

	@Test func theStatusIsTrimmedToItsByteLimitAndOnlyChangesOn28() {
		let current = model()
		current.setStatus(String(repeating: "é", count: 60))
		#expect(current.status.utf8.count <= RadioSetupModel.statusBytes)
		#expect(current.hasStatusChanges)
		#expect(current.statusSummary == current.status)
		let older = model(supports2_8: false)
		older.setStatus("On the trail")
		#expect(!older.hasStatusChanges)
	}

	@Test func theStoredBeaconConfigRoundTripsForAListenChange() {
		let context = ModelContext(sharedModelContainer)
		let stored = MeshBeaconConfigEntity()
		context.insert(stored)
		stored.flags = MeshBeaconFlags.broadcastEnabled
		stored.broadcastMessage = "Valley mesh"
		stored.broadcastOfferChannelName = ""
		stored.broadcastOfferChannelPSK = Data([1])
		stored.broadcastOfferRegion = 1
		stored.broadcastOfferPreset = 0
		stored.broadcastOfferFrequencySlot = 20
		stored.broadcastIntervalSecs = 7200
		let target = BroadcastTargetEntity(preset: 0, region: 1, channelIndex: 0, frequencySlot: 0)
		context.insert(target)
		stored.broadcastTargets = [target]

		var values = MeshBeaconConfigValues(entity: stored)
		values.flags = MeshBeaconFlags.setting(values.flags, MeshBeaconFlags.listenEnabled, to: true)
		let sent = MeshBeaconConfigValues(config: values.config)
		#expect(MeshBeaconFlags.has(sent.flags, MeshBeaconFlags.listenEnabled))
		#expect(MeshBeaconFlags.has(sent.flags, MeshBeaconFlags.broadcastEnabled))
		// The primary channel has no name; its key keeps the offer.
		#expect(sent.hasOfferChannel)
		#expect(sent.offerChannelPSK == Data([1]))
		#expect(sent.message == "Valley mesh")
		#expect(sent.offerFrequencySlot == 20)
		#expect(sent.intervalSecs == 7200)
		#expect(sent.targets == [MeshBeaconTargetValues(preset: 0, region: 1, channelIndex: 0, frequencySlot: 0)])
	}
}

@Suite("RadioSetupEntry")
struct RadioSetupEntryTests {

	/// Node 0x1234abcd with a US region and everything else as the firmware leaves it.
	private func entry(
		regionCode: Int? = RegionCodes.us.rawValue,
		usePreset: Bool? = true,
		modemPreset: ModemPresets? = .longFast,
		longName: String? = "Meshtastic abcd",
		shortName: String? = "abcd",
		status: String? = nil
	) -> RadioSetupEntry {
		RadioSetupEntry(
			nodeNum: 0x1234ABCD, regionCode: regionCode, usePreset: usePreset, modemPreset: modemPreset?.rawValue,
			longName: longName, shortName: shortName, status: status)
	}

	@Test func anUnsetRegionComesFirst() {
		#expect(entry(regionCode: RegionCodes.unset.rawValue) == .regionNotSet)
		#expect(entry(regionCode: RegionCodes.unset.rawValue, longName: "Base Camp") == .regionNotSet)
	}

	@Test func aRegionAloneStillOffersSetUp() {
		#expect(entry() == .setUp)
		#expect(entry(regionCode: nil, usePreset: nil, modemPreset: nil, longName: nil, shortName: nil) == .setUp, "nothing reported yet")
	}

	@Test func aChangedPresetMeansEdit() {
		#expect(entry(modemPreset: .longTurbo) == .edit)
		#expect(entry(usePreset: false) == .edit, "custom modem settings")
	}

	@Test func aChangedNameMeansEdit() {
		#expect(entry(longName: "Base Camp") == .edit)
		#expect(entry(shortName: "BC") == .edit)
		#expect(entry(longName: "Meshtastic 1234", shortName: "1234") == .edit, "another radio's default names")
	}

	@Test func theDefaultNamesMatchInEitherCase() {
		#expect(entry(longName: "Meshtastic ABCD", shortName: "ABCD") == .setUp)
	}

	@Test func aStatusMeansEdit() {
		#expect(entry(status: "On the trail") == .edit)
		#expect(entry(status: " \n") == .setUp)
	}

	@Test func theFirmwareHasAStatusFrom28() {
		#expect(!RadioSetupEntry.firmwareHasStatus("2.7.15"))
		#expect(RadioSetupEntry.firmwareHasStatus("2.8.0"))
		#expect(RadioSetupEntry.firmwareHasStatus("2.8.0.abc1234"), "a build hash doesn't change it")
		// A firmware built without git is stored without its last part.
		#expect(RadioSetupEntry.firmwareHasStatus("2.8"))
		#expect(!RadioSetupEntry.firmwareHasStatus("2.7"))
		#expect(RadioSetupEntry.firmwareHasStatus("2.9"))
		#expect(RadioSetupEntry.firmwareHasStatus(nil), "a version that isn't known counts")
		#expect(RadioSetupEntry.firmwareHasStatus(""), "a version that isn't known counts")
	}

	@Test func theConnectedRadioUsesTheLiveNodeThenTheStoredOne() {
		let us = RegionCodes.us.rawValue
		#expect(RadioSetupEntry.forConnectedRadio(regionCode: RegionCodes.unset.rawValue, live: .edit, stored: .edit) == .regionNotSet)
		#expect(RadioSetupEntry.forConnectedRadio(regionCode: us, live: .setUp, stored: .edit) == .setUp)
		#expect(RadioSetupEntry.forConnectedRadio(regionCode: nil, live: nil, stored: .edit) == .edit, "still connecting")
		#expect(RadioSetupEntry.forConnectedRadio(regionCode: us, live: nil, stored: nil) == .setUp, "a radio the app hasn't stored")
	}
}
