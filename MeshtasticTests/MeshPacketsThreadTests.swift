//
//  MeshPacketsThreadTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/22/26.
//

import Foundation
import SwiftData
import Testing
@testable import Meshtastic

/// Packet handling has to run off the main thread, or every packet, fetch and save competes
/// with the UI (#3252).
@Suite("MeshPackets thread")
@MainActor
struct MeshPacketsThreadTests {

	private func makeContainer() throws -> ModelContainer {
		let schema = Schema(versionedSchema: MeshtasticSchema.current)
		let config = ModelConfiguration("MeshPacketsThreadTests-\(UUID().uuidString)", schema: schema, isStoredInMemoryOnly: true, allowsSave: true)
		return try ModelContainer(for: schema, configurations: config)
	}

	@Test("Calls from the main actor run off the main thread")
	func callsFromMainRunOffMain() async throws {
		// Made and called on the main actor, the way AccessoryManager uses MeshPackets.shared.
		let mesh = MeshPackets(modelContainer: try makeContainer())
		#expect(await mesh.runsOnMainThread() == false)
	}
}
