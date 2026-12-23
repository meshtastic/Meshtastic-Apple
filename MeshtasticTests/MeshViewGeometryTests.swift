//
//  MeshViewGeometryTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/22/26.
//

import CoreGraphics
import CoreMotion
import Foundation
import Testing
import UIKit
@testable import Meshtastic

@Suite("Mesh view geometry")
struct MeshViewGeometryTests {

	/// A phone held upright facing `bearing`, level.
	private func pose(facing bearing: Double) -> CameraPose {
		let forward = MeshViewGeometry.direction(bearingDeg: bearing, elevationDeg: 0)
		let right = MeshViewGeometry.direction(bearingDeg: bearing + 90, elevationDeg: 0)
		return CameraPose(right: right, up: Vec3(x: 0, y: 0, z: 1), forward: forward)
	}

	private let screen = CGSize(width: 400, height: 800)

	@Test func signedTurnWrapsBothWays() {
		#expect(MeshViewGeometry.signedTurnDeg(from: 350, to: 10) == 20)
		#expect(MeshViewGeometry.signedTurnDeg(from: 10, to: 350) == -20)
		#expect(MeshViewGeometry.signedTurnDeg(from: 0, to: 180) == -180)
		#expect(MeshViewGeometry.signedTurnDeg(from: 90, to: 90) == 0)
	}

	@Test func straightAheadProjectsToCenter() throws {
		let p = try #require(MeshViewGeometry.project(
			MeshViewGeometry.direction(bearingDeg: 205, elevationDeg: 0),
			pose: pose(facing: 205), focalPx: 500, size: screen
		))
		#expect(abs(p.x - 200) < 1e-6)
		#expect(abs(p.y - 400) < 1e-6)
	}

	@Test func rightAndAboveLandRightAndUp() throws {
		let p = try #require(MeshViewGeometry.project(
			MeshViewGeometry.direction(bearingDeg: 10, elevationDeg: 5),
			pose: pose(facing: 0), focalPx: 500, size: screen
		))
		#expect(p.x > 200)
		#expect(p.y < 400)
	}

	@Test func behindTheCameraDoesNotProject() {
		let p = MeshViewGeometry.project(
			MeshViewGeometry.direction(bearingDeg: 180, elevationDeg: 0),
			pose: pose(facing: 0), focalPx: 500, size: screen
		)
		#expect(p == nil)
	}

	@Test func azimuthAndPitchOfALevelPose() {
		#expect(abs(pose(facing: 123).azimuthDeg - 123) < 1e-9)
		#expect(abs(pose(facing: 123).pitchDeg) < 1e-9)
	}

	@Test func curveLowersAFarTarget() {
		// 27 km out at the same height, the earth's curve puts it a little below the horizon.
		let e = MeshViewGeometry.elevationDeg(distanceM: 27_000, riseM: 0)
		#expect(e < 0 && e > -0.2)
		// 1,120 m below at 27 km is about 2.4° down.
		let below = MeshViewGeometry.elevationDeg(distanceM: 27_000, riseM: -1_120)
		#expect(abs(below + 2.44) < 0.05)
	}

	@Test func insidePrecisionHasNoDirection() {
		#expect(MeshViewGeometry.precisionHalfAngleDeg(radiusM: 500, distanceM: 400) == nil)
		#expect(MeshViewGeometry.precisionHalfAngleDeg(radiusM: 100, distanceM: 100_000) != nil)
	}

	@Test func focalLengthFillsAPortraitScreen() {
		// A 1920x1080 picture with a 70° field across its long side, filled onto a portrait screen:
		// the long side runs up the screen, so the focal length scales from the screen's height.
		let size = CGSize(width: 393, height: 852)
		let focal = MeshViewGeometry.focalPx(fieldOfViewDeg: 70, pictureLong: 1920, pictureShort: 1080, size: size)
		let expected = (852.0 / 1920) * 960 / tan(35 * Double.pi / 180)
		#expect(abs(focal - expected) < 1e-6)
	}

	@Test func finderHintTurnsTowardTheTarget() {
		let hint = FinderHint(bearingDeg: 30, elevationDeg: 0, precisionHalfAngleDeg: nil, pose: pose(facing: 0))
		#expect(hint == .turn(degrees: 30, right: true))
		let left = FinderHint(bearingDeg: 340, elevationDeg: 0, precisionHalfAngleDeg: nil, pose: pose(facing: 0))
		#expect(left == .turn(degrees: 20, right: false))
	}

	@Test func finderHintTiltsThenLocks() {
		#expect(FinderHint(bearingDeg: 2, elevationDeg: -20, precisionHalfAngleDeg: nil, pose: pose(facing: 0)) == .tilt(degrees: 20, up: false))
		#expect(FinderHint(bearingDeg: 2, elevationDeg: 1, precisionHalfAngleDeg: nil, pose: pose(facing: 0)) == .onTarget)
		// A wide position spread widens what counts as on target.
		#expect(FinderHint(bearingDeg: 9, elevationDeg: 0, precisionHalfAngleDeg: 12, pose: pose(facing: 0)) == .onTarget)
	}

	@Test func closerTurnOnlyOnTheSameSide() {
		#expect(FinderHint.turn(degrees: 20, right: true).isCloserTurn(than: .turn(degrees: 25, right: true)))
		#expect(!FinderHint.turn(degrees: 25, right: true).isCloserTurn(than: .turn(degrees: 20, right: true)))
		#expect(!FinderHint.turn(degrees: 20, right: true).isCloserTurn(than: .turn(degrees: 25, right: false)))
		#expect(!FinderHint.onTarget.isCloserTurn(than: .turn(degrees: 5, right: true)))
	}

	@Test func pinEdgePicksTheSideToTurnTo() {
		#expect(PinEdge.choose(projected: nil, width: 400, yawDeg: 90, pitchDeltaDeg: 0, previous: nil) == .right)
		#expect(PinEdge.choose(projected: nil, width: 400, yawDeg: -90, pitchDeltaDeg: 0, previous: nil) == .left)
		// Ahead but above the view pins to the top.
		#expect(PinEdge.choose(projected: CGPoint(x: 200, y: -50), width: 400, yawDeg: 2, pitchDeltaDeg: 40, previous: nil) == .top)
		// Nearly straight behind keeps the side it was on rather than flipping.
		#expect(PinEdge.choose(projected: nil, width: 400, yawDeg: -175, pitchDeltaDeg: 0, previous: .right) == .right)
	}

	#if os(iOS) && !targetEnvironment(macCatalyst)
	@Test func uprightPhoneFacingNorthFromAttitude() {
		// Upright in portrait facing north: the phone's x (screen right) is east, which is minus
		// west; its y (screen up) is up; its z (out of the screen, toward the user) is south.
		var m = CMRotationMatrix()
		m.m11 = 0; m.m12 = -1; m.m13 = 0
		m.m21 = 0; m.m22 = 0; m.m23 = 1
		m.m31 = -1; m.m32 = 0; m.m33 = 0
		let p = MeshViewSensors.pose(rotation: m, orientation: .portrait)
		#expect(abs(p.azimuthDeg) < 1e-9 || abs(p.azimuthDeg - 360) < 1e-9)
		#expect(abs(p.pitchDeg) < 1e-9)
		#expect(p.right == Vec3(x: 1, y: 0, z: 0))
		// Turned to landscape with the top to the left, the screen's up is the phone's x.
		let landscape = MeshViewSensors.pose(rotation: m, orientation: .landscapeRight)
		#expect(landscape.up == Vec3(x: 1, y: 0, z: 0))
	}
	#endif

	@Test func precisionHalfAngleTouchesTheCircle() {
		// A 100 m circle 200 m away spans 30° each side of its center.
		let half = MeshViewGeometry.precisionHalfAngleDeg(radiusM: 100, distanceM: 200)
		#expect(half.map { abs($0 - 30) < 1e-9 } == true)
	}
}

