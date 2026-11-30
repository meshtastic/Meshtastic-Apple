//
//  Settings.swift
//  MeshtasticApple
//
//  Copyright (c) Garth Vander Houwen 6/9/22.
//

import SwiftUI
import SwiftData
import OSLog
import TipKit
import MeshtasticProtobufs

// MARK: - SettingsNodeSnapshot

/// Settings data captured while the corresponding node is still live.
///
/// Settings retains its node list between periodic fetches. Keeping only value data here stops
/// `body` from reading a node or relationship invalidated by a store reset.
struct SettingsNodeSnapshot: Identifiable, Equatable {
	let num: Int64
	let favorite: Bool
	let canRemoteAdmin: Bool
	let hasSessionPasskey: Bool
	let hasTAKConfig: Bool
	let userLongName: String?
	let userIsLicensed: Bool
	/// Hardware model, for hiding GPS pin settings on boards with maker-wired GPS.
	let hwModelId: Int32?
	let userIsPkiEncrypted: Bool
	let role: Int32?
	let regionCode: Int?
	let excludedModules: Int
	/// The node's own reported firmware, for the module version gates.
	let firmwareVersion: String?
	let isManaged: Bool
	/// How the Set Up Radio row reads. Only set for the connected radio, the one the row is for.
	let radioSetupEntry: RadioSetupEntry?

	var id: Int64 { num }

	@MainActor init?(node: NodeInfoEntity, connectedNum: Int64? = nil) {
		guard node.modelContext != nil, !node.isDeleted else { return nil }

		num = node.num
		favorite = node.favorite
		canRemoteAdmin = node.canRemoteAdmin
		hasSessionPasskey = node.sessionPasskey != nil

		// `SecurityConfig.is_managed` is where this lives now — `DeviceConfig.is_managed`
		// is deprecated upstream and marked "Moved to SecurityConfig", so reading only the
		// device copy misses a radio that sets the current field. Android reads security.
		//
		// A radio that sends a SecurityConfig at all has the field, so its answer is the
		// answer, including `false`. OR-ing the two would let a stale `true` left in the
		// device copy keep saying managed after it was turned off. Only a radio too old to
		// send SecurityConfig falls back to the deprecated field.
		var managed = false
		if let securityConfig = node.securityConfig,
			securityConfig.modelContext != nil,
			!securityConfig.isDeleted {
			managed = securityConfig.isManaged
		} else if let deviceConfig = node.deviceConfig,
			deviceConfig.modelContext != nil,
			!deviceConfig.isDeleted {
			managed = deviceConfig.isManaged
		}
		isManaged = managed

		var liveUser: UserEntity?
		if let user = node.user,
			user.modelContext != nil,
			!user.isDeleted {
			liveUser = user
			userLongName = user.localLongName
			hwModelId = user.hwModelId
			userIsLicensed = user.isLicensed
			userIsPkiEncrypted = user.pkiEncrypted
			let userRole = user.role
			if let deviceConfig = node.deviceConfig,
				deviceConfig.modelContext != nil,
				!deviceConfig.isDeleted {
				role = deviceConfig.role
			} else {
				role = userRole
			}
		} else {
			userLongName = nil
			hwModelId = nil
			userIsLicensed = false
			userIsPkiEncrypted = false
			if let deviceConfig = node.deviceConfig,
				deviceConfig.modelContext != nil,
				!deviceConfig.isDeleted {
				role = deviceConfig.role
			} else {
				role = nil
			}
		}

		var liveLoRaConfig: LoRaConfigEntity?
		if let loRaConfig = node.loRaConfig,
			loRaConfig.modelContext != nil,
			!loRaConfig.isDeleted {
			liveLoRaConfig = loRaConfig
			regionCode = Int(loRaConfig.regionCode)
		} else {
			regionCode = nil
		}

		if let metadata = node.metadata,
			metadata.modelContext != nil,
			!metadata.isDeleted {
			excludedModules = Int(metadata.excludedModules)
			firmwareVersion = metadata.firmwareVersion
		} else {
			excludedModules = 0
			firmwareVersion = nil
		}

		if let takConfig = node.takConfig,
			takConfig.modelContext != nil,
			!takConfig.isDeleted {
			hasTAKConfig = true
		} else {
			hasTAKConfig = false
		}

		// Other nodes skip this: the refresh runs over every stored node on the main thread.
		if num == connectedNum {
			radioSetupEntry = RadioSetupEntry(
				nodeNum: num,
				regionCode: regionCode,
				usePreset: liveLoRaConfig?.usePreset,
				modemPreset: liveLoRaConfig.map { Int($0.modemPreset) },
				longName: liveUser?.longName,
				shortName: liveUser?.shortName,
				status: RadioSetupEntry.firmwareHasStatus(firmwareVersion) ? node.statusMessageDisplay : nil
			)
		} else {
			radioSetupEntry = nil
		}
	}

