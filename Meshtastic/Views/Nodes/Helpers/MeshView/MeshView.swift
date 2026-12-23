//
//  MeshView.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/22/26.
//

#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import CoreMotion
import MapKit
import SwiftUI

extension MeshViewSensors {
	/// The mesh view needs a compass to know where the camera points.
	static var isSupported: Bool {
		CMMotionManager.availableAttitudeReferenceFrames().contains(.xTrueNorthZVertical)
	}
}

/// The AR mesh view: hold the phone up and see a node over the camera picture where it is, by
/// bearing and elevation, with a finder that turns you toward it.
struct MeshView: View {
	let node: NodeInfoEntity

	@Environment(\.dismiss) private var dismiss
	@Environment(\.scenePhase) private var scenePhase
	@AppStorage("meshViewCoachSeen") private var coachSeen = false
	@State private var sensors = MeshViewSensors()
	@State private var optics: MeshViewCameraOptics?
	@State private var cameraAvailable = true
	@State private var cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
	@State private var fix: MeshViewNodeFix?
	@State private var fixLoaded = false
	@State private var longName = ""
	@State private var shortName = ""
	@State private var sensorSilent = false
	@State private var topLimit: CGFloat = 0
	@State private var bottomLimit: CGFloat = 0

	private var color: Color { Color(UIColor(hex: UInt32(truncatingIfNeeded: node.num))) }
	private var showsCamera: Bool { cameraAuthorization == .authorized && sensors.thermal != .critical }

