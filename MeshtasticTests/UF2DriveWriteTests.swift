//
//  UF2DriveWriteTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/5/26.
//

import Foundation
import Testing
@testable import Meshtastic

@Suite("UF2DriveWrite")
struct UF2DriveWriteTests {

	private func makeDrive(withInfo: Bool = true) throws -> URL {
		let drive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
		if withInfo {
			try Data("UF2 Bootloader\nBoard-ID: Test\n".utf8).write(to: drive.appendingPathComponent("INFO_UF2.TXT"))
		}
		return drive
	}

	@Test func driveStates() throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		#expect(UF2DriveWrite.state(of: drive) == .present)
		#expect(UF2DriveWrite.state(of: drive.appendingPathComponent("missing")) == .gone)
		let empty = try makeDrive(withInfo: false)
		defer { try? FileManager.default.removeItem(at: empty) }
		#expect(UF2DriveWrite.state(of: empty) == .gone)
		// A drive that can't be read for another reason isn't taken as gone.
		#expect(UF2DriveWrite.state(of: drive.appendingPathComponent("INFO_UF2.TXT")) == .unknown)
	}

	@Test func onlyAMissingFolderOrDeviceCountsAsGone() {
		#expect(UF2DriveWrite.isMissing(CocoaError(.fileReadNoSuchFile)))
		#expect(UF2DriveWrite.isMissing(NSError(domain: NSPOSIXErrorDomain, code: Int(ENODEV))))
		let wrapped = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileReadUnknown.rawValue,
							  userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENXIO))])
		#expect(UF2DriveWrite.isMissing(wrapped))
		#expect(!UF2DriveWrite.isMissing(CocoaError(.fileReadNoPermission)))
		#expect(!UF2DriveWrite.isMissing(NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))))
	}

	@Test func writesTheFileInChunks() async throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		let data = Data((0..<(UF2DriveWrite.chunkSize * 2 + 100)).map { UInt8(truncatingIfNeeded: $0) })
		try await UF2DriveWrite.write(data, named: "update.uf2", to: drive)
		#expect(try Data(contentsOf: drive.appendingPathComponent("update.uf2")) == data)
	}

	@Test func theLastChunkIsMarkedOnceJustBeforeItIsWritten() throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		let url = drive.appendingPathComponent("update.uf2")
		let data = Data(count: UF2DriveWrite.chunkSize * 2 + 1)
		var marks = 0
		try UF2DriveWrite.writeInChunks(data, to: url) {
			marks += 1
			// Every chunk before the last is already on the drive.
			let written = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
			#expect(written == UF2DriveWrite.chunkSize * 2)
		}
		#expect(marks == 1)
	}

	@Test func aDriveGoneBeforeTheWriteFails() async throws {
		let drive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		await #expect(throws: UF2DriveWrite.WriteError.driveMissing) {
			try await UF2DriveWrite.write(Data([1]), named: "update.uf2", to: drive)
		}
	}

	@Test func aWriteThatFailsBeforeTheLastChunkFails() async throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		// A folder in the file's place makes the write fail before any data goes out.
		try FileManager.default.createDirectory(at: drive.appendingPathComponent("update.uf2"), withIntermediateDirectories: false)
		await #expect(throws: (any Error).self) {
			try await UF2DriveWrite.write(Data([1]), named: "update.uf2", to: drive)
		}
	}

	@Test func aStoppedWriteIsCancelledNotFailed() async throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		let task = Task {
			withUnsafeCurrentTask { $0?.cancel() }
			try await UF2DriveWrite.write(Data([1]), named: "update.uf2", to: drive)
		}
		await #expect(throws: CancellationError.self) { try await task.value }
		#expect(!FileManager.default.fileExists(atPath: drive.appendingPathComponent("update.uf2").path))
	}

	/// A writer that fails, removing the drive's INFO_UF2.TXT first when `driveGoes`, after
	/// reaching the last chunk when `atLastChunk`.
	private func failingWriter(drive: URL, atLastChunk: Bool, driveGoes: Bool) -> UF2DriveWrite.FileWriter {
		{ _, _, onLastChunk in
			if atLastChunk { onLastChunk() }
			if driveGoes { try FileManager.default.removeItem(at: drive.appendingPathComponent("INFO_UF2.TXT")) }
			throw CocoaError(.fileWriteUnknown)
		}
	}

	@Test func aFailureOnTheLastChunkWithTheDriveGoneCountsAsWritten() async throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		try await UF2DriveWrite.write(Data([1]), named: "update.uf2", to: drive, waitingUpTo: .milliseconds(500),
									  using: failingWriter(drive: drive, atLastChunk: true, driveGoes: true))
	}

	@Test func aFailureBeforeTheLastChunkFailsEvenIfTheDriveGoes() async throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		await #expect(throws: CocoaError.self) {
			try await UF2DriveWrite.write(Data([1]), named: "update.uf2", to: drive, waitingUpTo: .milliseconds(500),
										  using: failingWriter(drive: drive, atLastChunk: false, driveGoes: true))
		}
	}

	@Test func aFailureOnTheLastChunkWithTheDriveStillThereFails() async throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		await #expect(throws: CocoaError.self) {
			try await UF2DriveWrite.write(Data([1]), named: "update.uf2", to: drive, waitingUpTo: .milliseconds(500),
										  using: failingWriter(drive: drive, atLastChunk: true, driveGoes: false))
		}
	}

	@Test func closingTheScreenDuringTheWaitStillFinishesIt() async throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		let task = Task {
			try await UF2DriveWrite.write(Data([1]), named: "update.uf2", to: drive, waitingUpTo: .seconds(2)) { _, _, onLastChunk in
				onLastChunk()
				withUnsafeCurrentTask { $0?.cancel() }
				// The radio restarts and its drive goes away a moment later.
				DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
					try? FileManager.default.removeItem(at: drive.appendingPathComponent("INFO_UF2.TXT"))
				}
				throw CocoaError(.fileWriteUnknown)
			}
		}
		try await task.value
	}

	@Test func anUnreadableDriveIsNotCalledDisconnected() async throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		// A file where the drive's folder should be can't be listed, so its state is unknown.
		await #expect(throws: UF2DriveWrite.WriteError.driveUnreadable) {
			try await UF2DriveWrite.write(Data([1]), named: "update.uf2", to: drive.appendingPathComponent("INFO_UF2.TXT"))
		}
	}

	@Test func replacesAFileAlreadyOnTheDrive() throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		let url = drive.appendingPathComponent("update.uf2")
		try Data(count: UF2DriveWrite.chunkSize * 3).write(to: url)
		let data = Data([1, 2, 3])
		try UF2DriveWrite.writeInChunks(data, to: url) {}
		#expect(try Data(contentsOf: url) == data)
	}

	@Test func aFileThatCantBeCreatedSaysWhy() {
		let url = FileManager.default.temporaryDirectory
			.appendingPathComponent(UUID().uuidString)
			.appendingPathComponent("update.uf2")
		#expect(throws: POSIXError(.ENOENT)) {
			try UF2DriveWrite.writeInChunks(Data([1]), to: url) {}
		}
	}

	@Test func theReportedErrorClassNamesTheUnderlyingError() {
		let wrapped = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
							  userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
		#expect(FirmwareFlashAttempt.errorClass(of: wrapped) == "NSError NSCocoaErrorDomain 512 (NSPOSIXErrorDomain 1)")
		// An error with nothing underneath is reported as before.
		#expect(FirmwareFlashAttempt.errorClass(of: POSIXError(.ENOENT)).hasSuffix("NSPOSIXErrorDomain 2"))
	}
}
