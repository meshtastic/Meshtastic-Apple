//
//  TAKShortFastLoRaTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/2/26.
//
import Foundation
import Testing
import MeshtasticProtobufs
@testable import Meshtastic

@Suite("TAK ShortFast LoRa switch")
@MainActor
struct TAKShortFastLoRaTests {

	private func entity(preset: ModemPresets, channelNum: Int32) -> LoRaConfigEntity {
		let entity = LoRaConfigEntity()
		entity.usePreset = true
		entity.modemPreset = Int32(preset.rawValue)
		entity.regionCode = Int32(RegionCodes.us.rawValue)
		entity.channelNum = channelNum
		entity.overrideFrequency = 915.5
		entity.frequencyOffset = 0.02
		return entity
	}

	@Test func switchingToShortFastResetsTheSlotAndKeepsTheRest() {
		let config = TAKServerManager.shortFastLoRaConfig(preserving: entity(preset: .longFast, channelNum: 20))
		#expect(config.modemPreset == .shortFast)
		#expect(config.channelNum == 0)
		#expect(config.region == .us)
		#expect(config.overrideFrequency == 915.5)
		#expect(config.frequencyOffset == 0.02)
	}

	@Test func alreadyOnShortFastKeepsTheSlot() {
		let config = TAKServerManager.shortFastLoRaConfig(preserving: entity(preset: .shortFast, channelNum: 20))
		#expect(config.channelNum == 20)
	}
}
