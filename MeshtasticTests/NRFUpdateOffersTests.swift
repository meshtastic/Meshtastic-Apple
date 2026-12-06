//
//  NRFUpdateOffersTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import Foundation
import Testing
@testable import Meshtastic

@Suite("nRF52 update offers")
struct NRFUpdateOffersTests {

	@Test("Only a bootloader known to be old is warned about before the update")
	func warnsBeforeStart() {
		#expect(NRFUpdateOffers.warnsBeforeStart(advice: .outdated))
		#expect(!NRFUpdateOffers.warnsBeforeStart(advice: .unknown))
		#expect(!NRFUpdateOffers.warnsBeforeStart(advice: nil))
	}

	@Test("Only No PIN pairing blocks a Bluetooth update; an unknown mode doesn't")
	func blocksNoPinPairing() {
		#expect(NRFUpdateOffers.blocksBluetoothUpdate(pairingMode: Int32(BluetoothModes.noPin.rawValue)))
		#expect(!NRFUpdateOffers.blocksBluetoothUpdate(pairingMode: Int32(BluetoothModes.randomPin.rawValue)))
		#expect(!NRFUpdateOffers.blocksBluetoothUpdate(pairingMode: Int32(BluetoothModes.fixedPin.rawValue)))
		#expect(!NRFUpdateOffers.blocksBluetoothUpdate(pairingMode: nil))
	}

	@Test("This device can run an nRF52 Bluetooth update (Apple Vision Pro can't)")
	func deviceCanRunBluetoothUpdate() {
		#expect(NRFUpdateOffers.deviceCanRunBluetoothUpdate)
	}

	@Test("USB is offered only after a failure before any firmware went across, when a .uf2 exists")
	func offersUSB() {
		#expect(NRFUpdateOffers.offersUSB(failedBeforeTransfer: true, hasUSBFirmware: true))
		#expect(!NRFUpdateOffers.offersUSB(failedBeforeTransfer: false, hasUSBFirmware: true))
		#expect(!NRFUpdateOffers.offersUSB(failedBeforeTransfer: true, hasUSBFirmware: false))
	}

	@Test("The .uf2 build of the same release is found for a Bluetooth update file")
	func findsSameReleaseUF2() throws {
		let hardware = DeviceHardwareEntity()
		hardware.platformioTarget = "tracker-t1000-e"
		hardware.architecture = "nrf52840"

		let current = Self.release("v2.7.26.54e0d8d", .stable)
		let older = Self.release("v2.7.25.104df5f", .stable)

		let zip = try FirmwareFile(firmware: current, hardware: hardware, type: .otaZip)
		let uf2 = try FirmwareFile(firmware: current, hardware: hardware, type: .uf2)
		let olderUF2 = try FirmwareFile(firmware: older, hardware: hardware, type: .uf2)

		let found = NRFUpdateOffers.usbFirmware(matching: zip, in: [olderUF2, zip, uf2])
		#expect(found?.localUrl == uf2.localUrl)
		#expect(NRFUpdateOffers.usbFirmware(matching: zip, in: [olderUF2, zip]) == nil)
	}

	private static func release(_ version: String, _ type: ReleaseType) -> FirmwareReleaseEntity {
		let release = FirmwareReleaseEntity()
		release.versionId = version
		release.releaseType = type.rawValue
		return release
	}
}
