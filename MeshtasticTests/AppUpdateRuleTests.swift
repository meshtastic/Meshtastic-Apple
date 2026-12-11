//
//  AppUpdateRuleTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/10/26.
//
import Foundation
import Testing
@testable import Meshtastic

/// When the app says a newer version is on the App Store (#3210).
@Suite("App update rule")
struct AppUpdateRuleTests {

	private func release(_ version: String, minimumOS: String? = "17.5") -> AppStoreRelease {
		AppStoreRelease(version: version, releaseNotes: nil, minimumOsVersion: minimumOS, trackViewUrl: nil)
	}

	@Test func comparesVersionsByNumberNotText() {
		#expect(AppUpdateRule.compare("2.7.31", "2.7.4") == .orderedDescending)
		#expect(AppUpdateRule.compare("2.7.4", "2.7.31") == .orderedAscending)
		#expect(AppUpdateRule.compare("2.8", "2.7.31") == .orderedDescending)
		#expect(AppUpdateRule.compare("2.7", "2.7.0") == .orderedSame)
	}

	@Test func onlyANewerVersionIsAnUpdate() {
		#expect(AppUpdateRule.isUpdate(release("2.7.31"), installed: "2.7.30", osVersion: "18.0"))
		#expect(!AppUpdateRule.isUpdate(release("2.7.30"), installed: "2.7.30", osVersion: "18.0"))
		// A TestFlight or local build can be ahead of the store.
		#expect(!AppUpdateRule.isUpdate(release("2.7.30"), installed: "2.7.31", osVersion: "18.0"))
	}

	@Test func aVersionTheDeviceCantRunIsNotOffered() {
		#expect(!AppUpdateRule.isUpdate(release("2.8.0", minimumOS: "18.0"), installed: "2.7.30", osVersion: "17.7.2"))
		#expect(AppUpdateRule.isUpdate(release("2.8.0", minimumOS: "18.0"), installed: "2.7.30", osVersion: "18.0"))
		#expect(AppUpdateRule.isUpdate(release("2.8.0", minimumOS: nil), installed: "2.7.30", osVersion: "17.0"))
	}

	@Test func looksUpAtMostOnceADay() {
		let now = Date(timeIntervalSince1970: 1_800_000_000)
		#expect(AppUpdateRule.isCheckDue(lastCheck: .distantPast, now: now))
		#expect(!AppUpdateRule.isCheckDue(lastCheck: now.addingTimeInterval(-23 * 3600), now: now))
		#expect(AppUpdateRule.isCheckDue(lastCheck: now.addingTimeInterval(-24 * 3600), now: now))
	}

	@Test func decodesTheLookupResult() throws {
		let json = """
		{"resultCount":1,"results":[{"kind":"software","version":"2.7.30","minimumOsVersion":"17.5",
		"trackViewUrl":"https://apps.apple.com/us/app/meshtastic/id1586432531?uo=4","releaseNotes":"New\\n- Labels"}]}
		"""
		struct Response: Decodable { let results: [AppStoreRelease] }
		let release = try #require(try JSONDecoder().decode(Response.self, from: Data(json.utf8)).results.first)
		#expect(release.version == "2.7.30")
		#expect(release.minimumOsVersion == "17.5")
		#expect(release.releaseNotes == "New\n- Labels")
		#expect(release.storeURL.absoluteString.contains("id1586432531"))
	}
}
