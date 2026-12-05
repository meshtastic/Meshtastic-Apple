//
//  UF2DriveWrite.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/5/26.
//

import Foundation
import OSLog

/// Writes a file onto a radio's UF2 bootloader drive.
///
/// The bootloader restarts as soon as it has the whole file, often before iOS has
/// finished closing it, so the write can report an error even though the radio took
/// it. A partial file never restarts the radio, so when the write fails and the drive
/// has gone away, the file is counted as written.
enum UF2DriveWrite {

	static func write(_ data: Data, named fileName: String, to drive: URL) async throws {
		do {
			try data.write(to: drive.appendingPathComponent(fileName))
		} catch {
			guard await driveWentAway(drive) else { throw error }
			Logger.services.info("The drive went away while writing \(fileName, privacy: .public); the radio took the file and restarted")
		}
	}

	/// Whether the drive is gone, checked for a few seconds so an unmount that
	/// trails the failed write is still seen.
	static func driveWentAway(_ drive: URL, within timeout: Duration = .seconds(3)) async -> Bool {
		let clock = ContinuousClock()
		let deadline = clock.now + timeout
		while true {
			if isGone(drive) { return true }
			if clock.now >= deadline || Task.isCancelled { return false }
			try? await Task.sleep(for: .milliseconds(250))
		}
	}

	static func isGone(_ drive: URL) -> Bool {
		guard (try? drive.checkResourceIsReachable()) == true,
			  let names = try? FileManager.default.contentsOfDirectory(atPath: drive.path) else {
			return true
		}
		return !names.contains { $0.caseInsensitiveCompare(OTAFIXBootloader.infoFileName) == .orderedSame }
	}
}
