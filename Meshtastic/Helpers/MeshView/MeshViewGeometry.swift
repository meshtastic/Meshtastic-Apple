//
//  MeshViewGeometry.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/22/26.
//

import CoreGraphics
import Foundation

/// The math behind the AR mesh view: where a node lies from the phone, and where that direction
/// falls on the screen. Directions are east, north, up (ENU) unit vectors; angles are degrees from
/// true north. Kept in step with Android's mesh view so both apps place a node the same way.
enum MeshViewGeometry {

	/// The earth's radius scaled by 4/3, the usual allowance for radio and light bending over the horizon.
	static let effectiveEarthRadiusM = 6_371_000.0 * 4.0 / 3.0

	/// A target this close to straight behind the camera's plane is not drawn.
	static let minForwardComponent = 0.05

	/// Pointed steeper than this, the line of sight has no usable horizontal part.
	static let steepZ = 0.87

	static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
	static func degrees(_ radians: Double) -> Double { radians * 180 / .pi }

	/// The unit direction toward a bearing and elevation.
	static func direction(bearingDeg: Double, elevationDeg: Double) -> Vec3 {
		let b = radians(bearingDeg)
		let e = radians(elevationDeg)
		return Vec3(x: sin(b) * cos(e), y: cos(b) * cos(e), z: sin(e))
	}

	/// The angle above the horizon to a point `distanceM` away and `riseM` above the phone,
	/// lowered by the earth's curve.
	static func elevationDeg(distanceM: Double, riseM: Double?) -> Double {
		guard distanceM > 0 else { return 0 }
		let drop = distanceM * distanceM / (2 * effectiveEarthRadiusM)
		return degrees(atan2((riseM ?? 0) - drop, distanceM))
	}

	/// Half the angle a circle of `radiusM` covers at `distanceM` (from its center to the lines
	/// touching it), or nil when the phone is inside it and the direction means nothing.
	static func precisionHalfAngleDeg(radiusM: Double, distanceM: Double) -> Double? {
		guard radiusM < distanceM else { return nil }
		return degrees(asin(radiusM / distanceM))
	}

	/// Where `direction` lands on a `size` screen, or nil when it is behind the camera.
	static func project(_ direction: Vec3, pose: CameraPose, focalPx: Double, size: CGSize) -> CGPoint? {
		let z = direction.dot(pose.forward)
		guard z >= minForwardComponent else { return nil }
		let x = direction.dot(pose.right)
		let y = direction.dot(pose.up)
		return CGPoint(x: size.width / 2 + focalPx * x / z, y: size.height / 2 - focalPx * y / z)
	}

	/// The shortest turn from one bearing to another, -180..<180; positive is to the right.
	static func signedTurnDeg(from: Double, to: Double) -> Double {
		let d = (to - from).truncatingRemainder(dividingBy: 360)
		return ((d + 540).truncatingRemainder(dividingBy: 360)) - 180
	}

	/// The focal length in screen points of a camera picture shown aspect-filled on `size`.
	/// `fieldOfViewDeg` spans the picture's long side, which runs across a landscape screen and
	/// up a portrait one.
	static func focalPx(fieldOfViewDeg: Double, pictureLong: Double, pictureShort: Double, size: CGSize) -> Double {
		let portrait = size.height >= size.width
		let shownWidth = portrait ? pictureShort : pictureLong
		let shownHeight = portrait ? pictureLong : pictureShort
		let scale = max(size.width / shownWidth, size.height / shownHeight)
		return scale * (pictureLong / 2) / tan(radians(fieldOfViewDeg) / 2)
	}

	/// A stand-in until the camera reports its field of view: a typical 65° across the long side.
	static func fallbackFocalPx(size: CGSize) -> Double {
		max(size.width, size.height) / 2 / tan(radians(65) / 2)
	}
}

struct Vec3: Equatable {
	var x: Double
	var y: Double
	var z: Double

	func dot(_ o: Vec3) -> Double { x * o.x + y * o.y + z * o.z }
	static prefix func - (v: Vec3) -> Vec3 { Vec3(x: -v.x, y: -v.y, z: -v.z) }
	var isFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}

/// The screen's right and up edges and the camera's line of sight, in east, north, up.
struct CameraPose: Equatable {
	var right: Vec3
	var up: Vec3
	var forward: Vec3

