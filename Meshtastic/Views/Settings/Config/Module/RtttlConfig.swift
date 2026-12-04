//
//  RingtoneConfig.swift
//  Meshtastic
//
//  Created by Garth Vander Houwen on 3/25/23.
//

import SwiftUI
import OSLog

struct RtttlConfig: View {
	@Environment(\.modelContext) private var context
	@EnvironmentObject var accessoryManager: AccessoryManager
	@Environment(\.dismiss) private var goBack
	
	let node: NodeInfoEntity?
	
	@State private var isPresentingSaveConfirm: Bool = false
	@State var hasChanges = false
	@State var ringtone: String = ""
	
	var body: some View {
		Form {
			ConfigHeader(title: "Ringtone", config: \.rtttlConfig, node: node, onAppear: setRtttLConfigValue)
			
			Section(header: Text("Options")) {
				HStack {
					Label("Ringtone", systemImage: "music.quarternote.3")
					TextField("Ringtone Transfer Language", text: $ringtone, axis: .vertical)
						.foregroundColor(.gray)
						.autocapitalization(.none)
						.disableAutocorrection(true)
						.onChange(of: ringtone) {
							var totalBytes = ringtone.utf8.count
							// Only mess with the value if it is too big
							while totalBytes > 230 {
								ringtone = String(ringtone.dropLast())
								totalBytes = ringtone.utf8.count
							}
						}
						.foregroundColor(.gray)
				}
				.keyboardType(.default)
				.listRowSeparator(.hidden)
				Text("Ringtone Transfer Language(RTTTL) Ringtone String used by supported buzzers in external notifications.")
					.foregroundColor(.gray)
					.font(.callout)
				if canPlayOnNode {
					Button {
						playOnNode()
					} label: {
						Label("Play on Node", systemImage: "speaker.wave.2")
					}
					// The node plays the ringtone it has saved, not the one being typed.
					.disabled(ringtone.isEmpty || ringtone != node?.rtttlConfig?.ringtone ?? "")
				}
			}
		}
		.disabled(!accessoryManager.isConnected || node?.rtttlConfig == nil)
		.safeAreaInset(edge: .bottom, alignment: .center) {
			HStack(spacing: 0) {
			SaveConfigButton(node: node, hasChanges: $hasChanges) {
				performConfigSave(
					node: node,
					context: context,
					accessoryManager: accessoryManager,
					hasChanges: $hasChanges,
					dismiss: goBack
				) { fromUser, toUser in
					_ = try await accessoryManager.saveRtttlConfig(ringtone: ringtone.trimmingCharacters(in: .whitespacesAndNewlines), fromUser: fromUser, toUser: toUser)
				}
			}
			}
		}
		.navigationTitle("Ringtone Config")
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				ConnectedDevice(deviceConnected: accessoryManager.isConnected, name: accessoryManager.activeConnection?.device.shortName ?? "?")
			}
		}
		.onFirstAppear {
			requestRemoteConfig(
				node: node,
				context: context,
				accessoryManager: accessoryManager,
				configIsNil: { $0.rtttlConfig == nil },
				request: accessoryManager.requestRtttlConfig
			)
		}
		.onChange(of: ringtone) { _, newRingtone in
			if newRingtone != node?.rtttlConfig?.ringtone ?? "" { hasChanges = true }
		}
		
	}
	/// The first firmware that answers `play_ringtone_request` (meshtastic/firmware#12351).
	static let playRingtoneFirmware = "2.8.4"

	/// The connected radio answers for itself; a remote admin target from its own metadata.
	private var canPlayOnNode: Bool {
		guard let node else { return false }
		if node.num == accessoryManager.activeDeviceNum {
			return accessoryManager.checkIsVersionSupported(forVersion: Self.playRingtoneFirmware)
		}
		return node.knownFirmwareVersion != nil && node.firmwareAtLeast(Self.playRingtoneFirmware)
	}

	private func playOnNode() {
		guard let deviceNum = accessoryManager.activeDeviceNum,
			  let fromUser = getNodeInfo(id: deviceNum, context: context)?.user,
			  let toUser = node?.user else { return }
		Task {
			do {
				try await accessoryManager.sendPlayRingtone(fromUser: fromUser, toUser: toUser)
			} catch {
				Logger.mesh.error("Play ringtone request failed: \(error.localizedDescription, privacy: .public)")
			}
		}
	}

	func setRtttLConfigValue() {
		self.ringtone = node?.rtttlConfig?.ringtone ?? ""
		self.hasChanges = false
	}
}

#Preview {
	RtttlConfig(node: nil)
		.environmentObject(AccessoryManager.shared)
		.modelContainer(PersistenceController.preview.container)
}
