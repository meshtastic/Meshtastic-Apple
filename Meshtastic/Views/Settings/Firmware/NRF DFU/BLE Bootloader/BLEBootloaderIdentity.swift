//
//  BLEBootloaderIdentity.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import Foundation

/// What an nRF52 bootloader says about itself in its Device Information service.
///
/// The Meshtastic and Adafruit bootloaders report their board in Model Number (0x2A24), and
/// their version and SoftDevice in Firmware Revision (0x2A26), such as "0.9.2-OTAFIX2.5 s140
/// 6.1.1". These are what the Bluetooth bootloader upgrade checks before writing anything.
struct BLEBootloaderIdentity: Equatable {
	let model: String?
	let firmwareRevision: String?

	init(model: String?, firmwareRevision: String?) {
		self.model = Self.clean(model)
		self.firmwareRevision = Self.clean(firmwareRevision)
	}

	/// The SoftDevice version: the token after "s140" in the firmware revision.
	var softDevice: String? {
		guard let tokens = firmwareRevision?.split(whereSeparator: \.isWhitespace) else { return nil }
		guard let index = tokens.firstIndex(where: { $0.caseInsensitiveCompare("s140") == .orderedSame }),
			  tokens.indices.contains(index + 1) else { return nil }
		return String(tokens[index + 1])
	}

	/// The bootloader version: the first token, up to any "-" suffix, as x.y.z.
	var version: BootloaderVersion? {
		guard let first = firmwareRevision?.split(whereSeparator: \.isWhitespace).first else { return nil }
		let plain = first.split(separator: "-", maxSplits: 1).first.map(String.init) ?? String(first)
		return BootloaderVersion(tag: plain)
	}

	/// Device Information strings can carry trailing NULs and padding.
	private static func clean(_ value: String?) -> String? {
		guard let value else { return nil }
		let trimmed = value
			.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
			.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed.isEmpty ? nil : trimmed
	}
}

/// Why a Bluetooth bootloader upgrade refused to write, before anything was written.
enum BLEBootloaderRefusal: Error, Equatable, LocalizedError {
	/// The bootloader didn't say what board it is.
	case modelUnknown(expected: String)
	/// The bootloader is for a different board, or a different SoftDevice, than the package.
	case mismatch(reported: String, expected: String)
	/// The package doesn't say how its SoftDevice and bootloader split, which a Legacy
	/// bootloader needs to place them.
	case packageSizesUnknown
	/// The package isn't a single SoftDevice + bootloader image.
	case packageNotBootloader
	/// The radio's bootloader speaks Secure DFU, and this package is for Legacy DFU bootloaders.
	case secureBootloader
	/// More than one bootloader answered and none is known to be this radio.
	case ambiguous
	/// After the bootloader write, the radio came back with the stock bootloader it had before.
	case notInstalled

	var errorDescription: String? {
		switch self {
		case .modelUnknown(let expected):
			return String(
				localized: "The bootloader didn't report its board, so the package for \(expected) wasn't written.",
				comment: "Bluetooth bootloader upgrade refused because the bootloader didn't say which board it is; the board the package is for"
			)
		case .mismatch(let reported, let expected):
			return String(
				localized: "The bootloader reports \(reported), but this package is for \(expected). Nothing was written.",
				comment: "Bluetooth bootloader upgrade refused because the bootloader is for another board or SoftDevice; what it reports, then what the package is for"
			)
		case .packageSizesUnknown, .packageNotBootloader:
			return String(
				localized: "The bootloader package couldn't be checked, so nothing was written.",
				comment: "Bluetooth bootloader upgrade refused because the downloaded package is not a usable bootloader package"
			)
		case .secureBootloader:
			return String(
				localized: "This radio's bootloader can't take this package over Bluetooth. Nothing was written. Turn the radio off and on, then update the bootloader over USB instead.",
				comment: "Bluetooth bootloader upgrade refused because the radio's bootloader uses Secure DFU"
			)
		case .ambiguous:
			return String(
				localized: "More than one radio nearby is waiting in its bootloader, and the app can't tell which is yours. Nothing was written. Move away from the others and try again.",
				comment: "Bluetooth bootloader upgrade stopped because several radios were in their bootloaders nearby"
			)
		case .notInstalled:
			return String(
				localized: "The radio came back with its old bootloader, so the new one didn't install.",
				comment: "Bluetooth bootloader upgrade failure: after the bootloader was sent, the radio still reports the bootloader it had before"
			)
		}
	}
}

