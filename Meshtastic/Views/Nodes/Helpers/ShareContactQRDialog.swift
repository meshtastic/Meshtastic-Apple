//  ShareContactQRDialog.swift
//  Meshtastic
//
//  Created by GitHub Copilot on 5/13/25.

import SwiftUI
import CoreImage.CIFilterBuiltins
#if canImport(UIKit)
import UIKit
#endif
import SwiftData
import MeshtasticProtobufs
import OSLog

enum ShareContactQR {
	static let urlPrefix = MeshContactURL.canonicalPrefix + "#"

	/// Whether there is anything worth sharing for this node.
	///
	/// Carrying the public key is the point of a shared contact — it is what lets the receiving radio
	/// direct message the node. A contact with no key is worse than useless: firmware assigns
	/// `public_key` unconditionally when it applies one, so it clears the key the receiving radio
	/// already held. We refuse those on import, so we must not hand them out either.
	static func canShareContact(for node: NodeInfoEntity) -> Bool {
		node.user?.unmessagable == false && node.user?.publicKey?.isEmpty == false
	}

	static func canShareContact(for node: NodeInfo) -> Bool {
		node.hasUser && !node.user.isUnmessagable && !node.user.publicKey.isEmpty
	}

	static func urlString(
		for node: NodeInfo,
		manuallyVerified: Bool,
		exchangeRequested: Bool = false
	) -> String? {
		guard canShareContact(for: node) else { return nil }

		var contact = SharedContact()
		contact.nodeNum = node.num
		contact.user = node.user
		contact.manuallyVerified = manuallyVerified
		do {
			return try MeshContactURL.urlString(
				for: contact,
				exchangeRequested: exchangeRequested
			)
		} catch {
			Logger.services.error("Error serializing contact: \(error)")
			return nil
		}
	}
}

struct ShareContactQRDialog: View {
	let manuallyVerified: Bool
	let node: NodeInfo
	@Environment(\.dismiss) private var dismiss
	@Environment(\.presentationHost) private var presentationHost
	@Environment(\.modelContext) private var context
	@EnvironmentObject private var accessoryManager: AccessoryManager
	@State private var isPrintingNameTag = false

	/// A connect label for this contact when it's the connected radio and a scan could reach it.
	private var connectLabel: ConnectLabelContent? {
		guard accessoryManager.activeDeviceNum == Int64(node.num),
			  let device = accessoryManager.activeConnection?.device,
			  let entity = getNodeInfo(id: Int64(node.num), context: context) else { return nil }
		return ConnectLabelContent(node: entity, device: device)
	}

	var qrString: String {
		ShareContactQR.urlString(for: node, manuallyVerified: manuallyVerified) ?? ""
	}

	var qrImage: UIImage {
		let context = CIContext()
		let filter = CIFilter.qrCodeGenerator()
		filter.setValue(Data(qrString.utf8), forKey: "inputMessage")
		let transform = CGAffineTransform(scaleX: 10, y: 10)
		if let outputImage = filter.outputImage?.transformed(by: transform),
		   let cgimg = context.createCGImage(outputImage, from: outputImage.extent) {
			return UIImage(cgImage: cgimg)
		}
		return UIImage(systemName: "xmark.circle") ?? UIImage()
	}

	var body: some View {
		VStack(spacing: 20) {
			Text("Share Contact")
				.font(.title2)
				.padding(.top)
			Text(node.user.longName)
				.font(.headline)
			Image(uiImage: qrImage)
				.interpolation(.none)
				.resizable()
				.scaledToFit()
				.background(Color(.systemBackground))
				.shadow(radius: 4)
			Text("Scan this QR code to add \(node.user.longName) to another device.")
				.font(.subheadline)
				.multilineTextAlignment(.center)
				.foregroundColor(.secondary)
			ShareLink("Share QR Code & Link",
					  item: Image(uiImage: qrImage),
					  subject: Text("Add Meshtastic Node \(node.user.shortName) as a contact"),
					  message: Text(qrString),
					  preview: SharePreview(
						"Add Meshtastic Node \(node.user.shortName) as a contact",
						image: Image(uiImage: qrImage)
					  )
			)
			.hostedWindowOnly()
			#if !targetEnvironment(macCatalyst) && !os(visionOS)
			if #available(iOS 18, *) {
				NFCWriteButton(
					payload: qrString,
					caption: "Hold a writable NFC tag near the top of your iPhone to share this contact."
				)
			}
			#endif
			Button {
				isPrintingNameTag = true
			} label: {
				Label("Print Name Tag", systemImage: "printer")
			}
		}
		.padding()
		.frame(maxWidth: 350)
		// Widened first, or the overlay would anchor to the 350pt content rather than the sheet.
		.frame(maxWidth: .infinity)
		.overlay(alignment: .topLeading) {
			// In a panel this is a push, which has a back button already.
			if presentationHost == .window {
				Button {
					dismiss()
				} label: {
					Image(systemName: "xmark.circle.fill")
						.font(.system(size: 34))
						.symbolRenderingMode(.palette)
						.foregroundStyle(.white, Color(.systemGray3))
				}
				.accessibilityLabel(String(localized: "Close", comment: "VoiceOver: dismiss this sheet"))
				.buttonStyle(.plain)
				.padding(.top, 12)
				.padding(.leading, 14)
			}
		}
		.presentationDragIndicator(.visible)
		.sheet(isPresented: $isPrintingNameTag) {
			LabelPrintView(nameTagFor: node, connect: connectLabel)
		}
	}
}

#if DEBUG
struct ShareContactQRDialog_Previews: PreviewProvider {
    static var previews: some View {
        var node = NodeInfo()
		node.num = 123456
		var userProto = User()
			userProto.id = "!1234"
			userProto.longName = "Bud"
			userProto.shortName = "Bud"
			userProto.hwModel = HardwareModel.tbeam
			userProto.role = Config.DeviceConfig.Role.client
			userProto.publicKey = Data()
		node.user = userProto

        return ShareContactQRDialog(manuallyVerified: false, node: node)
			.environmentObject(AccessoryManager.shared)
    }
}
#endif