	var body: some View {
		GeometryReader { proxy in
			let size = proxy.size
			let focal = optics.map {
				MeshViewGeometry.focalPx(fieldOfViewDeg: $0.fieldOfViewDeg, pictureLong: $0.pictureLong, pictureShort: $0.pictureShort, size: size)
			} ?? MeshViewGeometry.fallbackFocalPx(size: size)
			let target = target
			ZStack {
				Color.black
				if showsCamera {
					MeshViewCameraPreview(
						onOptics: { optics = $0 },
						onAvailable: { cameraAvailable = $0 }
					)
				}
				MeshViewOverlay(sensors: sensors, target: target, color: color, focalPx: focal)
				if let target, target.hasDirection {
					MeshViewChip(
						sensors: sensors,
						target: target,
						shortName: shortName,
						longName: longName,
						color: color,
						focalPx: focal,
						size: size,
						topLimit: topLimit,
						bottomLimit: bottomLimit
					)
				}
			}
			.ignoresSafeArea()
			.overlay(alignment: .top) {
				VStack(alignment: .leading, spacing: 6) {
					MeshViewTopBar(sensors: sensors, onClose: { dismiss() })
					MeshViewCompassTape(sensors: sensors, target: target, color: color, focalPx: focal)
					MeshViewTopNotices(sensors: sensors, sensorSilent: sensorSilent)
				}
				.onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { topLimit = $0 }
			}
			.overlay(alignment: .bottom) {
				bottomPanel(target: target)
					.onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { bottomLimit = $0 }
			}
			.onChange(of: size) { updateOrientation() }
			// Turning between two orientations of the same size (landscape left and right) leaves
			// the size alone, so follow the device turning too, once the interface has turned.
			.onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
				Task { @MainActor in updateOrientation() }
			}
		}
		.background(Color.black)
		.overlay {
			if !coachSeen {
				MeshViewCoach { coachSeen = true }
			}
		}
		.background { MeshViewKeepAwake(sensors: sensors) }
		.background { MeshViewFinderHaptics(sensors: sensors, target: target) }
		.statusBarHidden()
		.persistentSystemOverlays(.hidden)
		.task {
			updateOrientation()
			if cameraAuthorization == .notDetermined {
				_ = await AVCaptureDevice.requestAccess(for: .video)
				cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
			}
			sensors.start()
		}
		.task {
			// The node's latest position, read on a cadence so a new fix moves it, and copied out
			// of SwiftData so nothing here holds a row that ingest may delete.
			while !Task.isCancelled {
				refreshFix()
				try? await Task.sleep(for: .seconds(2))
			}
		}
		.task {
			try? await Task.sleep(for: .seconds(2))
			sensorSilent = true
		}
		.onChange(of: scenePhase) { _, phase in
			// Camera access may have changed in Settings while the app was away.
			if phase == .active, cameraAuthorization != .notDetermined {
				cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
			}
		}
		.onDisappear { sensors.stop() }
	}

	private var target: MeshViewTarget? {
		guard let phone = sensors.phone, let fix else { return nil }
		return MeshViewTarget(phone: phone, node: fix)
	}

	private func refreshFix() {
		guard node.modelContext != nil, !node.isDeleted else { return }
		if longName.isEmpty {
			longName = node.user?.displayLongName ?? ""
			shortName = node.user?.shortName ?? ""
		}
		fix = node.latestPosition.flatMap(MeshViewNodeFix.init)
		fixLoaded = true
	}

	private func updateOrientation() {
		let scene = UIApplication.shared.connectedScenes
			.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive }
		if let orientation = scene?.effectiveGeometry.interfaceOrientation {
			sensors.setInterfaceOrientation(orientation)
		}
	}

	private func bottomPanel(target: MeshViewTarget?) -> some View {
		VStack(spacing: 6) {
			if let target {
				MeshViewLabel("Finding \(longName.isEmpty ? shortName : longName) · \(MeshViewText.distance(target.distanceM))")
				if target.hasDirection {
					MeshViewHintLabel(sensors: sensors, target: target)
				} else {
					MeshViewLabel("Nearby. You are within this node's position accuracy.")
				}
				if sensors.phone?.altitudeM == nil {
					MeshViewLabel("Elevation is approximate")
				}
			}
			if cameraAuthorization == .denied || cameraAuthorization == .restricted {
				MeshViewSettingsNotice(text: "Allow camera access to see nodes over the camera view.")
			} else if showsCamera && !cameraAvailable {
				MeshViewLabel("Camera unavailable. The view still works as a compass.")
			}
			if let authorization = sensors.authorization {
				if authorization == .denied || authorization == .restricted {
					MeshViewSettingsNotice(text: "The mesh view uses your location to place nodes around you.")
				} else if authorization.allowsLocationUse && sensors.phone == nil {
					MeshViewLabel("Waiting for a GPS fix to calculate distance and bearing.")
				}
			}
			if fixLoaded && fix == nil {
				MeshViewLabel("This node has no position.")
			}
		}
		.padding(8)
		.frame(maxWidth: .infinity)
	}
}

// MARK: - Text

enum MeshViewText {
	static func distance(_ meters: Double) -> String {
		let formatter = MKDistanceFormatter()
		formatter.unitStyle = .abbreviated
		return formatter.string(fromDistance: meters)
	}

	/// A height in the locale's units: meters, or feet where distances are in miles.
	static func height(_ meters: Double) -> String {
		let measurement = Measurement(value: meters, unit: UnitLength.meters)
		let shown = Locale.current.measurementSystem == .metric ? measurement : measurement.converted(to: .feet)
		return shown.formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
	}

	/// How old a position is, shown only once it is older than a quarter hour.
	static func age(_ seconds: TimeInterval?) -> String? {
		guard let seconds, seconds > 15 * 60 else { return nil }
		let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 86_400 ? [.days] : seconds >= 3_600 ? [.hours] : [.minutes]
		let span = Duration.seconds(seconds).formatted(.units(allowed: units, width: .narrow, maximumUnitCount: 1, fractionalPart: .hide(rounded: .down)))
		return String(localized: "\(span) ago")
	}

	/// Distance, then height difference and position age when known.
	static func details(_ target: MeshViewTarget) -> String {
		var parts = [distance(target.distanceM)]
		if !target.elevationKnown {
			parts.append(String(localized: "no altitude"))
		}
		if let rise = target.riseM {
			parts.append((rise > 0 ? "▲ " : "▼ ") + height(abs(rise)))
		}
		if let age = age(target.positionAge) {
			parts.append(age)
		}
		return parts.joined(separator: " · ")
	}

