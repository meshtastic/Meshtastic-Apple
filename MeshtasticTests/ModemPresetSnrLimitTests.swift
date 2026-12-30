// MARK: ModemPresetSnrLimitTests
//
//  Locks down the per-preset SNR demodulation floors returned by
//  `ModemPresets.snrLimit()`, which feed `getLoRaSignalStrength()` / `getSnrColor()`.
//  Regression coverage for issue #2041: LongSlow is SF12 (~-20 dB floor), not the
//  SF7 -7.5 dB value it was previously (mis)assigned. See Android's corrected
//  ChannelOption.kt table (meshtastic/Meshtastic-Android#5446).
//

import Testing
import Foundation
@testable import Meshtastic

@Suite("ModemPresetSnrLimit")
struct ModemPresetSnrLimitTests {

	// MARK: The fix

	@Test("LongSlow uses the SF12 demodulation floor (-20 dB)")
	func longSlowSnrFloorIsSF12() {
		#expect(ModemPresets.longSlow.snrLimit() == -20)
	}

	// MARK: Table guard

	// Spreading factors from firmware's modemPresetToParams, limits from the Semtech datasheet; the same
	// table as Android's LoraSignalIndicatorTest.
	@Test("Every preset's SNR floor is its spreading factor's")
	func everyFloorMatchesItsSpreadingFactor() {
		let expected: [ModemPresets: Float] = [
			.shortTurbo: -7.5, .shortFast: -7.5, .narrowFast: -7.5, .tinyFast: -7.5, // SF7
			.shortSlow: -10, .narrowSlow: -10, .tinySlow: -10, // SF8
			.medFast: -12.5, .mediumTurbo: -12.5, .liteFast: -12.5, // SF9
			.medSlow: -15, .liteSlow: -15, // SF10
			.longFast: -17.5, .longModerate: -17.5, .longTurbo: -17.5, // SF11
			.longSlow: -20 // SF12
		]
		for preset in ModemPresets.allCases {
			#expect(preset.snrLimit() == expected[preset], "\(preset)")
		}
	}

	// MARK: Regression scenario from the issue

	@Test("A -15 dB SNR LongSlow link rates as Good, not Bad")
	func longSlowGoodLinkRatesGood() {
		// -15 dB SNR is 5 dB above the correct -20 dB LongSlow floor.
		// With the old -7.5 dB floor this was mis-rated .bad.
		#expect(getLoRaSignalStrength(snr: -15, rssi: 0, preset: .longSlow) == .good)
		#expect(getSnrColor(snr: -15, preset: .longSlow) == .green)
	}

	@Test("A LongSlow link at the floor is not rated Good")
	func longSlowAtFloorNotGood() {
		// At exactly the floor, snr is not strictly greater, so it should not be .good.
		#expect(getLoRaSignalStrength(snr: -20, rssi: 0, preset: .longSlow) != .good)
	}
}
