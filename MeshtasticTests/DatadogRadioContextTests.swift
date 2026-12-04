//
//  DatadogRadioContextTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import MeshtasticProtobufs
import Testing
@testable import Meshtastic

@Suite("Datadog radio context")
struct DatadogRadioContextTests {

	@Test("Hardware models are named as the Android app names them")
	func hardwareNames() {
		#expect(HardwareModel.heltecV3.datadogName == "heltec-v3")
		#expect(HardwareModel.trackerT1000E.datadogName == "tracker-t1000-e")
		#expect(HardwareModel.tloraV211P6.datadogName == "tlora-v2-1-1p6")
		#expect(HardwareModel.seeedWioTrackerL1Eink.datadogName == "seeed-wio-tracker-l1-eink")
		#expect(HardwareModel.privateHw.datadogName == "private-hw")
		#expect(HardwareModel.unset.datadogName == nil)
	}

	@Test("The keys are the Android app's keys")
	func keys() {
		#expect(RadioContextKey.hardwareModel.rawValue == "device_hardware")
		#expect(RadioContextKey.firmwareVersion.rawValue == "firmware_version")
	}
}