	/// The same, for VoiceOver.
	static func spokenDetails(_ target: MeshViewTarget) -> String {
		var parts = [distance(target.distanceM)]
		if let rise = target.riseM {
			let text = height(abs(rise))
			parts.append(rise > 0 ? String(localized: "\(text) above you") : String(localized: "\(text) below you"))
		}
		if let age = age(target.positionAge) {
			parts.append(age)
		}
		return parts.joined(separator: ", ")
	}
}

/// White text on a dark plate, readable over a bright sky.
struct MeshViewLabel: View {
	let text: Text

	init(_ key: LocalizedStringKey) { text = Text(key) }
	init(verbatim: String) { text = Text(verbatim: verbatim) }

	var body: some View {
		text
			.font(.footnote.weight(.medium))
			.foregroundStyle(.white)
			.padding(.horizontal, 8)
			.padding(.vertical, 3)
			.background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
	}
}

private struct MeshViewSettingsNotice: View {
	let text: LocalizedStringKey

	var body: some View {
		VStack(spacing: 8) {
			Text(text)
				.font(.callout)
				.foregroundStyle(.white)
				.multilineTextAlignment(.center)
			Button("Open Settings") {
				if let url = URL(string: UIApplication.openSettingsURLString) {
					UIApplication.shared.open(url)
				}
			}
			.buttonStyle(.borderedProminent)
		}
		.padding(12)
		.background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
	}
}

// MARK: - Top bar and compass tape

/// Sensor and heat warnings under the compass strip. Its own view because it reads the pose,
/// which changes many times a second.
private struct MeshViewTopNotices: View {
	let sensors: MeshViewSensors
	let sensorSilent: Bool

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			if !sensors.hasCompass {
				MeshViewLabel("This device does not have a compass. Heading is unavailable.")
			} else if sensorSilent && sensors.pose == nil {
				MeshViewLabel("Waiting for the orientation sensor")
			} else if (sensors.headingAccuracyDeg ?? 0) > 20 {
				MeshViewLabel("Low heading accuracy. Move the phone in a figure eight to calibrate.")
			}
			switch sensors.thermal {
			case .normal: EmptyView()
			case .hot: MeshViewLabel("Phone is hot. Updating less often.")
			case .critical: MeshViewLabel("Phone is too hot. Camera paused.")
			}
		}
		.padding(.horizontal, 8)
	}
}

private struct MeshViewTopBar: View {
	let sensors: MeshViewSensors
	let onClose: () -> Void

	var body: some View {
		HStack(spacing: 6) {
			Button(action: onClose) {
				Image(systemName: "xmark")
					.font(.title3.weight(.semibold))
					.foregroundStyle(.white)
					.frame(width: 44, height: 44)
					.background(.black.opacity(0.5), in: Circle())
			}
			.accessibilityLabel("Close")
			if let pose = sensors.pose {
				let heading = "\(Int(pose.azimuthDeg.rounded()) % 360)°"
				if let accuracy = sensors.headingAccuracyDeg {
					MeshViewLabel("Heading \(heading) ± \("\(Int(accuracy.rounded()))°")")
				} else {
					MeshViewLabel("Heading \(heading)")
				}
			}
			if let phone = sensors.phone {
				MeshViewLabel("You ± \(MeshViewText.distance(max(phone.horizontalAccuracyM, 1)))")
			}
			Spacer()
		}
		.padding(.horizontal, 8)
	}
}

/// A heading strip scaled to the camera, so its ticks sit over the directions they name, with the
/// node marked at its bearing even when it is out of view.
private struct MeshViewCompassTape: View {
	let sensors: MeshViewSensors
	let target: MeshViewTarget?
	let color: Color
	let focalPx: Double

