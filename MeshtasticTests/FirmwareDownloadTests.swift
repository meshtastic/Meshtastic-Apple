//
//  FirmwareDownloadTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/6/26.
//

import Foundation
import Testing
@testable import Meshtastic

@Suite("Firmware download retries")
struct FirmwareDownloadTests {

	private let url = URL(string: "https://example.com/firmware-2.8.0/firmware.zip")!

	private func response(_ status: Int) -> URLResponse {
		HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
	}

	private struct Outcome {
		let body: Int
		let status: Int?
		let tries: Int
		let waits: [Duration]
		let discarded: [Int]
	}

	/// Runs `withRetries` over `results`, one per try, recording the waits and discards.
	private func run(
		_ results: [Result<Int, URLError>],
		attempts: Int = FirmwareDownload.attempts
	) async throws -> Outcome {
		var tries = 0
		var waits: [Duration] = []
		var discarded: [Int] = []
		let (body, response) = try await FirmwareDownload.withRetries(
			url,
			attempts: attempts,
			discard: { discarded.append($0) },
			sleep: { waits.append($0) },
			fetch: {
				let result = results[tries]
				tries += 1
				let status = try result.get()
				return (tries, self.response(status))
			}
		)
		return Outcome(body: body, status: (response as? HTTPURLResponse)?.statusCode, tries: tries, waits: waits, discarded: discarded)
	}

	@Test func aSuccessIsReturnedOnTheFirstTry() async throws {
		let result = try await run([.success(200)])
		#expect(result.tries == 1)
		#expect(result.waits.isEmpty)
	}

	@Test func aDroppedConnectionIsTriedAgain() async throws {
		let result = try await run([.failure(URLError(.networkConnectionLost)), .failure(URLError(.timedOut)), .success(200)])
		#expect(result.tries == 3)
		#expect(result.status == 200)
		#expect(result.waits == [.seconds(2), .seconds(5)])
	}

	@Test func aServerErrorIsTriedAgainAndItsBodyDropped() async throws {
		let result = try await run([.success(503), .success(200)])
		#expect(result.tries == 2)
		#expect(result.body == 2)
		#expect(result.discarded == [1])
	}

	@Test func theLastServerErrorIsReturnedForTheCallerToReport() async throws {
		let result = try await run([.success(500), .success(502), .success(504)])
		#expect(result.tries == 3)
		#expect(result.status == 504)
		#expect(result.discarded == [1, 2])
	}

	@Test func theLastConnectionErrorIsThrown() async throws {
		await #expect(throws: URLError(.timedOut)) {
			_ = try await run([.failure(URLError(.timedOut)), .failure(URLError(.timedOut)), .failure(URLError(.timedOut))])
		}
	}

	@Test func aMissingFileIsNotTriedAgain() async throws {
		let result = try await run([.success(404)])
		#expect(result.tries == 1)
		#expect(result.status == 404)
	}

	@Test func otherErrorsAreNotTriedAgain() async throws {
		await #expect(throws: URLError(.badURL)) {
			_ = try await run([.failure(URLError(.badURL)), .success(200)])
		}
		await #expect(throws: URLError(.cancelled)) {
			_ = try await run([.failure(URLError(.cancelled)), .success(200)])
		}
	}

	@Test func stoppingDuringTheWaitIsCancellation() async throws {
		var tries = 0
		await #expect(throws: CancellationError.self) {
			_ = try await FirmwareDownload.withRetries(
				url,
				sleep: { _ in throw CancellationError() },
				fetch: { () async throws -> (Int, URLResponse) in
					tries += 1
					throw URLError(.timedOut)
				}
			)
		}
		#expect(tries == 1)
	}

	@Test func whichFailuresAreTemporary() {
		for status in [408, 429, 500, 503, 599] { #expect(FirmwareDownload.isTemporary(status: status)) }
		for status in [200, 304, 403, 404, 410] { #expect(!FirmwareDownload.isTemporary(status: status)) }
		#expect(FirmwareDownload.isTemporary(URLError(.notConnectedToInternet)))
		#expect(!FirmwareDownload.isTemporary(URLError(.userCancelledAuthentication)))
	}
}
