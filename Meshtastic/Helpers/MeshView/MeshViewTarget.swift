//
//  MeshViewTarget.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/22/26.
//

import CoreLocation
import Foundation

/// A node's last known fix, copied out of SwiftData so the view never holds a row that ingest may delete.
struct MeshViewNodeFix: Equatable {
	var latitude: Double
	var longitude: Double
	/// Meters above sea level, or nil when the node did not send one.
	var altitudeM: Double?
	/// How far the reported point may be from the node, from its position precision; 0 when precise.
	var radiusM: Double
	var time: Date?

	init(latitude: Double, longitude: Double, altitudeM: Double?, radiusM: Double, time: Date?) {
		self.latitude = latitude
		self.longitude = longitude
		self.altitudeM = altitudeM
		self.radiusM = radiusM
		self.time = time
	}

	init?(_ position: PositionEntity) {
		guard let coordinate = position.nodeCoordinate else { return nil }
		latitude = coordinate.latitude
		longitude = coordinate.longitude
		// The radio sends no altitude as 0, so a node truly at sea level reads as unknown. Better
		// that than placing every node without an altitude down at the sea.
		altitudeM = position.altitude == 0 ? nil : Double(position.altitude)
		radiusM = position.isPreciseLocation ? 0 : (PositionPrecision(rawValue: Int(position.precisionBits))?.precisionMeters ?? 0)
		time = position.time
	}
}

/// The phone's own fix, as the view uses it.
struct MeshViewPhoneFix: Equatable {
	var latitude: Double
	var longitude: Double
	/// Meters above sea level, or nil without a vertical fix.
	var altitudeM: Double?
	var horizontalAccuracyM: Double
	var verticalAccuracyM: Double?

	init(latitude: Double, longitude: Double, altitudeM: Double?, horizontalAccuracyM: Double, verticalAccuracyM: Double?) {
		self.latitude = latitude
		self.longitude = longitude
		self.altitudeM = altitudeM
		self.horizontalAccuracyM = horizontalAccuracyM
		self.verticalAccuracyM = verticalAccuracyM
	}

	init(_ location: CLLocation) {
		latitude = location.coordinate.latitude
		longitude = location.coordinate.longitude
		let hasVertical = location.verticalAccuracy > 0
		altitudeM = hasVertical ? location.altitude : nil
		horizontalAccuracyM = max(location.horizontalAccuracy, 0)
		verticalAccuracyM = hasVertical ? location.verticalAccuracy : nil
	}
}

/// Where the node lies from the phone.
struct MeshViewTarget: Equatable {
	var bearingDeg: Double
	var elevationDeg: Double
	var distanceM: Double
	/// Half the angle the node could lie within, from both fixes' accuracy; nil when the phone is
	/// inside that circle, so there is no direction to point.
	var precisionHalfAngleDeg: Double?
	/// The node's height above (positive) or below the phone, when both have an altitude and the
	/// difference is bigger than their uncertainty.
	var riseM: Double?
	var elevationKnown: Bool
	var positionAge: TimeInterval?

	/// Height differences smaller than this are not shown; they read as noise.
	static let minShownRiseM = 30.0

	/// False when the phone is within the node's uncertainty, so its direction means nothing.
	var hasDirection: Bool

	init(phone: MeshViewPhoneFix, node: MeshViewNodeFix, now: Date = .now) {
		let here = CLLocation(latitude: phone.latitude, longitude: phone.longitude)
		let there = CLLocation(latitude: node.latitude, longitude: node.longitude)
		let distance = here.distance(from: there)
		distanceM = distance
		bearingDeg = Self.bearingDeg(from: phone, to: node)
		// The two errors are independent, so they combine as a root sum of squares.
		let radius = hypot(node.radiusM, phone.horizontalAccuracyM)
		hasDirection = radius > 0 ? radius < distance : distance > 0
		precisionHalfAngleDeg = radius > 0 ? MeshViewGeometry.precisionHalfAngleDeg(radiusM: radius, distanceM: distance) : nil
		let rise: Double? = if let a = node.altitudeM, let b = phone.altitudeM { a - b } else { nil }
		elevationKnown = rise != nil
		elevationDeg = MeshViewGeometry.elevationDeg(distanceM: distance, riseM: rise)
		let vertical = phone.verticalAccuracyM ?? 0
		riseM = rise.flatMap { abs($0) > max(Self.minShownRiseM, vertical) ? $0 : nil }
		positionAge = node.time.map { max(0, now.timeIntervalSince($0)) }
	}

	/// The initial great-circle bearing from the phone to the node, 0..<360 from true north.
	static func bearingDeg(from a: MeshViewPhoneFix, to b: MeshViewNodeFix) -> Double {
		let lat1 = MeshViewGeometry.radians(a.latitude)
		let lat2 = MeshViewGeometry.radians(b.latitude)
		let dLon = MeshViewGeometry.radians(b.longitude - a.longitude)
		let y = sin(dLon) * cos(lat2)
		let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
		let deg = MeshViewGeometry.degrees(atan2(y, x))
		return (deg + 360).truncatingRemainder(dividingBy: 360)
	}
}
