//
//  NRFUpdateOffers.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import Foundation

/// What the nRF52 update screen offers besides the Bluetooth update itself.
enum NRFUpdateOffers {
	/// A radio whose Bluetooth pairing is No PIN restarts into its bootloader, but the phone
	/// can't get the update going on that connection, so the update isn't started. An unknown
	/// pairing mode doesn't block.
	static func blocksBluetoothUpdate(pairingMode: Int32?) -> Bool {
		pairingMode == Int32(BluetoothModes.noPin.rawValue)
	}

	/// Whether this device can run an nRF52 Bluetooth update at all. Apple Vision Pro only pairs
	/// with radios without a PIN, and an nRF52 radio connected that way restarts into its
	/// bootloader but the update never starts.
	static var deviceCanRunBluetoothUpdate: Bool {
		#if os(visionOS)
		false
		#else
		true
		#endif
	}

	/// Warn before the update starts only when the radio reports a bootloader older than 2.6.0.
	/// An unknown bootloader is every radio on firmware before 2.8.3, and warning all of them
	/// before anything has gone wrong would be noise.
	static func warnsBeforeStart(advice: BootloaderAdvice?) -> Bool {
		advice == .outdated
	}

	/// Offer the USB update when the Bluetooth one failed before any firmware went across,
	/// which means the radio never stayed in update mode, and a `.uf2` build exists for it.
	static func offersUSB(failedBeforeTransfer: Bool, hasUSBFirmware: Bool) -> Bool {
		failedBeforeTransfer && hasUSBFirmware
	}

	/// The `.uf2` build of the same release as a Bluetooth update file.
	static func usbFirmware(matching file: FirmwareFile, in files: [FirmwareFile]) -> FirmwareFile? {
		files.first {
			$0.firmwareType == .uf2 && $0.versionId == file.versionId && $0.releaseType == file.releaseType
		}
	}
}