	/// The snapshots for the node list. Only the connected radio's carries the setup row's label.
	@MainActor static func snapshots(of nodes: [NodeInfoEntity], connectedNum: Int64?) -> [SettingsNodeSnapshot] {
		nodes.compactMap { SettingsNodeSnapshot(node: $0, connectedNum: connectedNum) }
	}
}

struct Settings: View {
	@Environment(\.modelContext) private var context
	@Environment(\.colorScheme) private var colorScheme
	@EnvironmentObject var accessoryManager: AccessoryManager
	@Environment(\.openRadioSetup) private var openRadioSetup
	/// Node snapshots for the admin picker / config gating, refreshed on a throttled cadence (see the
	/// `.task` in `body`) instead of a live `@Query`. A live query re-evaluated this whole view's
	/// `body` on every node write — and TabView keeps Settings alive on other tabs, so under heavy
	/// ingestion (large mesh, TCP replay) it burned main-thread CPU while completely off-screen.
	@State private var nodes: [SettingsNodeSnapshot] = []

	private func refreshNodes() {
		let descriptor = FetchDescriptor<NodeInfoEntity>(sortBy: [SortDescriptor(\NodeInfoEntity.lastHeard, order: .reverse)])
		nodes = SettingsNodeSnapshot.snapshots(of: (try? context.fetch(descriptor)) ?? [], connectedNum: accessoryManager.activeDeviceNum)
	}

	/// Nodes for the admin / configuration picker, ordered favorites-first while
	/// preserving the snapshot fetch's `lastHeard`-descending order within each group. The
	/// favorite-on-top behavior can't be expressed as a SwiftData `@Query` sort
	/// because `favorite` is a `Bool` and `Bool` isn't `Comparable` (so it's not a
	/// valid `SortDescriptor` key); it's applied here as a cheap stable partition over value data.
	private var sortedNodes: [SettingsNodeSnapshot] {
		nodes.filter(\.favorite) + nodes.filter { !$0.favorite }
	}

	private func nodeSnapshot(for nodeNum: Int) -> SettingsNodeSnapshot? {
		sortedNodes.first(where: { $0.num == Int64(nodeNum) })
	}

	private func liveNode(for nodeNum: Int) -> NodeInfoEntity? {
		guard nodeNum > 0,
			let node = getNodeInfo(id: Int64(nodeNum), context: context),
			node.modelContext != nil,
			!node.isDeleted
		else { return nil }
		return node
	}

	@State private var searchText = ""
	@State private var selectedNode: Int = 0
	@State private var preferredNodeNum: Int = 0

	@EnvironmentObject
	var router: Router

	// MARK: Helper

	private var moduleConfigurationNode: SettingsNodeSnapshot? {
		let nodeNum = selectedNode > 0 ? selectedNode : preferredNodeNum
		return nodeSnapshot(for: nodeNum)
	}

	// The module-support helpers take a pre-resolved node snapshot + excluded-modules bitmask so
	// `moduleConfigurationSection` can compute them ONCE per render. They used to read the
	// `moduleConfigurationNode` computed property (a linear scan over the full node snapshot
	// plus a `.metadata` relationship fault) on every call, and the section calls them ~28×
	// per render — which, under live ingestion re-rendering, pegged the main thread.
	private func showsAnyModuleConfiguration(node: SettingsNodeSnapshot?, excludedModules: Int) -> Bool {
		isAnySupported([
			.ambientlightingConfig,
			.audioConfig,
			.cannedmsgConfig,
			.detectionsensorConfig,
			.extnotifConfig,
			.mqttConfig,
			.neighborinfoConfig,
			.rangetestConfig,
			.paxcounterConfig,
			.serialConfig,
			.storeforwardConfig,
			.telemetryConfig
		], excludedModules: excludedModules)
			|| isTAKModuleSupported(node)
			|| isMeshBeaconModuleSupported(node)
	}