	var body: some View {
		Canvas { context, size in
			guard let pose = sensors.pose else { return }
			let heading = pose.azimuthDeg
			let tapeHeight: CGFloat = 30
			context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: tapeHeight)), with: .color(.black.opacity(0.3)))
			let center = size.width / 2
			// The camera's projection, so a tick sits over its direction as the marker does.
			func x(_ offsetDeg: Double) -> Double { center + focalPx * tan(MeshViewGeometry.radians(offsetDeg)) }
			let halfSpan = MeshViewGeometry.degrees(atan(center / focalPx))
			let first = Int(((heading - halfSpan) / 5).rounded(.up)) * 5
			let last = Int(((heading + halfSpan) / 5).rounded(.down)) * 5
			if first <= last {
				for deg in stride(from: first, through: last, by: 5) {
					let x = x(Double(deg) - heading)
					let bearing = ((deg % 360) + 360) % 360
					let tick: CGFloat = bearing % 15 == 0 ? 9 : 5
					var line = Path()
					line.move(to: CGPoint(x: x, y: tapeHeight - tick))
					line.addLine(to: CGPoint(x: x, y: tapeHeight))
					context.stroke(line, with: .color(.white), lineWidth: 1)
					if let label = Self.label(bearing) {
						context.draw(
							Text(label).font(.caption2.weight(.semibold)).foregroundStyle(.white),
							at: CGPoint(x: x, y: 9)
						)
					}
				}
			}
			if let target, target.hasDirection {
				let offset = MeshViewGeometry.signedTurnDeg(from: heading, to: target.bearingDeg)
				if abs(offset) <= halfSpan {
					let x = x(offset)
					let r: CGFloat = 10
					context.fill(Path(ellipseIn: CGRect(x: x - r, y: tapeHeight - 2 * r, width: 2 * r, height: 2 * r)), with: .color(color))
				}
			}
			var caret = Path()
			caret.move(to: CGPoint(x: center, y: tapeHeight + 6))
			caret.addLine(to: CGPoint(x: center - 6, y: tapeHeight + 14))
			caret.addLine(to: CGPoint(x: center + 6, y: tapeHeight + 14))
			caret.closeSubpath()
			context.fill(caret, with: .color(.white))
		}
		.frame(height: 44)
		.accessibilityHidden(true)
	}

	private static func label(_ bearing: Int) -> String? {
		switch bearing {
		case 0: String(localized: "N", comment: "Compass north")
		case 90: String(localized: "E", comment: "Compass east")
		case 180: String(localized: "S", comment: "Compass south")
		case 270: String(localized: "W", comment: "Compass west")
		default: bearing % 30 == 0 ? "\(bearing)" : nil
		}
	}
}

// MARK: - Overlay

/// The horizon and the finder's reticle.
private struct MeshViewOverlay: View {
	let sensors: MeshViewSensors
	let target: MeshViewTarget?
	let color: Color
	let focalPx: Double

	var body: some View {
		Canvas { context, size in
			guard let pose = sensors.pose else { return }
			// The true horizon, a check that the overlay sits level with the world.
			var horizon = Path()
			var started = false
			for offset in stride(from: -90.0, through: 90.0, by: 5) {
				let direction = MeshViewGeometry.direction(bearingDeg: pose.azimuthDeg + offset, elevationDeg: 0)
				if let p = MeshViewGeometry.project(direction, pose: pose, focalPx: focalPx, size: size) {
					if started { horizon.addLine(to: p) } else { horizon.move(to: p) }
					started = true
				} else {
					started = false
				}
			}
			context.stroke(horizon, with: .color(.white.opacity(0.4)), lineWidth: 1)

			guard let target, target.hasDirection else { return }
			let locked = FinderHint(
				bearingDeg: target.bearingDeg,
				elevationDeg: target.elevationDeg,
				precisionHalfAngleDeg: target.precisionHalfAngleDeg,
				pose: pose
			) == .onTarget
			let c = CGPoint(x: size.width / 2, y: size.height / 2)
			let radius: CGFloat = 36
			let ring = Path(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
			if locked {
				context.fill(ring, with: .color(color.opacity(0.35)))
			}
			context.stroke(ring, with: .color(locked ? color : .white), lineWidth: 2)
			for (dx, dy) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
				var tick = Path()
				tick.move(to: CGPoint(x: c.x + dx * radius, y: c.y + dy * radius))
				tick.addLine(to: CGPoint(x: c.x + dx * (radius + 8), y: c.y + dy * (radius + 8)))
				context.stroke(tick, with: .color(.white), lineWidth: 2)
			}
			context.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(.white))
		}
		.allowsHitTesting(false)
		.accessibilityHidden(true)
	}
}

