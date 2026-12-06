//
//  FirmwareDownload.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/6/26.
//

import Foundation
import OSLog

/// Downloads for firmware updates, tried again after a temporary failure.
///
/// A firmware or bootloader download that drops on a weak connection used to fail the update.
/// A timeout, a lost or unavailable connection, a DNS failure, or an HTTP 408, 429 or 5xx is
/// now tried again, up to `attempts` tries in all. Anything else, a 404 included, is returned
/// or thrown on the first try, and so is cancellation. The caller still checks the status code.
enum FirmwareDownload {

	static let attempts = 3
	/// Wait before each retry: the second try after 2 seconds, the third after 5.
	static let retryDelays: [Duration] = [.seconds(2), .seconds(5)]

	/// The body of `url`, held in memory.
	static func data(from url: URL, session: URLSession = .shared) async throws -> (Data, URLResponse) {
		try await withRetries(url) { try await session.data(from: url) }
	}

	/// The body of `url`, written to a temporary file the caller moves.
	static func download(from url: URL, session: URLSession = .shared) async throws -> (URL, URLResponse) {
		try await withRetries(url, discard: { try? FileManager.default.removeItem(at: $0) }) {
			try await session.download(from: url)
		}
	}

	/// Runs `fetch`, again after a temporary failure. `discard` drops a result that is retried.
	static func withRetries<Body>(
		_ url: URL,
		attempts: Int = attempts,
		delays: [Duration] = retryDelays,
		discard: (Body) -> Void = { _ in },
		sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
		fetch: () async throws -> (Body, URLResponse)
	) async throws -> (Body, URLResponse) {
		var attempt = 1
		while true {
			try Task.checkCancellation()
			let reason: String
			do {
				let (body, response) = try await fetch()
				let status = (response as? HTTPURLResponse)?.statusCode
				guard let status, isTemporary(status: status), attempt < attempts else { return (body, response) }
				discard(body)
				reason = "HTTP \(status)"
			} catch let error as URLError where isTemporary(error) && attempt < attempts {
				reason = error.code.rawValue.description
			}
			let delay = delays.isEmpty ? .zero : delays[min(attempt - 1, delays.count - 1)]
			Logger.services.info("Firmware download of \(url.lastPathComponent, privacy: .public) failed (\(reason, privacy: .public)), trying again in \(delay.components.seconds)s")
			try await sleep(delay)
			attempt += 1
		}
	}

	/// A failure a second try can get past.
	static func isTemporary(_ error: URLError) -> Bool {
		switch error.code {
		case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
			 .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
			 .callIsActive, .secureConnectionFailed, .resourceUnavailable, .backgroundSessionWasDisconnected:
			return true
		default:
			return false
		}
	}

	/// A response a second try can get past: a timeout, rate limit or server error.
	static func isTemporary(status: Int) -> Bool {
		status == 408 || status == 429 || (500...599).contains(status)
	}
}