	/// The true bearing the camera faces. Steeply down or up the line of sight has no usable
	/// horizontal part, so the screen's top edge stands in: it faces the same way tipped forward
	/// and the opposite way tipped back.
	var azimuthDeg: Double {
		let facing: Vec3
		if forward.z < -MeshViewGeometry.steepZ {
			facing = up
		} else if forward.z > MeshViewGeometry.steepZ {
			facing = -up
		} else {
			facing = forward
		}
		let deg = MeshViewGeometry.degrees(atan2(facing.x, facing.y))
		return (deg + 360).truncatingRemainder(dividingBy: 360)
	}

	/// How far above the horizon the camera points.
	var pitchDeg: Double {
		MeshViewGeometry.degrees(asin(min(max(forward.z, -1), 1)))
	}

	var isFinite: Bool { right.isFinite && up.isFinite && forward.isFinite }
}

/// The screen edge an out-of-view target is pinned to.
enum PinEdge {
	case left, right, top, bottom

	/// Yaw beyond which a target pins to a side rather than the top or bottom.
	static let sideYawDeg = 35.0
	/// How far a target must move back before it leaves the edge it is on, so it does not flicker.
	static let holdDeg = 12.0
	static let maxEdgeAngleDeg = 80.0

	/// The edge to pin a target to: the side the user would turn toward, or the top or bottom
	/// when it is ahead but above or below the view.
	static func choose(projected: CGPoint?, width: Double, yawDeg: Double, pitchDeltaDeg: Double, previous: PinEdge?) -> PinEdge {
		let wasSide = previous == .left || previous == .right
		let sideYaw = wasSide ? sideYawDeg - holdDeg : sideYawDeg + holdDeg
		let ahead = projected.map { (0...width).contains($0.x) } ?? false
		if ahead || abs(yawDeg) < sideYaw {
			return pitchDeltaDeg > 0 ? .top : .bottom
		}
		let nearBehind = abs(yawDeg) > 180 - holdDeg
		if wasSide, nearBehind, let previous {
			return previous
		}
		return yawDeg > 0 ? .right : .left
	}

	/// How far along its edge, from the middle, a pinned target sits.
	func offsetPx(yawDeg: Double, pitchDeltaDeg: Double, focalPx: Double) -> Double {
		let angle: Double
		switch self {
		case .top, .bottom: angle = yawDeg
		case .left, .right: angle = pitchDeltaDeg
		}
		let clamped = min(max(angle, -Self.maxEdgeAngleDeg), Self.maxEdgeAngleDeg)
		return tan(MeshViewGeometry.radians(clamped)) * focalPx
	}
}

/// What the user should do to bring the focused target to the middle of the view.
enum FinderHint: Equatable {
	case onTarget
	case turn(degrees: Int, right: Bool)
	case tilt(degrees: Int, up: Bool)

	/// Within this many degrees, or the target's own spread when wider, counts as on target.
	static let onTargetDeg = 5.0
	/// Hints move in steps this coarse, so the label does not change with every sample.
	static let stepDeg = 5

	init(bearingDeg: Double, elevationDeg: Double, precisionHalfAngleDeg: Double?, pose: CameraPose) {
		let yaw = MeshViewGeometry.signedTurnDeg(from: pose.azimuthDeg, to: bearingDeg)
		let pitch = elevationDeg - pose.pitchDeg
		let tolerance = max(Self.onTargetDeg, precisionHalfAngleDeg ?? 0)
		func step(_ deg: Double) -> Int {
			max(Int((abs(deg) / Double(Self.stepDeg)).rounded()), 1) * Self.stepDeg
		}
		if abs(yaw) > tolerance {
			self = .turn(degrees: step(yaw), right: yaw > 0)
		} else if abs(pitch) > Self.onTargetDeg {
			self = .tilt(degrees: step(pitch), up: pitch > 0)
		} else {
			self = .onTarget
		}
	}

	/// True when this is a turn a step closer than `other` on the same side.
	func isCloserTurn(than other: FinderHint?) -> Bool {
		guard case let .turn(degrees, right) = self, case let .turn(otherDegrees, otherRight)? = other else { return false }
		return right == otherRight && degrees < otherDegrees
	}
}
