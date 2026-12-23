//
//  MeshViewCamera.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/22/26.
//

#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import OSLog
import SwiftUI

/// What the mesh view needs to know about the camera picture to line its markers up with it.
struct MeshViewCameraOptics: Equatable {
	/// Field of view across the picture's long side, in degrees.
	var fieldOfViewDeg: Double
	var pictureLong: Double
	var pictureShort: Double
}

/// The back camera's live picture, filling the view. A plain capture session, not ARKit: the
/// mesh view only needs the picture, and this keeps the phone cooler.
struct MeshViewCameraPreview: UIViewRepresentable {
	var onOptics: (MeshViewCameraOptics) -> Void
	var onAvailable: (Bool) -> Void

	func makeUIView(context: Context) -> PreviewView {
		let view = PreviewView()
		view.onOptics = onOptics
		view.onAvailable = onAvailable
		view.start()
		return view
	}

	func updateUIView(_ uiView: PreviewView, context: Context) {}

	static func dismantleUIView(_ uiView: PreviewView, coordinator: ()) {
		uiView.stop()
	}

	final class PreviewView: UIView {
		override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
		// layerClass makes the backing layer a preview layer, so this cast cannot fail.
		private var previewLayer: AVCaptureVideoPreviewLayer {
			layer as? AVCaptureVideoPreviewLayer ?? AVCaptureVideoPreviewLayer()
		}

		var onOptics: ((MeshViewCameraOptics) -> Void)?
		var onAvailable: ((Bool) -> Void)?
		private let session = AVCaptureSession()
		private let queue = DispatchQueue(label: "MeshViewCamera")
		private var rotation: AVCaptureDevice.RotationCoordinator?
		private var rotationObservation: NSKeyValueObservation?

		func start() {
			backgroundColor = .black
			previewLayer.videoGravity = .resizeAspectFill
			previewLayer.session = session
			guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
				  let input = try? AVCaptureDeviceInput(device: device) else {
				Logger.services.warning("📷 [MeshView] No back camera")
				onAvailable?(false)
				return
			}
			let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
			rotation = coordinator
			applyRotation(coordinator.videoRotationAngleForHorizonLevelPreview)
			rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] _, change in
				guard let angle = change.newValue else { return }
				DispatchQueue.main.async { self?.applyRotation(angle) }
			}
			let session = session
			let onOptics = onOptics
			let onAvailable = onAvailable
			queue.async { [weak self] in
				session.beginConfiguration()
				session.sessionPreset = .high
				guard session.canAddInput(input) else {
					session.commitConfiguration()
					DispatchQueue.main.async { onAvailable?(false) }
					return
				}
				session.addInput(input)
				session.commitConfiguration()
				session.startRunning()
				let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
				let optics = MeshViewCameraOptics(
					fieldOfViewDeg: Double(device.activeFormat.videoFieldOfView),
					pictureLong: Double(max(dimensions.width, dimensions.height)),
					pictureShort: Double(min(dimensions.width, dimensions.height))
				)
				let running = session.isRunning
				DispatchQueue.main.async {
					// The preview layer has no connection until the input is added, so the first
					// angle is applied here; the observer only reports later changes.
					if let angle = self?.rotation?.videoRotationAngleForHorizonLevelPreview {
						self?.applyRotation(angle)
					}
					onAvailable?(running)
					if running { onOptics?(optics) }
				}
			}
		}

		func stop() {
			rotationObservation = nil
			rotation = nil
			let session = session
			queue.async { session.stopRunning() }
		}

		private func applyRotation(_ angle: CGFloat) {
			guard let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(angle) else { return }
			connection.videoRotationAngle = angle
		}
	}
}
#endif
