//
//  AppUpdateChecker.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/10/26.
//

import Foundation
import OSLog
import UIKit

/// The newest version of the app on the App Store, from Apple's public lookup.
struct AppStoreRelease: Codable, Equatable, Identifiable {
	let version: String
	let releaseNotes: String?
	let minimumOsVersion: String?
	let trackViewUrl: URL?

	var id: String { version }

	/// The App Store page the Update button opens.
	var storeURL: URL {
		trackViewUrl ?? URL(string: "https://apps.apple.com/app/id1586432531")!
	}
}

/// When a release is worth telling someone about.
enum AppUpdateRule {

	/// True when `release` is newer than `installed` and this device can run it.
	static func isUpdate(_ release: AppStoreRelease, installed: String, osVersion: String) -> Bool {
		guard compare(release.version, installed) == .orderedDescending else { return false }
		if let minimum = release.minimumOsVersion, compare(minimum, osVersion) == .orderedDescending {
			return false
		}
		return true
	}

	/// Compares dotted version numbers part by part, so 2.7.31 is newer than 2.7.4.
	/// A missing part counts as 0.
	static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
		let left = lhs.split(separator: ".").map { Int($0) ?? 0 }
		let right = rhs.split(separator: ".").map { Int($0) ?? 0 }
		for index in 0..<max(left.count, right.count) {
			let lhsPart = index < left.count ? left[index] : 0
			let rhsPart = index < right.count ? right[index] : 0
			if lhsPart != rhsPart { return lhsPart < rhsPart ? .orderedAscending : .orderedDescending }
		}
		return .orderedSame
	}

	/// True when it has been at least a day since the last lookup.
	static func isCheckDue(lastCheck: Date, now: Date) -> Bool {
		now.timeIntervalSince(lastCheck) >= 24 * 60 * 60
	}
}

/// Checks the App Store for a newer version of the app, at most once a day.
///
/// Only on iPhone and iPad: the lookup reports the iOS version, and the Mac and Vision Pro
/// releases can differ from it. Off in TestFlight and debug builds.
@MainActor
final class AppUpdateChecker: ObservableObject {
	static let shared = AppUpdateChecker()

	/// The newer release, while there is one this device can install.
	@Published private(set) var available: AppStoreRelease?

	private var isChecking = false

	private init() {
		available = Self.cachedUpdate()
	}

	/// Debug builds launched with `-simulate-app-update` look up the store as if version 0
	/// were installed, so the sheet (on every launch) and the Settings row can be seen.
	static var isSimulatingUpdate: Bool {
		#if DEBUG
		return CommandLine.arguments.contains("-simulate-app-update")
		#else
		return false
		#endif
	}

	static var isSupported: Bool {
		#if os(iOS) && !targetEnvironment(macCatalyst)
		if isSimulatingUpdate { return true }
		let info = ProcessInfo.processInfo
		return !info.isiOSAppOnMac && !Bundle.main.isTestFlight && !Bundle.main.isDebug
		#else
		return false
		#endif
	}

	static var installedVersion: String {
		if isSimulatingUpdate { return "0" }
		return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
	}

	static var osVersion: String {
		UIDevice.current.systemVersion
	}

	/// The release saved by the last lookup, while it is still an update.
	private static func cachedUpdate() -> AppStoreRelease? {
		guard isSupported,
			  let release = try? JSONDecoder().decode(AppStoreRelease.self, from: UserDefaults.appUpdateLatestRelease),
			  AppUpdateRule.isUpdate(release, installed: installedVersion, osVersion: osVersion) else { return nil }
		return release
	}

	/// Looks the app up when a day has passed since the last lookup.
	func checkIfDue(now: Date = .now) async {
		guard Self.isSupported, !isChecking,
			  Self.isSimulatingUpdate || AppUpdateRule.isCheckDue(lastCheck: UserDefaults.appUpdateLastCheck, now: now) else { return }
		isChecking = true
		defer { isChecking = false }
		// Count failed lookups too, so a bad connection doesn't retry on every foreground.
		// The cached release stays as it was when a lookup fails.
		UserDefaults.appUpdateLastCheck = now
		do {
			guard let release = try await Self.lookup() else { return }
			UserDefaults.appUpdateLatestRelease = (try? JSONEncoder().encode(release)) ?? Data()
			available = AppUpdateRule.isUpdate(release, installed: Self.installedVersion, osVersion: Self.osVersion) ? release : nil
			Logger.services.info("App Store has version \(release.version, privacy: .public), installed \(Self.installedVersion, privacy: .public)")
		} catch {
			Logger.services.info("App Store version lookup failed: \(error.localizedDescription, privacy: .public)")
		}
	}

	/// Looks the app up in this device's storefront, then the US one when the app isn't
	/// listed there.
	private static func lookup() async throws -> AppStoreRelease? {
		let region = Locale.current.region?.identifier.lowercased()
		if let region, let release = try await lookup(country: region) { return release }
		return try await lookup(country: nil)
	}

	private static func lookup(country: String?) async throws -> AppStoreRelease? {
		guard let bundleId = Bundle.main.bundleIdentifier,
			  var components = URLComponents(string: "https://itunes.apple.com/lookup") else { return nil }
		components.queryItems = [URLQueryItem(name: "bundleId", value: bundleId)]
		if let country { components.queryItems?.append(URLQueryItem(name: "country", value: country)) }
		guard let url = components.url else { return nil }
		var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
		request.httpMethod = "GET"
		let (data, _) = try await URLSession.shared.data(for: request)
		return try JSONDecoder().decode(LookupResponse.self, from: data).results.first
	}

	private struct LookupResponse: Decodable {
		let results: [AppStoreRelease]
	}
}