enum BLEBootloaderCheck {
	/// Refuses unless the bootloader is the board and SoftDevice the package was built for. With
	/// `acceptingStock`, the stock bootloader that board ships with passes too: only before the
	/// write, since after it the radio has to report the package's own board. A bootloader for
	/// other hardware can only be undone with a debug probe, so a missing answer refuses too.
	static func verify(_ identity: BLEBootloaderIdentity, against package: BLEBootloaderPackage, acceptingStock: Bool = false) throws {
		guard let model = identity.model else {
			throw BLEBootloaderRefusal.modelUnknown(expected: package.bleModel)
		}
		let softDevice = identity.softDevice
		let models = acceptingStock ? package.acceptedModels : [package.bleModel]
		guard models.contains(model), softDevice == package.softDevice.rawValue else {
			throw BLEBootloaderRefusal.mismatch(
				reported: "\(model), SoftDevice \(softDevice ?? "?")",
				expected: "\(package.bleModel), SoftDevice \(package.softDevice.rawValue)"
			)
		}
	}

	/// Whether the bootloader is the stock one the package's board ships with, rather than the
	/// package's own build.
	static func isStock(_ identity: BLEBootloaderIdentity, for package: BLEBootloaderPackage) -> Bool {
		guard let model = identity.model, model != package.bleModel else { return false }
		return package.acceptedModels.contains(model) && identity.softDevice == package.softDevice.rawValue
	}

	/// Whether the bootloader already runs the package's release or a newer one. Only a
	/// bootloader that reports a version counts.
	static func isCurrent(_ identity: BLEBootloaderIdentity, for package: BLEBootloaderPackage) -> Bool {
		guard let installed = identity.version, let latest = BootloaderVersion(tag: package.version) else { return false }
		// A board's stock bootloader is another board's build, whatever its version.
		if let model = identity.model, model != package.bleModel { return false }
		return installed >= latest
	}

	/// Refuses a package that isn't one SoftDevice + bootloader image with a known split.
	/// NordicDFU reports a bootloader size of 1 when the package doesn't give the split, and a
	/// Legacy bootloader would place the images wrongly with that.
	static func verifyPackage(softDevice: UInt32, bootloader: UInt32, application: UInt32, parts: Int) throws {
		guard parts == 1, application == 0, softDevice > 0 else {
			throw BLEBootloaderRefusal.packageNotBootloader
		}
		guard bootloader > 1 else {
			throw BLEBootloaderRefusal.packageSizesUnknown
		}
	}
}

/// Which advertising bootloader is this radio's.
enum BLEBootloaderChoice: Equatable {
	case found(BLEBootloaderLink.Found)
	/// This radio's own identifier answered, but with Secure DFU.
	case secure(BLEBootloaderLink.Found)
	/// More than one unknown Legacy bootloader answered.
	case ambiguous
	case none

	/// A bootloader at one of the radio's own identifiers wins. Failing that, a single Legacy
	/// bootloader is taken, since the bootloader can come up at an identifier the app hasn't
	/// seen. Two or more and there is no way to tell, so none is taken. Other Secure DFU devices
	/// are ignored: plenty of Nordic devices advertise it. `bystanders` were already in their
	/// bootloaders before this radio was restarted, so they are never this radio's.
	static func choose(from candidates: [BLEBootloaderLink.Found], preferred: [UUID], bystanders: Set<UUID> = []) -> BLEBootloaderChoice {
		for identifier in preferred {
			if let mine = candidates.first(where: { $0.identifier == identifier }) {
				return mine.isSecure ? .secure(mine) : .found(mine)
			}
		}
		let legacy = candidates.filter { !$0.isSecure && !bystanders.contains($0.identifier) }
		switch legacy.count {
		case 0: return .none
		case 1: return .found(legacy[0])
		default: return .ambiguous
		}
	}
}