	/// The `ModuleConfig` field tag for each module whose settings this screen offers.
	/// The schema states on that field which firmware first reads the module, so the
	/// version lives upstream instead of being written out here.
	private enum ModuleField {
		static let statusMessage = 14
		static let tak = 16
		static let meshBeacon = 17
	}

	private func isMeshBeaconModuleSupported(_ node: SettingsNodeSnapshot?) -> Bool {
		guard let node else { return false }
		return isModuleSupported(.meshbeaconConfig, excludedModules: node.excludedModules, tag: ModuleField.meshBeacon, node: node)
	}

	/// Whether a module's settings belong on this node's list. Two separate questions:
	/// whether the build left the module out, which is the `excluded_modules` bitmask,
	/// and whether the firmware is new enough to read it at all, which is the schema's
	/// `since_firmware`. Neither substitutes for the other - firmware older than a
	/// module has no bit for it either way - and a module needs both to pass.
	private func isModuleSupported(
		_ module: ExcludedModules,
		excludedModules: Int,
		tag: Int? = nil,
		node: SettingsNodeSnapshot? = nil
	) -> Bool {
		guard excludedModules & module.rawValue == 0 else { return false }
		guard let tag else { return true }
		return firmwareReadsModule(tag: tag, node: node)
	}

	/// Whether the node's firmware reads this module, from the version the schema puts
	/// on its `ModuleConfig` field. A module with no annotation, or a node that has
	/// never reported a version, is offered: hiding settings on a guess is worse than
	/// offering ones the radio ignores.
	private func firmwareReadsModule(tag: Int, node: SettingsNodeSnapshot?) -> Bool {
		guard let since = FieldMetadataRegistry.get("meshtastic.ModuleConfig", tag: tag)?.sinceFirmware
		else { return true }
		return NodeInfoEntity.firmware(node?.firmwareVersion, isAtLeast: since)
	}

	private func isAnySupported(_ modules: [ExcludedModules], excludedModules: Int) -> Bool {
		return modules.contains { isModuleSupported($0, excludedModules: excludedModules) }
	}

	private func isTAKModuleSupported(_ node: SettingsNodeSnapshot?) -> Bool {
		guard let node else { return false }
		// The role says whether TAK is relevant to this node; the schema says whether the
		// firmware reads the config at all. Without the second, setting the role on an
		// older radio opened a screen whose settings it ignores.
		guard firmwareReadsModule(tag: ModuleField.tak, node: node) else { return false }
		if node.hasTAKConfig {
			return true
		}

		guard let roleValue = node.role,
			  let deviceRole = DeviceRoles(rawValue: Int(roleValue)) else {
			return false
		}

		return deviceRole == .tak || deviceRole == .takTracker
	}

	private var showsDevelopersSection: Bool {
		Bundle.main.isDebug || Bundle.main.isTestFlight
	}

	// MARK: Views

	var radioConfigurationSection: some View {
		Section("Radio Configuration") {
			// The guided setup for the connected radio: region, preset and name. Not offered
			// while a remote node is selected; it only ever writes to the connected radio.
			// Set Up Radio until the radio has been set up, Edit Radio Settings after.
			if accessoryManager.isConnected, let deviceNum = accessoryManager.activeDeviceNum,
			   selectedNode == 0 || selectedNode == preferredNodeNum {
				Button {
					openRadioSetup(deviceNum)
				} label: {
					if nodes.first(where: { $0.num == deviceNum })?.radioSetupEntry == .edit {
						Label {
							Text("Edit Radio Settings")
						} icon: {
							Image(systemName: "slider.horizontal.3")
						}
					} else {
						Label {
							Text("Set Up Radio")
						} icon: {
							Image(systemName: "checklist")
						}
					}
				}
			}
			let node = nodeSnapshot(for: preferredNodeNum)
			if let node,
				let regionCode = node.regionCode,
				let rc = RegionCodes(rawValue: regionCode),
				!node.userIsLicensed,
				rc.dutyCycle > 0 && rc.dutyCycle < 100 {
				Label {
					Text("Hourly Duty Cycle")
				} icon: {
					Image(systemName: "clock.arrow.circlepath")
						.symbolRenderingMode(.hierarchical)
						.foregroundColor(.red)
				}
				Text("Your region has a \(rc.dutyCycle)% hourly duty cycle, your radio will stop sending packets when it reaches the hourly limit.")
					.foregroundColor(.orange)
					.font(.caption)
				Text("Limit all periodic broadcast intervals especially telemetry and position. If you need to increase hops, do it on nodes at the edges, not the ones in the middle. MQTT is not advised when you are duty cycle restricted because the gateway node is then doing all the work.")
					.font(.caption2)
					.foregroundColor(.gray)
			}

			NavigationLink(value: SettingsNavigationState.lora) {
				Label {
					Text("LoRa")
				} icon: {
					Image(systemName: "dot.radiowaves.left.and.right")
						.rotationEffect(.degrees(-90))
				}
			}

			NavigationLink(value: SettingsNavigationState.channels) {
				Label {
					Text("Channels")
				} icon: {
					Image(systemName: "fibrechannel")
				}
			}
			.disabled(selectedNode > 0 && selectedNode != preferredNodeNum)

			NavigationLink(value: SettingsNavigationState.security) {
				Label {
					Text("Security")
				} icon: {
					Image(systemName: "lock.shield")
				}
			}

			NavigationLink(value: SettingsNavigationState.shareQRCode) {
				Label {
					Text("Share QR Code")
				} icon: {
					Image(systemName: "qrcode")
				}
			}
			.disabled(selectedNode > 0 && selectedNode != preferredNodeNum)
		}
	}