// MARK: - Node marker

/// The node's circle and details, standing on the point where it is, or pinned to the edge the
/// user would turn toward with an arrow when it is out of view.
private struct MeshViewChip: View {
	let sensors: MeshViewSensors
	let target: MeshViewTarget
	let shortName: String
	let longName: String
	let color: Color
	let focalPx: Double
	let size: CGSize
	let topLimit: CGFloat
	let bottomLimit: CGFloat

	/// The edge the node was last pinned to, kept between frames so it does not flicker.
	@State private var lastEdge = EdgeMemory()
	@State private var chipSize = CGSize(width: 80, height: 70)

	final class EdgeMemory { var edge: PinEdge? }

	private static let gutter: CGFloat = 28
	private static let anchorRadius: CGFloat = 4
	private static let arrowSize: CGFloat = 10

	var body: some View {
		if let pose = sensors.pose {
			let placement = place(pose: pose)
			ZStack(alignment: .topLeading) {
				Canvas { context, _ in
					if let anchor = placement.anchor {
						let r = Self.anchorRadius
						context.fill(Path(ellipseIn: CGRect(x: anchor.x - r - 1, y: anchor.y - r - 1, width: 2 * r + 2, height: 2 * r + 2)), with: .color(.white))
						context.fill(Path(ellipseIn: CGRect(x: anchor.x - r, y: anchor.y - r, width: 2 * r, height: 2 * r)), with: .color(color))
					}
					if let edge = placement.edge {
						context.fill(Self.arrow(edge: edge, rect: placement.rect), with: .color(.white))
					}
				}
				.allowsHitTesting(false)
				chip
					.onGeometryChange(for: CGSize.self) { $0.size } action: { chipSize = $0 }
					.offset(x: placement.rect.minX, y: placement.rect.minY)
					.opacity(placement.edge == nil ? 1 : 0.7)
			}
			.frame(width: size.width, height: size.height, alignment: .topLeading)
		}
	}

	private var chip: some View {
		VStack(spacing: 3) {
			CircleText(text: shortName, color: color, circleSize: 44)
				.overlay(Circle().stroke(.white, lineWidth: 2))
			MeshViewLabel(verbatim: MeshViewText.details(target))
		}
		.fixedSize()
		.opacity(Self.ageOpacity(target.positionAge))
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(accessibilityText)
	}

	private var accessibilityText: String {
		let name = longName.isEmpty ? shortName : longName
		let details = MeshViewText.spokenDetails(target)
		guard let pose = sensors.pose else { return "\(name), \(details)" }
		let hour = Self.clockHour(bearingDeg: target.bearingDeg, headingDeg: pose.azimuthDeg)
		return String(localized: "\(name), \(details), at \(hour) o'clock")
	}

	private struct Placement {
		var rect: CGRect
		var anchor: CGPoint?
		var edge: PinEdge?
	}

