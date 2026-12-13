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
/// it. The file goes out in chunks, each pushed to the drive before the next, so every
/// chunk but the last is known to have arrived. Only a failure on the last chunk or on
/// closing the file, with the drive then gone, counts as written. Anything earlier, a
/// drive that was gone before the write, or a drive that can't be checked, fails.
enum UF2DriveWrite {

	enum WriteError: LocalizedError, Equatable {
		case driveMissing
		case driveUnreadable

		var errorDescription: String? {
			switch self {
			case .driveMissing:
				return String(
					localized: "The radio's drive isn't connected anymore. Nothing was written. Put the radio in update mode and choose its drive again.",
					comment: "USB bootloader update or factory erase: the radio's drive went away before the file could be written"
				)
			case .driveUnreadable:
				return String(
					localized: "The radio's drive couldn't be read. Nothing was written. Choose its drive again.",
					comment: "USB bootloader update or factory erase: the radio's drive couldn't be read just before the file was written"
				)
			}
		}
	}

	enum DriveState: Equatable {
		case present
		case gone
		/// The drive couldn't be checked, so it may still be there.
		case unknown
	}

	static let chunkSize = 32 * 1024

	typealias FileWriter = (_ data: Data, _ url: URL, _ onLastChunk: () -> Void) throws -> Void

	static func write(
		_ data: Data,
		named fileName: String,
		to drive: URL,
		waitingUpTo timeout: Duration = .seconds(3),
		using writeFile: FileWriter = writeInChunks
	) async throws {
		try Task.checkCancellation()
		switch state(of: drive) {
		case .present: break
		case .gone: throw WriteError.driveMissing
		case .unknown: throw WriteError.driveUnreadable
		}
		var lastChunkStarted = false
		do {
			try writeFile(data, drive.appendingPathComponent(fileName)) { lastChunkStarted = true }
		} catch {
			// Only the end of the file can trip over the radio restarting. By then the file
			// may be on the radio, so the short wait runs even if the screen was closed.
			guard lastChunkStarted, await driveWentAway(drive, within: timeout) else { throw error }
			Logger.services.info("The drive went away at the end of writing \(fileName, privacy: .public); the radio took the file and restarted")
		}
	}

	/// Writes `data`, pushing each chunk to the drive before the next. `onLastChunk` runs
	/// just before the last chunk; from then until the file is closed the radio may restart.
	static func writeInChunks(_ data: Data, to url: URL, onLastChunk: () -> Void) throws {
		// Created in place: FileManager.createFile writes a temporary file and renames it,
		// which the bootloader's drive refuses (#3220).
		let descriptor = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
		guard descriptor >= 0 else {
			throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
		}
		let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
		var closed = false
		defer { if !closed { try? handle.close() } }
		var offset = 0
		if data.isEmpty { onLastChunk() }
		while offset < data.count {
			let end = min(offset + chunkSize, data.count)
			if end == data.count { onLastChunk() }
			try handle.write(contentsOf: data[offset..<end])
			try handle.synchronize()
			offset = end
		}
		closed = true
		try handle.close()
	}

	/// Whether the drive is gone, checked for a few seconds so an unmount that trails the
	/// failed write is still seen. Not cut short by cancellation: it is bounded, and stopping
	/// early would record a file the radio may have taken as not written.
	static func driveWentAway(_ drive: URL, within timeout: Duration = .seconds(3)) async -> Bool {
		let clock = ContinuousClock()
		let deadline = clock.now + timeout
		while true {
			if state(of: drive) == .gone { return true }
			if clock.now >= deadline { return false }
			// Task.sleep ends at once when cancelled, so pause with a timer that doesn't.
			await pause(milliseconds: 250)
		}
	}

	private static func pause(milliseconds: Int) async {
		await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
			DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(milliseconds)) {
				continuation.resume()
			}
		}
	}

	/// Present when the drive lists its INFO_UF2.TXT, gone when the drive or that file is
	/// missing, unknown when the drive can't be read for another reason.
	static func state(of drive: URL) -> DriveState {
		do {
			let names = try FileManager.default.contentsOfDirectory(atPath: drive.path)
			let hasInfo = names.contains { $0.caseInsensitiveCompare(OTAFIXBootloader.infoFileName) == .orderedSame }
			return hasInfo ? .present : .gone
		} catch {
			if isMissing(error) { return .gone }
			Logger.services.info("Couldn't check the drive: \(error.localizedDescription, privacy: .private)")
			return .unknown
		}
	}

	/// The drive's folder no longer exists, or the device behind it is gone.
	static func isMissing(_ error: Error) -> Bool {
		let missing: Set<Int32> = [ENOENT, ENXIO, ENODEV]
		var current: NSError? = error as NSError
		while let nsError = current {
			if nsError.domain == NSCocoaErrorDomain,
			   nsError.code == CocoaError.fileReadNoSuchFile.rawValue || nsError.code == CocoaError.fileNoSuchFile.rawValue {
				return true
			}
			if nsError.domain == NSPOSIXErrorDomain, missing.contains(Int32(nsError.code)) {
				return true
			}
			current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
		}
		return false
	}
}