	var deviceConfigurationSection: some View {
		Section("Device Configuration") {
			NavigationLink(value: SettingsNavigationState.user) {
				Label {
					Text("User")
				} icon: {
					Image(systemName: "person.crop.rectangle.fill")
				}
			}

			NavigationLink(value: SettingsNavigationState.bluetooth) {
				Label {
					Text("Bluetooth")
				} icon: {
					Image(systemName: "antenna.radiowaves.left.and.right")
				}
			}

			NavigationLink(value: SettingsNavigationState.device) {
				Label {
					Text("Device")
				} icon: {
					Image(systemName: "flipphone")
				}
			}

			NavigationLink(value: SettingsNavigationState.display) {
				Label {
					Text("Display")
				} icon: {
					Image(systemName: "display")
				}
			}

			NavigationLink(value: SettingsNavigationState.network) {
				Label {
					Text("Network")
				} icon: {
					Image(systemName: "network")
				}
			}

			NavigationLink(value: SettingsNavigationState.position) {
				Label {
					Text("Position")
				} icon: {
					Image(systemName: "location")
				}
			}

			NavigationLink(value: SettingsNavigationState.power) {
				Label {
					Text("Power")
				} icon: {
					Image(systemName: "bolt.fill")
				}
			}
		}
	}

	var moduleConfigurationSection: some View {
		// Resolve the target node and its excluded-modules bitmask ONCE per render, then feed
		// them to the cheap per-module checks below (formerly each re-scanned the node @Query
		// and re-faulted metadata — ~28× per render).
		let node = moduleConfigurationNode
		let excludedModules = node?.excludedModules ?? 0
		return Section {
			if isModuleSupported(.ambientlightingConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.ambientLighting) {
					Label {
						Text("Ambient Lighting")
					} icon: {
						Image(systemName: "light.max")
					}
				}
			}

			if isModuleSupported(.audioConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.audio) {
					Label {
						Text("Audio")
					} icon: {
						Image(systemName: "waveform")
					}
				}
			}