	private func place(pose: CameraPose) -> Placement {
		let w = chipSize.width
		let h = chipSize.height
		let direction = MeshViewGeometry.direction(bearingDeg: target.bearingDeg, elevationDeg: target.elevationDeg)
		let projected = MeshViewGeometry.project(direction, pose: pose, focalPx: focalPx, size: size)
		let top = topLimit + 8
		let bottom = max(bottomLimit > top ? bottomLimit : size.height, top + h) - 8
		if let p = projected, (0...size.width).contains(p.x), (top...bottom).contains(p.y) {
			lastEdge.edge = nil
			// The chip stays on screen and below the notices; its anchor stays on the node.
			let x = min(max(p.x - w / 2, Self.gutter), max(Self.gutter, size.width - w - Self.gutter))
			let y = max(p.y - h - Self.anchorRadius - 2, top)
			return Placement(rect: CGRect(x: x, y: y, width: w, height: h), anchor: p, edge: nil)
		}
		let yaw = MeshViewGeometry.signedTurnDeg(from: pose.azimuthDeg, to: target.bearingDeg)
		let pitchDelta = target.elevationDeg - pose.pitchDeg
		let edge = PinEdge.choose(projected: projected, width: size.width, yawDeg: yaw, pitchDeltaDeg: pitchDelta, previous: lastEdge.edge)
		lastEdge.edge = edge
		let along = edge.offsetPx(yawDeg: yaw, pitchDeltaDeg: pitchDelta, focalPx: focalPx)
		let gutter = Self.gutter
		let arrowRoom = Self.arrowSize + 2
		let alongX = min(max(size.width / 2 + along - w / 2, gutter), max(gutter, size.width - w - gutter))
		let alongY = min(max(size.height / 2 - along - h / 2, top), max(top, bottom - h))
		let origin: CGPoint = switch edge {
		case .left: CGPoint(x: gutter, y: alongY)
		case .right: CGPoint(x: size.width - w - gutter, y: alongY)
		case .top: CGPoint(x: alongX, y: top + arrowRoom)
		case .bottom: CGPoint(x: alongX, y: bottom - h - arrowRoom)
		}
		return Placement(rect: CGRect(origin: origin, size: chipSize), anchor: nil, edge: edge)
	}

	private static func arrow(edge: PinEdge, rect: CGRect) -> Path {
		let s = arrowSize
		let gap: CGFloat = 2
		var path = Path()
		switch edge {
		case .left:
			let base = rect.minX - gap
			path.move(to: CGPoint(x: base - s, y: rect.midY))
			path.addLine(to: CGPoint(x: base, y: rect.midY - s))
			path.addLine(to: CGPoint(x: base, y: rect.midY + s))
		case .right:
			let base = rect.maxX + gap
			path.move(to: CGPoint(x: base + s, y: rect.midY))
			path.addLine(to: CGPoint(x: base, y: rect.midY - s))
			path.addLine(to: CGPoint(x: base, y: rect.midY + s))
		case .top:
			let base = rect.minY - gap
			path.move(to: CGPoint(x: rect.midX, y: base - s))
			path.addLine(to: CGPoint(x: rect.midX - s, y: base))
			path.addLine(to: CGPoint(x: rect.midX + s, y: base))
		case .bottom:
			let base = rect.maxY + gap
			path.move(to: CGPoint(x: rect.midX, y: base + s))
			path.addLine(to: CGPoint(x: rect.midX - s, y: base))
			path.addLine(to: CGPoint(x: rect.midX + s, y: base))
		}
		path.closeSubpath()
		return path
	}

	/// Fully opaque for a fresh position, fading to 45% by six hours old.
	static func ageOpacity(_ age: TimeInterval?) -> Double {
		let fresh = 15.0 * 60
		let old = 6.0 * 3_600
		let t = min(max(((age ?? 0) - fresh) / (old - fresh), 0), 1)
		return 1 - t * 0.55
	}

	/// The clock position of a bearing, 12 straight ahead.
	static func clockHour(bearingDeg: Double, headingDeg: Double) -> Int {
		let turn = MeshViewGeometry.signedTurnDeg(from: headingDeg, to: bearingDeg)
		let hour = ((Int((turn / 30).rounded()) % 12) + 12) % 12
		return hour == 0 ? 12 : hour
	}
}

// MARK: - Finder

