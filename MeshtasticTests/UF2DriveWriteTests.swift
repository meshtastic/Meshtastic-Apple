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

	@Test func driveWithInfoFileIsPresent() throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		#expect(!UF2DriveWrite.isGone(drive))
	}

	@Test func missingDriveOrInfoFileIsGone() throws {
		let drive = try makeDrive(withInfo: false)
		defer { try? FileManager.default.removeItem(at: drive) }
		#expect(UF2DriveWrite.isGone(drive))
		#expect(UF2DriveWrite.isGone(drive.appendingPathComponent("missing")))
	}

	@Test func writesTheFile() async throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		try await UF2DriveWrite.write(Data([1, 2, 3]), named: "update.uf2", to: drive)
		#expect(try Data(contentsOf: drive.appendingPathComponent("update.uf2")) == Data([1, 2, 3]))
	}

	@Test func failedWriteToADriveThatWentAwayCountsAsWritten() async throws {
		let drive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try await UF2DriveWrite.write(Data([1]), named: "update.uf2", to: drive)
	}

	@Test func failedWriteWhileTheDriveIsStillThereThrows() async throws {
		let drive = try makeDrive()
		defer { try? FileManager.default.removeItem(at: drive) }
		// A folder in the file's place makes the write fail with the drive still mounted.
		try FileManager.default.createDirectory(at: drive.appendingPathComponent("update.uf2"), withIntermediateDirectories: false)
		await #expect(throws: (any Error).self) {
			try await UF2DriveWrite.write(Data([1]), named: "update.uf2", to: drive)
		}
	}
}