			if isModuleSupported(.cannedmsgConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.cannedMessages) {
					Label {
						Text("Canned Messages")
					} icon: {
						Image(systemName: "list.bullet.rectangle.fill")
					}
				}
			}

			if isModuleSupported(.detectionsensorConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.detectionSensor) {
					Label {
						Text("Detection Sensor")
					} icon: {
						Image(systemName: "sensor")
					}
				}
			}

			if isMeshBeaconModuleSupported(node) {
				NavigationLink(value: SettingsNavigationState.meshBeacon) {
					Label {
						Text("Mesh Beacon")
					} icon: {
						Image(systemName: "dot.radiowaves.left.and.right")
					}
				}
			}

			if isModuleSupported(.extnotifConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.externalNotification) {
					Label {
						Text("External Notification")
					} icon: {
						Image(systemName: "megaphone")
					}
				}
			}

			if isModuleSupported(.mqttConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.mqtt) {
					Label {
						Text("MQTT")
					} icon: {
						Image(systemName: "dot.radiowaves.up.forward")
					}
				}
			}

			if isModuleSupported(.neighborinfoConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.neighborInfo) {
					Label {
						Text("Neighbor Info")
					} icon: {
						Image(systemName: "network")
					}
				}
			}

			if isModuleSupported(.rangetestConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.rangeTest) {
					Label {
						Text("Range Test")
					} icon: {
						Image(systemName: "point.3.connected.trianglepath.dotted")
					}
				}
			}

			if isModuleSupported(.paxcounterConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.paxCounter) {
					Label {
						Text("PAX Counter")
					} icon: {
						Image(systemName: "figure.walk.motion")
					}
				}
			}

			if isModuleSupported(.extnotifConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.ringtone) {
					Label {
						Text("Ringtone")
					} icon: {
						Image(systemName: "music.note.list")
					}
				}
			}

			if isModuleSupported(.serialConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.serial) {
					Label {
						Text("Serial")
					} icon: {
						Image(systemName: "terminal")
					}
				}
			}

			if isModuleSupported(.storeforwardConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.storeAndForward) {
					Label {
						Text("Store & Forward")
					} icon: {
						Image(systemName: "envelope.arrow.triangle.branch")
					}
				}
			}

			// Module Configuration → TAK routes to the combined TAK Server page
			// (TAKServerConfig). That screen renders the firmware module config
			// (team / role identity, via the embedded TAKIdentitySection) at
			// the top, and the in-app TAK Server controls (Enable, channel,
			// mTLS certificates, data package export) below it. The TAK
			// section at the bottom of this screen links to the same view.
			NavigationLink(value: SettingsNavigationState.tak) {
				Label {
					Text("TAK Server")
				} icon: {
					Image(systemName: "target")
				}
			}

			if isModuleSupported(.telemetryConfig, excludedModules: excludedModules) {
				NavigationLink(value: SettingsNavigationState.telemetry) {
					Label {
						Text("Telemetry")
					} icon: {
						Image(systemName: "chart.xyaxis.line")
					}
				}
			}

			if !showsAnyModuleConfiguration(node: node, excludedModules: excludedModules) {
				Text("This node does not support any configurable modules.")
					.foregroundColor(.secondary)
			}
		} header: {
			Text("Module Configuration")
		}
	}

	/// Android shows this only while the local radio is the target; a remote admin
	/// session backs up nothing this phone is holding.
	@ViewBuilder
	var backupRestoreSection: some View {
		if selectedNode == 0 || selectedNode == preferredNodeNum {
			BackupRestoreSection(isManaged: connectedNodeIsManaged)
		}
	}

	var loggingSection: some View {
		Section(header: Text("Logging")) {
			NavigationLink(value: SettingsNavigationState.debugLogs) {
				Label {
					Text("Logs")
				} icon: {
					Image(systemName: "scroll")
				}
			}
			NavigationLink(value: SettingsNavigationState.traceRoutes) {
				Label {
					Text("Trace Routes")
				} icon: {
					Image(systemName: "point.3.connected.trianglepath.dotted")
				}
			}
		}
	}

	var developersSection: some View {
		Section(header: Text("Developers")) {
			NavigationLink(value: SettingsNavigationState.backupManagement) {
				Label {
					Text("Backup Management")
				} icon: {
					Image(systemName: "externaldrive")
				}
			}
			NavigationLink(value: SettingsNavigationState.coreDataBrowser) {
				Label {
					Text("Data Browser")
				} icon: {
					Image(systemName: "tablecells")
				}
			}
			NavigationLink(value: SettingsNavigationState.deviceLinks) {
				Label {
					Text("Device Links")
				} icon: {
					Image(systemName: "link")
				}
			}
			NavigationLink(value: SettingsNavigationState.appFiles) {
				Label {
					Text("App Files")
				} icon: {
					Image(systemName: "folder")
				}
			}
			// NFC actions only, now that backup and restore live on the Settings list. The
			// entry point was widened to "or connected" while import/export were in here,
			// because this gate otherwise hid them entirely on iPad, Mac and the Simulator.
			#if !targetEnvironment(macCatalyst) && !os(visionOS)
			if #available(iOS 18, *) {
				if NFCReader.isAvailable {
					NavigationLink(value: SettingsNavigationState.tools) {
						Label {
							Text("Tools")
						} icon: {
							Image(systemName: "hammer")
						}
					}
				}
			}
			#endif
		}
	}

	private var isSearching: Bool {
		searchText.trimmingCharacters(in: .whitespacesAndNewlines).count
			>= SettingsSearchEngine.minimumQueryLength
	}

	/// Recomputed per keystroke. The index is static; only availability moves.
	private var searchResults: [SettingsSearchResult] {
		SettingsSearchEngine.search(
			searchText,
			in: SettingsSearchIndex.entries,
			availability: searchAvailability
		)
	}

	private var searchAvailability: SettingsSearchEngine.Availability {
		SettingsSearchEngine.Availability(
			isConnected: accessoryManager.isConnected,
			hasFixedGPS: configTargetHasFixedGPS,
			isManaged: connectedNodeIsManaged,
			// The same condition the Developers section itself renders on, so search
			// never offers a screen this build does not show.
			showsDeveloperSettings: showsDevelopersSection
		)
	}

	private var connectedNodeIsManaged: Bool {
		nodes.first(where: { $0.num == Int64(preferredNodeNum) })?.isManaged ?? false
	}

	/// The node the config screens edit: the one picked for remote admin, else the connected radio.
	/// Search hides GPS pin settings by this node's hardware, as the Position screen does.
	private var configTargetHasFixedGPS: Bool {
		let nodeNum = selectedNode > 0 ? selectedNode : preferredNodeNum
		guard let node = nodes.first(where: { $0.num == Int64(nodeNum) }) else { return false }
		return FixedGPSHardware.hasFixedGPS(hwModelId: node.hwModelId)
	}

	var body: some View {
		NavigationStack(
			path: $router.settingsPath
		) {
			let node = nodeSnapshot(for: preferredNodeNum)
			List {
				if isSearching {
					// Results replace the whole list, not just the config sections.
					// Leaving the standalone links and the node picker above them
					// pushed results off the top of the screen and read as broken.
					SettingsSearchResultsView(
						results: searchResults,
						docs: DocumentationSearch.search(searchText),
						onSelect: { entry in
							// The screen scrolls to the control the result named; screens
							// that are still hand-written just open as before.
							router.navigate(toSetting: entry.destination, focusing: entry.field)
						}
					)
				} else {
				NavigationLink(value: SettingsNavigationState.about) {
					Label {
						Text("About Meshtastic")
					} icon: {
						Image(systemName: "questionmark.app")
					}
				}

				NavigationLink(value: SettingsNavigationState.helpDocs) {
					Label {
						Text("Help & Documentation")
					} icon: {
						Image(systemName: "book.pages")
					}
				}

				NavigationLink(value: SettingsNavigationState.appSettings) {
					Label {
						Text("App Settings")
					} icon: {
						Image(systemName: "gearshape")
					}
				}
				NavigationLink(value: SettingsNavigationState.localMeshDiscovery) {
					Label {
						Text("Local Mesh Discovery")
					} icon: {
						Image(systemName: "antenna.radiowaves.left.and.right")
					}
				}
				NavigationLink(value: SettingsNavigationState.routes) {
					Label {
						Text("Routes")
					} icon: {
						Image(systemName: "road.lanes.curved.right")
					}
				}

				NavigationLink(value: SettingsNavigationState.routeRecorder) {
					Label {
						Text("Route Recorder")
					} icon: {
						Image(systemName: "record.circle")
							.foregroundColor(.red)
					}
				}
				NavigationLink(value: SettingsNavigationState.firmwareUpdates) {
					Label {
						Text("Firmware Updates")
					} icon: {
						Image(systemName: "arrow.up.arrow.down.square")
					}
				}
				.disabled(selectedNode > 0 && selectedNode != preferredNodeNum)

				// A managed radio hides the configuration sections; say why instead of
				// showing nothing (same message as Android).
				if let node, node.isManaged, accessoryManager.isConnected {
					Section("Configure") {
						Label("This radio is managed and can only be changed by a remote admin.", systemImage: "lock.shield")
							.font(.callout)
							.foregroundStyle(.orange)
					}
					// The configuration sections are hidden on a managed radio, but backup and
					// restore still belong on screen: Android shows them disabled with the
					// reason rather than leaving the user to wonder where they went.
					backupRestoreSection
				}
				if let node, !node.isManaged {
					if accessoryManager.isConnected {
						Section("Configure") {
							if node.canRemoteAdmin {
								Picker("Node", selection: $selectedNode) {
									if selectedNode == 0 {
										Text("Connect to a Node").tag(0)
									}
									ForEach(sortedNodes) { node in
										/// Connected Node
										if node.num == accessoryManager.activeDeviceNum ?? 0 {
											Label {
												Text("Connected") + Text(verbatim: ": \(node.userLongName?.addingVariationSelectors ?? "Unknown".localized)")
											} icon: {
												accessoryManager.activeConnection?.device.transportType.icon ?? Image(systemName: "questionmark.circle")
											}
											.tag(Int(node.num))
										} else if node.canRemoteAdmin && node.hasSessionPasskey {
											Label {
												Text("Remote PKI Admin: \(node.userLongName ?? "Unknown".localized)")
											} icon: {
												Image(systemName: "av.remote")
											}
											.font(.caption2)
											.tag(Int(node.num))
										} else if node.canRemoteAdmin && node.userIsPkiEncrypted {
											Label {
												Text("Request PKI Admin: \(node.userLongName?.addingVariationSelectors ?? "Unknown".localized)")
											} icon: {
												Image(systemName: "rectangle.and.hand.point.up.left")
											}
											.tag(Int(node.num))
									}
								}
								}
								.pickerStyle(.navigationLink)
								.onChange(of: selectedNode) { _, newValue in
									handleSelectedNodeChange(newValue)
								}
								TipView(AdminChannelTip(), arrowEdge: .top)
									.tipViewStyle(PersistentTipStyle())
									.tipBackground(colorScheme == .dark ? Color(.systemBackground) : Color(.secondarySystemBackground))
									.listRowSeparator(.hidden)
							} else {
								if accessoryManager.isConnected {
									Text("Connected Node \(node.userLongName?.addingVariationSelectors ?? "Unknown".localized)")
								}
							}
						}
					}
					radioConfigurationSection
					deviceConfigurationSection
					moduleConfigurationSection
					backupRestoreSection
					loggingSection
					if showsDevelopersSection {
						developersSection
					}
				}
				}
			}
			.searchable(
				text: $searchText,
				placement: .navigationBarDrawer(displayMode: .always),
				prompt: "Search settings"
			)
			.navigationDestination(for: SettingsNavigationState.self) { destination in
				let node = liveNode(for: preferredNodeNum)
				let configNode = liveNode(for: selectedNode)
				Group {
					switch destination {
					case .about:
						AboutMeshtastic()
					case .appSettings:
						AppSettings()
					case .routes:
						Routes()
					case .routeRecorder:
						RouteRecorder()
					case .lora:
						LoRaConfig(node: configNode)
					case .channels:
						if let node = node {
							Channels(node: node)
						} else {
							Text("Loading...")
						}
					case .shareQRCode:
						ShareChannels(node: node)
					case .user:
						UserConfig(node: configNode)
					case .bluetooth:
						BluetoothConfig(node: configNode)
					case .device:
						DeviceConfig(node: configNode)
					case .display:
						DisplayConfig(node: configNode)
					case .network:
						NetworkConfig(node: configNode)
					case .position:
						PositionConfig(node: configNode)
					case .power:
						PowerConfig(node: configNode)
					case .ambientLighting:
						AmbientLightingConfig(node: configNode)
					case .audio:
						AudioConfig(node: configNode)
					case .cannedMessages:
						CannedMessagesConfig(node: configNode)
					case .detectionSensor:
						DetectionSensorConfig(node: configNode)
					case .meshBeacon:
						MeshBeaconConfig(node: configNode)
					case .externalNotification:
						ExternalNotificationConfig(node: configNode)
					case .mqtt:
						MQTTConfig(node: configNode)
					case .neighborInfo:
						NeighborInfoConfig(node: configNode)
					case .rangeTest:
						RangeTestConfig(node: configNode)
					case .paxCounter:
						PaxCounterConfig(node: configNode)
					case .ringtone:
						RtttlConfig(node: configNode)
					case .security:
						SecurityConfig(node: configNode)
					case .serial:
						SerialConfig(node: configNode)
					case .storeAndForward:
						StoreForwardConfig(node: configNode)
					case .telemetry:
						TelemetryConfig(node: configNode)
					case .debugLogs:
						AppLog()
					case .traceRoutes:
						AllTraceRoutesLog()
					case .appFiles:
						AppData()
					case .firmwareUpdates:
						Firmware(node: node)
					case .deviceLinks:
						DeviceLinkDirectory()
					case .tools:
						if #available(iOS 18, *) {
							Tools()
						}
					case .tak:
						TAKServerConfig()
					case .takConfig:
						TAKModuleConfig(node: configNode)
					case .coreDataBrowser:
						CoreDataBrowser()
					case .localMeshDiscovery:
						DiscoveryScanView()
					case .helpDocs:
						// Carries the settings-search query through, so a documentation
						// result opens filtered. Empty when reached from the list row.
						DocBrowserView(initialSearch: searchText)
					case .backupManagement:
						BackupManagement()
					}
				}
				.trackScreen(destination.screenName)
				// Handed to the pushed screen itself: the schema-driven ones scroll to
				// the control a search result named and take it, so going back and
				// returning does not scroll again. Set on the destination rather than on
				// the stack's content, which does not reliably reach a pushed screen.
				.environment(\.settingsFieldFocus, SettingsFieldFocus(
					target: router.settingsFieldFocus,
					clear: { router.clearSettingsFieldFocus() }
				))
			}
			.onChange(of: UserDefaults.preferredPeripheralNum ) { _, newConnectedNode in
				// If the preferred node changes, then select the newly preferred node
				// This should only happen during connect
				preferredNodeNum = newConnectedNode
				selectedNode = Int(accessoryManager.isConnected ? newConnectedNode : 0)
			}
			.onChange(of: accessoryManager.isConnected) { _, isConnectedNow in
				// If we are on this screen, haven't iniatialized the selection yet,
				// And we transition, to connected, then initialize the selection
				if isConnectedNow, self.selectedNode == 0 {
					self.preferredNodeNum = UserDefaults.preferredPeripheralNum
					setSelectedNode(to: UserDefaults.preferredPeripheralNum)
				}
			}
			.onChange(of: accessoryManager.activeDeviceNum) { oldDevice, newDevice in
				if newDevice == nil {
					// The transport dropped — often just the radio rebooting after a config
					// save, not a real device change. preferredNodeNum tracks
					// UserDefaults.preferredPeripheralNum (see the onChange above), which a
					// reboot doesn't touch, so leave it alone: zeroing it here collapsed the
					// Configure/Radio/Device/Module/Logging sections every time a save
					// rebooted the node, even though it's still the preferred node. Only the
					// remote-admin target is genuinely invalid without a live link.
					selectedNode = 0
				} else if oldDevice != newDevice {
					// Physical connection changed — any prior remote admin session is invalid
					preferredNodeNum = Int(newDevice!)
					selectedNode = Int(newDevice!)
					// The setup row's label is only worked out for the connected radio, so pick
					// up the new one now. Off screen, switching to Settings refreshes anyway.
					if router.selectedTab == .settings {
						refreshNodes()
					}
				}
			}
			.onAppear {
				// If the selection hasn't be initialized yet, try to initalize it.
				// If we are not fully connected yet, then setSelectedNode will
				// not select the node and it will remain 0
				refreshNodes()
				if self.preferredNodeNum <= 0 {
					self.preferredNodeNum = UserDefaults.preferredPeripheralNum
					setSelectedNode(to: UserDefaults.preferredPeripheralNum)
				}
			}
			.task(id: router.selectedTab) {
				// Refresh the node snapshot on a gentle cadence, and only while Settings is
				// the frontmost tab — the stale snapshot is invisible from other tabs, this
				// task re-fires on every tab switch (so the guard comes first), and switching
				// here restarts it for an immediate refresh.
				guard router.selectedTab == .settings else { return }
				refreshNodes()
				while !Task.isCancelled {
					do {
						try await Task.sleep(for: .seconds(2))
					} catch {
						break
					}
					guard !Task.isCancelled else { break }
					refreshNodes()
				}
			}
			.navigationTitle("Settings")
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					MeshtasticLogo().onLongPressGesture(minimumDuration: 1.0) {
					}
				}
			}
		}
	}

	func setSelectedNode(to nodeNum: Int) {
		guard nodeSnapshot(for: nodeNum) != nil else {
			selectedNode = 0
			return
		}

		if sortedNodes.count > 1 {
			if selectedNode == 0 {
				self.selectedNode = Int(accessoryManager.isConnected ? nodeNum : 0)
			}
		} else {
			self.selectedNode = Int(accessoryManager.isConnected ? nodeNum: 0)
		}
	}

	private func handleSelectedNodeChange(_ newValue: Int) {
		guard selectedNode > 0,
			let destinationNode = liveNode(for: newValue),
			let connectedNode = liveNode(for: preferredNodeNum),
			let fromUser = connectedNode.user,
			connectedNode.myInfo != nil,
			let toUser = destinationNode.user else { return }

		preferredNodeNum = Int(connectedNode.num)
		Task {
			_ = try await accessoryManager.requestDeviceMetadata(fromUser: fromUser, toUser: toUser)
			Task { @MainActor in
				Logger.mesh.info("Sent node metadata request from node details")
			}
		}
	}
}