@Suite("Mesh view target")
struct MeshViewTargetTests {

	private let phone = MeshViewPhoneFix(latitude: 49.38, longitude: -123.08, altitudeM: 1_200, horizontalAccuracyM: 5, verticalAccuracyM: 3)

	@Test func distanceBearingAndRise() {
		// About 27 km south-southwest and 1,120 m lower.
		let node = MeshViewNodeFix(latitude: 49.16, longitude: -123.21, altitudeM: 80, radiusM: 0, time: Date(timeIntervalSinceNow: -7_200))
		let target = MeshViewTarget(phone: phone, node: node)
		#expect(abs(target.distanceM - 26_600) < 1_000)
		#expect(target.bearingDeg > 195 && target.bearingDeg < 215)
		#expect(target.riseM.map { abs($0 + 1_120) < 1 } == true)
		#expect(target.elevationKnown)
		#expect(target.hasDirection)
		#expect(target.positionAge.map { abs($0 - 7_200) < 5 } == true)
		#if os(iOS) && !targetEnvironment(macCatalyst)
		#expect(MeshViewText.age(target.positionAge) != nil)
		#endif
	}

	@Test func smallRiseIsHidden() {
		let node = MeshViewNodeFix(latitude: 49.39, longitude: -123.08, altitudeM: 1_210, radiusM: 0, time: nil)
		let target = MeshViewTarget(phone: phone, node: node)
		#expect(target.riseM == nil)
		#expect(target.elevationKnown)
	}

	@Test func missingAltitudeIsUnknown() {
		let node = MeshViewNodeFix(latitude: 49.39, longitude: -123.08, altitudeM: nil, radiusM: 0, time: nil)
		let target = MeshViewTarget(phone: phone, node: node)
		#expect(!target.elevationKnown)
		#expect(target.riseM == nil)
	}

	@Test func insideReducedPrecisionHasNoDirection() {
		// A node sent at about 1.5 km precision, 300 m away.
		let node = MeshViewNodeFix(latitude: 49.3827, longitude: -123.08, altitudeM: nil, radiusM: 1_459, time: nil)
		#expect(!MeshViewTarget(phone: phone, node: node).hasDirection)
	}

	#if os(iOS) && !targetEnvironment(macCatalyst)
	@Test func freshPositionHasNoAge() {
		#expect(MeshViewText.age(60) == nil)
		#expect(MeshViewText.age(nil) == nil)
	}
	#endif
}
