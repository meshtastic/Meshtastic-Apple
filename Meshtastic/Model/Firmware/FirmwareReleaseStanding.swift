//
//  FirmwareReleaseStanding.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/4/26.
//

import Foundation

/// Where the radio's firmware stands against the listed releases, for the Firmware Updates card.
///
/// The radio's stored version has no commit hash, so releases are matched on the version
/// number. A stable release always wins: a radio behind the latest stable is offered that,
/// whichever channel its own version came from.
enum FirmwareReleaseStanding: Equatable {
	/// Running the latest stable release.
	case latestStable
	/// Behind the latest stable release.
	case stableAvailable(version: String)
	/// Running the latest alpha, which is newer than the latest stable.
	case latestAlpha
	/// Running an alpha, with a newer alpha listed.
	case alphaAvailable(version: String)
	/// Running a nightly build.
	case nightly
	/// Newer than the latest stable and not in the list: an older alpha that dropped off it, or
	/// a build from somewhere else.
	case unlisted

	struct Release: Equatable {
		let versionId: String
		let type: ReleaseType
	}

	/// Nil when the radio's version or the release list isn't known yet.
	static func standing(current: String?, releases: [Release]) -> FirmwareReleaseStanding? {
		guard let current, !current.isEmpty, !releases.isEmpty else { return nil }
		let running = FirmwareUpdateNotificationPolicy.normalizedVersion(current)
		let latestStable = newest(.stable, in: releases)
		if let latestStable {
			if FirmwareUpdateNotificationPolicy.isUpdateAvailable(current: running, latestStable: latestStable) {
				return .stableAvailable(version: latestStable)
			}
			if latestStable == running { return .latestStable }
		}
		let types = Set(releases
			.filter { FirmwareUpdateNotificationPolicy.normalizedVersion($0.versionId) == running }
			.map(\.type))
		if types.contains(.stable) { return .latestStable }
		if types.contains(.alpha) {
			if let latestAlpha = newest(.alpha, in: releases),
			   FirmwareUpdateNotificationPolicy.isUpdateAvailable(current: running, latestStable: latestAlpha) {
				return .alphaAvailable(version: latestAlpha)
			}
			return .latestAlpha
		}
		if types.contains(.nightly) { return .nightly }
		return .unlisted
	}

	/// The highest version number of a release type.
	private static func newest(_ type: ReleaseType, in releases: [Release]) -> String? {
		releases
			.filter { $0.type == type }
			.map { FirmwareUpdateNotificationPolicy.normalizedVersion($0.versionId) }
			.max { $0.compare($1, options: .numeric) == .orderedAscending }
	}
}