private struct MeshViewHintLabel: View {
	let sensors: MeshViewSensors
	let target: MeshViewTarget

	var body: some View {
		if let pose = sensors.pose {
			let hint = FinderHint(
				bearingDeg: target.bearingDeg,
				elevationDeg: target.elevationDeg,
				precisionHalfAngleDeg: target.precisionHalfAngleDeg,
				pose: pose
			)
			Group {
				switch hint {
				case .onTarget: Text("On target")
				case let .turn(degrees, right):
					if right { Text("Turn right \(degrees)°") } else { Text("Turn left \(degrees)°") }
				case let .tilt(degrees, up):
					if up { Text("Tilt up \(degrees)°") } else { Text("Tilt down \(degrees)°") }
				}
			}
			.font(.title3.weight(.semibold))
			.foregroundStyle(.white)
			.padding(.horizontal, 14)
			.padding(.vertical, 6)
			.background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
			.accessibilityAddTraits(.updatesFrequently)
		}
	}
}

/// A light tap for each step closer while turning toward the node, nothing while sweeping away,
/// and a firm one on target, so the user can stop without looking at the screen.
private struct MeshViewFinderHaptics: View {
	let sensors: MeshViewSensors
	let target: MeshViewTarget?
	@State private var previous: FinderHint?

	var body: some View {
		Color.clear
			.onChange(of: hint) { _, hint in
				if hint == .onTarget {
					Haptics.impact(.heavy)
				} else if hint?.isCloserTurn(than: previous) == true {
					Haptics.impact(.light)
				}
				previous = hint
			}
	}

	private var hint: FinderHint? {
		guard let pose = sensors.pose, let target, target.hasDirection else { return nil }
		return FinderHint(
			bearingDeg: target.bearingDeg,
			elevationDeg: target.elevationDeg,
			precisionHalfAngleDeg: target.precisionHalfAngleDeg,
			pose: pose
		)
	}
}

/// Keeps the screen on while the user is looking around, and lets it sleep again after ten
/// minutes without the view being turned, when the phone has likely been set down.
private struct MeshViewKeepAwake: View {
	let sensors: MeshViewSensors

	var body: some View {
		Color.clear
			.task(id: lookBucket) {
				UIApplication.shared.isIdleTimerDisabled = true
				try? await Task.sleep(for: .seconds(10 * 60))
				if !Task.isCancelled {
					UIApplication.shared.isIdleTimerDisabled = false
				}
			}
			.onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
	}

	/// The heading in 15° steps: turning that far counts as the user still looking.
	private var lookBucket: Int? {
		sensors.pose.map { Int($0.azimuthDeg / 15) }
	}
}

// MARK: - Coaching

/// First-run tips, with Chirpy's warning about the battery.
private struct MeshViewCoach: View {
	let onDismiss: () -> Void

	var body: some View {
		ZStack {
			Color.black.opacity(0.5).ignoresSafeArea()
			VStack(alignment: .leading, spacing: 12) {
				VStack(spacing: 4) {
					HStack(alignment: .bottom, spacing: 4) {
						Text(verbatim: "🔋🔥").font(.largeTitle)
						Image("Chirpy")
							.resizable()
							.scaledToFit()
							.frame(width: 48, height: 48)
							.accessibilityLabel("Chirpy")
					}
					Text("Chirpy says, \"This'll use your battery and make your phone hot!\"")
						.font(.subheadline.weight(.semibold))
						.multilineTextAlignment(.center)
				}
				.frame(maxWidth: .infinity)
				Text("Hold the phone up and point it toward the horizon.")
				Text("Turn until the node is in the circle in the middle.")
				Button("Got it", action: onDismiss)
					.buttonStyle(.borderedProminent)
					.frame(maxWidth: .infinity, alignment: .trailing)
			}
			.foregroundStyle(.white)
			.padding(20)
			.frame(maxWidth: 360)
			.background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 20))
			.padding(24)
		}
	}
}
#endif
