//
//  FirmwareReleaseStandingTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/4/26.
//

import Foundation
import Testing
@testable import Meshtastic

@Suite("Firmware release standing")
struct FirmwareReleaseStandingTests {

	private let releases: [FirmwareReleaseStanding.Release] = [
		.init(versionId: "v2.7.25.104df5f", type: .stable),
		.init(versionId: "v2.7.26.54e0d8d", type: .stable),
		.init(versionId: "v2.8.2.d5f1619", type: .alpha),
		.init(versionId: "v2.8.3.65961e2", type: .alpha),
		.init(versionId: "v2.8.4.aaaaaaa", type: .nightly)
	]

	@Test("The latest stable is up to date, and an older one is offered the latest")
	func stable() {
		#expect(FirmwareReleaseStanding.standing(current: "2.7.26", releases: releases) == .latestStable)
		#expect(FirmwareReleaseStanding.standing(current: "2.7.25", releases: releases) == .stableAvailable(version: "2.7.26"))
		#expect(FirmwareReleaseStanding.standing(current: "2.6.11", releases: releases) == .stableAvailable(version: "2.7.26"))
	}

	@Test("An alpha is compared with the newest alpha, not with stable")
	func alpha() {
		#expect(FirmwareReleaseStanding.standing(current: "2.8.3", releases: releases) == .latestAlpha)
		#expect(FirmwareReleaseStanding.standing(current: "2.8.2", releases: releases) == .alphaAvailable(version: "2.8.3"))
	}

	@Test("A nightly build and a version that isn't listed are named as such")
	func nightlyAndUnlisted() {
		#expect(FirmwareReleaseStanding.standing(current: "2.8.4", releases: releases) == .nightly)
		#expect(FirmwareReleaseStanding.standing(current: "2.9.0", releases: releases) == .unlisted)
		#expect(FirmwareReleaseStanding.standing(current: "2.8.1", releases: releases) == .unlisted)
	}

	@Test("Nothing is said without a version or a release list")
	func unknown() {
		#expect(FirmwareReleaseStanding.standing(current: nil, releases: releases) == nil)
		#expect(FirmwareReleaseStanding.standing(current: "", releases: releases) == nil)
		#expect(FirmwareReleaseStanding.standing(current: "2.7.26", releases: []) == nil)
	}

	@Test("With no stable listed, an alpha still gets its own standing")
	func noStableListed() {
		let alphas = releases.filter { $0.type == .alpha }
		#expect(FirmwareReleaseStanding.standing(current: "2.8.3", releases: alphas) == .latestAlpha)
		#expect(FirmwareReleaseStanding.standing(current: "2.8.2", releases: alphas) == .alphaAvailable(version: "2.8.3"))
	}
}
