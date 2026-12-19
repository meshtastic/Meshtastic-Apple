//
//  DatabaseResetGateTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/19/26.
//

import Foundation
import Testing

@testable import Meshtastic

@Suite("Database reset gate")
@MainActor
struct DatabaseResetGateTests {

	@Test("The gate is up when a raise returns and down after its lower")
	func raiseThenLower() async {
		let appState = AppState()
		await appState.raiseDatabaseResetGate()
		#expect(appState.isDatabaseResetting)
		appState.lowerDatabaseResetGate()
		#expect(!appState.isDatabaseResetting)
	}

	@Test("Two overlapping resets keep the gate up until both have let go")
	func overlappingHoldersShareTheGate() async {
		let appState = AppState()
		// The second starts while the first is still unmounting.
		async let first: Void = appState.raiseDatabaseResetGate()
		async let second: Void = appState.raiseDatabaseResetGate()
		_ = await (first, second)
		#expect(appState.isDatabaseResetting)

		appState.lowerDatabaseResetGate()
		#expect(appState.isDatabaseResetting, "one reset is still working on the store")
		appState.lowerDatabaseResetGate()
		#expect(!appState.isDatabaseResetting)
	}

	@Test("A reset that starts during the store upgrade does not lower the upgrade's gate")
	func resetDuringUpgradeLeavesGateUp() async {
		let appState = AppState()
		appState.holdDatabaseResetGateBeforeFirstFrame()
		await appState.raiseDatabaseResetGate()
		appState.lowerDatabaseResetGate()
		#expect(appState.isDatabaseResetting)
		appState.lowerDatabaseResetGate()
		#expect(!appState.isDatabaseResetting)
	}

	@Test("The gate can be raised again after it came down")
	func raiseAgain() async {
		let appState = AppState()
		await appState.raiseDatabaseResetGate()
		appState.lowerDatabaseResetGate()
		await appState.raiseDatabaseResetGate()
		#expect(appState.isDatabaseResetting)
		appState.lowerDatabaseResetGate()
		#expect(!appState.isDatabaseResetting)
	}
}
