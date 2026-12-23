//
//  MeshViewSensors.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/22/26.
//

#if os(iOS) && !targetEnvironment(macCatalyst)
import CoreLocation
import CoreMotion
import Foundation
import Observation
import OSLog
import UIKit

/// The phone's place and the direction its camera faces, for the AR mesh view.
///
/// The direction comes from Core Motion's attitude against true north and gravity, the heading
/// error from Core Location. The view has its own location manager at best accuracy, so the app's
/// shared one keeps its battery-saving settings.
@MainActor @Observable
final class MeshViewSensors: NSObject {

	enum Thermal { case normal, hot, critical }

	private(set) var pose: CameraPose?
	/// Core Location's estimate of the heading error, in degrees.
	private(set) var headingAccuracyDeg: Double?
	private(set) var phone: MeshViewPhoneFix?
	/// Nil until Core Location first reports it. Read from the delegate, never from the manager
	/// right after creating it: that read waits on the location service and can hang the app.
	private(set) var authorization: CLAuthorizationStatus?
	/// False on a device without a compass, where the view cannot know where it points.
	let hasCompass: Bool
	private(set) var thermal: Thermal = .normal

	@ObservationIgnored private let motion = CMMotionManager()
	@ObservationIgnored private let location = CLLocationManager()
	@ObservationIgnored private var orientation: UIInterfaceOrientation = .portrait
	@ObservationIgnored private var thermalObserver: NSObjectProtocol?
	@ObservationIgnored private var running = false
	#if DEBUG
	@ObservationIgnored private var checkedAxes = false
	#endif

	/// How old a phone fix may be when it arrives. Updates then come about every second while the
	/// view is open, so the stored fix stays fresh without its own expiry.
	nonisolated static let maxFixAge: TimeInterval = 15

	/// Pose updates a second, and on a hot phone.
	private static let rate = 30.0
	private static let hotRate = 15.0

	override init() {
		hasCompass = CMMotionManager.availableAttitudeReferenceFrames().contains(.xTrueNorthZVertical)
		super.init()
		location.delegate = self
		location.desiredAccuracy = kCLLocationAccuracyBest
		location.distanceFilter = kCLDistanceFilterNone
		location.headingFilter = kCLHeadingFilterNone
	}

	func start() {
		guard !running else { return }
		running = true
		thermal = Self.thermal(ProcessInfo.processInfo.thermalState)
		thermalObserver = NotificationCenter.default.addObserver(
			forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				guard let self else { return }
				self.thermal = Self.thermal(ProcessInfo.processInfo.thermalState)
				self.motion.deviceMotionUpdateInterval = 1 / (self.thermal == .normal ? Self.rate : Self.hotRate)
			}
		}
		startLocation()
		guard hasCompass else { return }
		motion.deviceMotionUpdateInterval = 1 / (thermal == .normal ? Self.rate : Self.hotRate)
		motion.startDeviceMotionUpdates(using: .xTrueNorthZVertical, to: .main) { [weak self] data, _ in
			MainActor.assumeIsolated {
				guard let self, let data else { return }
				self.update(with: data)
			}
		}
	}

	func stop() {
		running = false
		motion.stopDeviceMotionUpdates()
		location.stopUpdatingLocation()
		location.stopUpdatingHeading()
		if let thermalObserver {
			NotificationCenter.default.removeObserver(thermalObserver)
		}
		thermalObserver = nil
	}

	/// The screen's orientation, which decides which of the phone's axes are the screen's right and up.
	func setInterfaceOrientation(_ orientation: UIInterfaceOrientation) {
		guard orientation != .unknown else { return }
		self.orientation = orientation
		location.headingOrientation = switch orientation {
		case .portraitUpsideDown: .portraitUpsideDown
		case .landscapeLeft: .landscapeRight
		case .landscapeRight: .landscapeLeft
		default: .portrait
		}
	}

	private func startLocation() {
		guard let authorization else { return }
		if authorization == .notDetermined {
			location.requestWhenInUseAuthorization()
			return
		}
		guard authorization.allowsLocationUse else { return }
		location.startUpdatingLocation()
		if CLLocationManager.headingAvailable() {
			location.startUpdatingHeading()
		}
	}

	private func update(with data: CMDeviceMotion) {
		let m = data.attitude.rotationMatrix
		#if DEBUG
		if !checkedAxes {
			checkedAxes = true
			// The rows are the phone's axes in the reference frame, so gravity (straight down in
			// that frame) seen from the phone is minus the third column.
			let g = data.gravity
			let error = abs(g.x + m.m13) + abs(g.y + m.m23) + abs(g.z + m.m33)
			Logger.services.debug("📷 [MeshView] Attitude axes check, gravity error \(error, privacy: .public)")
		}
		#endif
		let newPose = Self.pose(rotation: m, orientation: orientation)
		if newPose.isFinite {
			pose = newPose
		}
	}

	/// The camera pose from Core Motion's attitude against true north (x north, y west, z up).
	/// Each row of the matrix is one of the phone's axes in that frame; the camera looks out
	/// along the phone's minus z.
	nonisolated static func pose(rotation m: CMRotationMatrix, orientation: UIInterfaceOrientation) -> CameraPose {
		// North, west, up to east, north, up.
		func enu(_ n: Double, _ w: Double, _ u: Double) -> Vec3 { Vec3(x: -w, y: n, z: u) }
		let x = enu(m.m11, m.m12, m.m13)
		let y = enu(m.m21, m.m22, m.m23)
		let z = enu(m.m31, m.m32, m.m33)
		let right: Vec3
		let up: Vec3
		switch orientation {
		case .portraitUpsideDown:
			right = -x
			up = -y
		case .landscapeRight:
			// Home side on the right: the phone's top points left.
			right = -y
			up = x
		case .landscapeLeft:
			right = y
			up = -x
		default:
			right = x
			up = y
		}
		return CameraPose(right: right, up: up, forward: -z)
	}

	private static func thermal(_ state: ProcessInfo.ThermalState) -> Thermal {
		switch state {
		case .critical: .critical
		case .serious: .hot
		default: .normal
		}
	}
}

extension MeshViewSensors: CLLocationManagerDelegate {

	nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
		let status = manager.authorizationStatus
		Task { @MainActor in
			self.authorization = status
			if self.running { self.startLocation() }
		}
	}

	nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
		// Core Location can hand back a cached fix first when updates start; wait for a fresh one.
		guard let last = locations.last(where: { $0.horizontalAccuracy >= 0 && abs($0.timestamp.timeIntervalSinceNow) < Self.maxFixAge }) else { return }
		let fix = MeshViewPhoneFix(last)
		Task { @MainActor in self.phone = fix }
	}

	nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
		let accuracy = newHeading.headingAccuracy
		Task { @MainActor in self.headingAccuracyDeg = accuracy >= 0 ? accuracy : nil }
	}

	nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
		Logger.services.warning("📷 [MeshView] Location failed: \(error.localizedDescription, privacy: .public)")
	}
}
#endif
