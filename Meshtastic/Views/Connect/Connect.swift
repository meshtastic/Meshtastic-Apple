//
//  Connect.swift
//  Meshtastic Apple
//
//  Copyright(c) Garth Vander Houwen 8/18/21.
//

import SwiftUI
import MapKit
@preconcurrency import SwiftData
import CoreLocation
import CoreBluetooth
import MeshtasticProtobufs
import OSLog
import TipKit

struct Connect: View {
	
	@Environment(\.modelContext) private var context
	@EnvironmentObject var accessoryManager: AccessoryManager
	@EnvironmentObject var lockdown: LockdownCoordinator
	@Environment(\.colorScheme) private var colorScheme
	@Environment(\.openURL) private var openURL
	@State var router: Router
	@State var node: NodeInfoEntity?
	@State private var firmwareUpdateNotice: FirmwareUpdateNotice?
	/// The update started from the Connect notice. Kept apart from the notice, which clears when
	/// the radio disconnects; the update disconnects it on purpose and the sheet has to stay up.
	@State private var firmwareUpdatePlan: FirmwareUpdatePlan?
	@State var showSecurityVersionNag = false
	@ObservedObject private var liveActivities = MeshLiveActivityManager.shared
#if os(iOS) && !targetEnvironment(macCatalyst)
	@ObservedObject private var widgetInventory = WidgetInventory.shared
#endif
	@ObservedObject var manualConnections = ManualConnectionList.shared
	@ObservedObject private var nymeaProvisioning = NymeaProvisioningManager.shared
	@Environment(\.scenePhase) private var scenePhase
	@Environment(\.eventFirmwarePresentation) private var eventPresentation
	@Environment(\.openEventFirmwareInfo) private var openEventFirmwareInfo
	@Environment(\.openRadioSetup) private var openRadioSetup
	@State private var pendingNymeaDevice: NymeaDiscoveredDevice?
	@State private var isSwitchingRadio = false
	@State private var showingSwitchFailure = false
	@State private var showingShutdownConfirm = false
	@State private var showingShareContactQR = false
	@State private var showingWidgetsSheet = false
	/// The connected node as a plain protobuf value, copied when the share menu item is tapped.
	/// The sheet outlives the row it was opened from, and reading a faulted @Model after a
	/// reconnect traps, so nothing SwiftData-backed is held here.
	@State private var shareContactNode: NodeInfo?
	/// Stable identity of the node whose context menu opened the shutdown dialog, captured at tap
	/// time so the confirmation can't drift to a different node if the connection changes first.
	@State private var pendingShutdownNodeNum: Int64?
	/// The setup row's label from what the store had for the connecting radio, used until the
	/// live node loads at the subscription. Nil for a radio the app hasn't stored.
	@State private var storedRadioSetupEntry: RadioSetupEntry?
	/// All cached event-firmware editions, kept live via `@Query` so branding data
	/// refreshes automatically once the bundled seed or a later background API refresh populates
	/// or updates a row, with no manual re-fetch wiring on connect or appear.
	@Query private var eventFirmwareEditions: [EventFirmwareEntity]

	private var sortedAvailableDevices: [Device] {
		accessoryManager.devices.sorted { lhs, rhs in
			let preferredId = UserDefaults.preferredPeripheralId
			let lhsIsPreferred = lhs.id.uuidString == preferredId
			let rhsIsPreferred = rhs.id.uuidString == preferredId

			if lhsIsPreferred != rhsIsPreferred {
				return lhsIsPreferred
			}

			return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
		}
	}

	/// The connected node, but only while it's still a live SwiftData object.
	///
	/// `node` is cached in `@State` and survives across connection state changes, so after a
	/// disconnect/reconnect or node switch — which recreate the ModelContext/container — the
	/// cached reference can become faulted or detached. Reading any real attribute on a faulted
	/// `@Model` traps (`_SD_get_faulting_backingdata` → `SIGTRAP`), and because the Connect tab
	/// is always mounted and re-renders on `accessoryManager` state changes, that trap fires
	/// during render. `modelContext` is safe metadata (nil on a detached/deleted object), so
	/// gating every read through this accessor prevents the crash. (Same guard pattern as #1944.)
	private var safeNode: NodeInfoEntity? {
		Connect.liveNode(node)
	}

	/// The connected radio's LoRa preset, or "Custom" when it uses its own modem settings.
	/// Nil until the radio has sent its LoRa config, or if `node` is not the active radio.
	private var presetName: String? {
		guard let node = safeNode,
			  node.num == accessoryManager.activeDeviceNum,
			  let loRaConfig = node.loRaConfig,
			  loRaConfig.modelContext != nil else { return nil }
		if !loRaConfig.usePreset {
			return String(localized: "Custom", comment: "LoRa preset shown when the radio uses its own modem settings")
		}
		return ModemPresets(rawValue: Int(loRaConfig.modemPreset))?.description
	}

	/// How the setup row reads. The region comes from the manager, which the radio's config and
	/// the app's own LoRa saves keep current. The names, preset and status come from the live
	/// node once it loads at the subscription; while a radio connects, from what the store had
	/// for it; and a radio the app hasn't stored reads Set Up Radio.
	private var radioSetupEntry: RadioSetupEntry {
		let loadedNode = safeNode?.num == accessoryManager.activeDeviceNum ? safeNode : nil
		return RadioSetupEntry.forConnectedRadio(
			regionCode: accessoryManager.connectedLoRaRegionCode,
			live: loadedNode.map { Self.radioSetupEntryWithoutRegion(for: $0) },
			stored: storedRadioSetupEntry
		)
	}

	/// A node's names, preset and status as the setup row reads them. The region is left out.
	static func radioSetupEntryWithoutRegion(for node: NodeInfoEntity) -> RadioSetupEntry {
		let user = node.user.flatMap { $0.modelContext != nil ? $0 : nil }
		let loRaConfig = node.loRaConfig.flatMap { $0.modelContext != nil ? $0 : nil }
		return RadioSetupEntry(
			nodeNum: node.num,
			regionCode: nil,
			usePreset: loRaConfig?.usePreset,
			modemPreset: loRaConfig.map { Int($0.modemPreset) },
			longName: user?.longName,
			shortName: user?.shortName,
			status: RadioSetupEntry.firmwareHasStatus(node.knownFirmwareVersion) ? node.statusMessageDisplay : nil
		)
	}

	/// What the store has for a radio, as the setup row reads it. Nil when no radio is given or
	/// the store has no record of it. One small fetch, kept as a value rather than the @Model.
	static func storedRadioSetupEntry(for deviceNum: Int64?, in context: ModelContext) -> RadioSetupEntry? {
		guard let deviceNum else { return nil }
		var descriptor = FetchDescriptor<NodeInfoEntity>(
			predicate: #Predicate<NodeInfoEntity> { $0.num == deviceNum }
		)
		descriptor.fetchLimit = 1
		do {
			let fetched = try context.fetch(descriptor).first
			return liveNode(fetched).map { radioSetupEntryWithoutRegion(for: $0) }
		} catch {
			Logger.data.error("💥 Error fetching the connecting radio's node info: \(error.localizedDescription, privacy: .public)")
			return nil
		}
	}

	/// The label from what the store had for the radio that is connecting, so the setup row has
	/// one before the live node loads.
	private func refreshStoredRadioSetupEntry() {
		storedRadioSetupEntry = Self.storedRadioSetupEntry(for: accessoryManager.activeDeviceNum, in: context)
	}

	@ViewBuilder
	private func radioSetupLabel(_ entry: RadioSetupEntry) -> some View {
		switch entry {
		case .regionNotSet:
			VStack(alignment: .leading, spacing: 2) {
				Label("Set Up Radio", systemImage: "globe.americas.fill")
					.font(.title)
				Text("Region not set")
					.font(.caption)
			}
			.foregroundColor(.red)
		case .setUp:
			Label("Set Up Radio", systemImage: "checklist")
				.font(.callout)
		case .edit:
			Label("Edit Radio Settings", systemImage: "slider.horizontal.3")
				.font(.callout)
		}
	}

	/// Returns `node` only while it is still a live SwiftData object (`modelContext != nil`),
	/// otherwise nil. Reading attributes on a faulted/detached `@Model` traps, so callers gate
	/// every read through this. Static + value-in/value-out so it can be unit-tested directly.
	static func liveNode(_ node: NodeInfoEntity?) -> NodeInfoEntity? {
		guard let node, node.modelContext != nil, !node.isDeleted else { return nil }
		return node
	}

	/// The user a shutdown should be sent to, or nil when the shutdown must be safely skipped.
	///
	/// Resolved at confirm time — never captured ahead of the dialog — so a faulted/detached
	/// `@Model` is gated by `liveNode` rather than trapping (the #2006 crash class). It also
	/// verifies the live node still matches `expectedNum`, the identity captured when the menu was
	/// opened: the dialog deliberately survives connection changes, so without this check a radio
	/// switch between the long-press and tapping "Shutdown Node?" would shut down the newly
	/// connected node instead of the one the user chose.
	static func shutdownTarget(for node: NodeInfoEntity?, expectedNum: Int64?) -> UserEntity? {
		guard let expectedNum, let live = liveNode(node), live.num == expectedNum else { return nil }
		return live.user
	}

	var body: some View {
		NavigationStack {
			List {
					Section {
						if let connectedDevice = accessoryManager.activeConnection?.device,
						   accessoryManager.isConnected || accessoryManager.isConnecting {
							TipView(ConnectionTip(), arrowEdge: .bottom)
										.tipViewStyle(PersistentTipStyle())
								.tipBackground(colorScheme == .dark ? Color(.systemBackground) : Color(.secondarySystemBackground))
								.listRowSeparator(.hidden)
							VStack(alignment: .leading) {
								HStack {
									VStack(alignment: .center) {
										CircleText(text: safeNode?.user?.shortName?.addingVariationSelectors ?? "?", color: Color(UIColor(hex: UInt32(safeNode?.num ?? 0))), circleSize: 90)
											.padding(.trailing, 5)
										if let batteryLevel = safeNode?.batteryLevel, batteryLevel > 0 {
											BatteryCompact(batteryLevel: batteryLevel, font: .caption, iconFont: .callout, color: .accentColor)
												.padding(.trailing, 5)
										}
									}
									.padding(.trailing)
									VStack(alignment: .leading) {
										if safeNode != nil {
											HStack {
												Text((connectedDevice.num.flatMap(NodeDisplayNameStore.displayName(for:)) ?? connectedDevice.longName)?.addingVariationSelectors ?? "Unknown".localized).font(.title2)
												if connectedDevice.wasRestored {
													Circle()
														.fill(Color.gray)
														.frame(width: 8, height: 8)
												}
											}
										}
										Text("Connection Name").font(.callout)+Text(": \(connectedDevice.name.addingVariationSelectors)")
											.font(.callout).foregroundColor(Color.gray)
										HStack(alignment: .firstTextBaseline) {
											TransportIcon(transportType: connectedDevice.transportType)
											if connectedDevice.transportType == .ble {
												connectedDevice.getSignalStrength().map { SignalStrengthIndicator(signalStrength: $0, width: 5, height: 20) }
											}
											Spacer()
										}
										.padding(0)
										if safeNode != nil {
											Text("Firmware Version").font(.callout)+Text(": \(safeNode?.metadata?.firmwareVersion ?? "Unknown".localized)")
												.font(.callout).foregroundColor(Color.gray)
										}
										if let presetName {
											// The preset names are a known, short set — the longest `ModemPresets`
											// renders is "Long Range - Moderate" — so they get one line and shrink
											// to fit rather than wrapping the row in this narrow column.
											(Text("Preset").font(.callout)+Text(": \(presetName)")
												.font(.callout).foregroundColor(Color.gray))
												.lineLimit(1)
												.minimumScaleFactor(0.6)
										}
										if accessoryManager.firmwareEdition.isEvent {
											// Event branding lives here, in the Connect device box — never in the
											// top-left nav logo. When event metadata is available the edition row
											// becomes the tappable entry to the event info sheet, with the event icon.
											if let eventPresentation {
												Button {
													openEventFirmwareInfo()
												} label: {
													VStack(alignment: .leading, spacing: 6) {
														HStack(spacing: 4) {
															Text(eventPresentation.info.displayName ?? accessoryManager.firmwareEdition.name)
																.font(.headline)
															Image(systemName: "chevron.right")
																.font(.caption2)
																.foregroundColor(.gray)
														}
														EventFirmwareIcon(
															edition: eventPresentation.edition,
															iconURL: eventPresentation.info.iconURL,
															size: 88
														)
													}
												}
												.buttonStyle(.plain)
												.accessibilityLabel(
													String(
														localized: "\(eventPresentation.info.displayName ?? eventPresentation.edition.name) event information",
														comment: "VoiceOver label for the event firmware info entry in the connect box"
													)
												)
											} else {
												Text("Firmware Edition").font(.callout)
													+ Text(": \(eventFirmware?.displayName ?? accessoryManager.firmwareEdition.name)")
													.font(.callout)
													.foregroundColor(Color.gray)
											}
										}
										switch accessoryManager.state {
										case .subscribed:
											Text("Subscribed").font(.callout)
												.foregroundColor(.green)
										case .retrievingDatabase(let nodeCount):
											HStack {
												Image(systemName: "square.stack.3d.down.forward")
													.symbolRenderingMode(.multicolor)
													.symbolEffect(.variableColor.reversing.cumulative, options: .repeat(20).speed(3))
													.foregroundColor(.teal)
												if let expectedNodeDBSize = accessoryManager.expectedNodeDBSize {
													if UIDevice.current.userInterfaceIdiom == .phone {
														VStack(alignment: .leading, spacing: 2.0) {
															Text("Retrieving nodes").font(.callout)
																.foregroundColor(.teal)
															ProgressView(value: Double(nodeCount), total: Double(expectedNodeDBSize))
														}
													} else {
														// iPad/Mac with more space, show progress bar AFTER the label
														HStack {
															Text("Retrieving nodes").font(.callout)
																.foregroundColor(.teal)
															ProgressView(value: Double(nodeCount), total: Double(expectedNodeDBSize))
														}
													}
													
												} else {
													Text("Retrieving nodes \(nodeCount)").font(.callout)
														.foregroundColor(.teal)
												}
											}
										case .communicating:
											HStack {
												Image(systemName: "square.stack.3d.down.forward")
													.symbolRenderingMode(.multicolor)
													.symbolEffect(.variableColor.reversing.cumulative, options: .repeat(20).speed(3))
													.foregroundColor(.orange)
												Text("Communicating").font(.callout)
													.foregroundColor(.orange)
											}
											.accessibilityElement(children: .combine)
										case .retrying(let attempt):
											HStack {
												Image(systemName: "square.stack.3d.down.forward")
													.symbolRenderingMode(.multicolor)
													.symbolEffect(.variableColor.reversing.cumulative, options: .repeat(20).speed(3))
													.foregroundColor(.orange)
												Text("Retrying (attempt \(attempt))").font(.callout)
													.foregroundColor(.orange)
											}
											.accessibilityElement(children: .combine)
										default:
											EmptyView()
										}
									}
								}
							}
							.font(.caption)
							.foregroundColor(Color.gray)
							.padding([.top])
							.swipeActions {
								if accessoryManager.allowDisconnect {
									Button(role: .destructive) {
										Task {
											try await accessoryManager.disconnect()
										}
									} label: {
										Label("Disconnect", systemImage: "antenna.radiowaves.left.and.right.slash")
									}
									// Tinted explicitly: a destructive role alone leaves the swipe action
									// the default gray here, and dropping the radio should read as
									// destructive before the user commits to the swipe.
									.tint(.red)
								}
							}
							.contextMenu {
								
								if let node = safeNode {
									Label("\(String(node.num))", systemImage: "number")
									if ShareContactQR.canShareContact(for: node) {
										Button {
											// Same liveness re-check as Power Off below: the node captured
											// when the menu opened can fault before the tap lands. Share
											// eligibility is re-checked too — the menu condition ran when the
											// menu was built, and a node that loses its key or turns
											// unmessagable in between would produce a QR of an empty string.
											guard let live = Connect.liveNode(node),
												  ShareContactQR.canShareContact(for: live) else { return }
											shareContactNode = live.toProto()
											showingShareContactQR = true
										} label: {
											Label("Share Contact", systemImage: "qrcode")
										}
									}
									if accessoryManager.allowDisconnect {
										Button(role: .destructive) {
											if accessoryManager.allowDisconnect {
												Task {
													try await accessoryManager.disconnect()
												}
											}
										} label: {
											Label("Disconnect", systemImage: "antenna.radiowaves.left.and.right.slash")
										}
										Button(role: .destructive) {
											// Re-check liveness at tap time: the menu-captured `node` can fault if
											// the context is recreated between the menu appearing and this tap, and
											// reading `.num` on a faulted @Model would trap (the #2006 crash class).
											pendingShutdownNodeNum = Connect.liveNode(node)?.num
											showingShutdownConfirm = true
										} label: {
											Label("Power Off", systemImage: "power")
										}
									}
								}
							}
							// FR-013: suppress action-prompting banners when the
							// connected device is lockdown-enabled but the current
							// connection is not yet authorized. Non-lockdown
							// firmware leaves the coordinator at .none, so the
							// banner shows normally there too.
							// A radio with no region cannot talk to anyone, so the setup row shouts
							// until it has one. Then it stays as a quiet way back into the flow:
							// Set Up Radio until the radio has been set up, Edit Radio Settings after.
							// While a radio connects, the label comes from what the store had for it.
							if !lockdown.isBlockingSession, let deviceNum = accessoryManager.activeDeviceNum {
								Button {
									openRadioSetup(deviceNum)
								} label: {
									radioSetupLabel(radioSetupEntry)
								}
							}
						} else {
							if accessoryManager.isConnecting {
								HStack {
									Image(systemName: "antenna.radiowaves.left.and.right")
										.resizable()
										.symbolRenderingMode(.hierarchical)
										.foregroundColor(.orange)
										.frame(width: 60, height: 60)
										.padding(.trailing)
									switch accessoryManager.state {
									case .connecting, .communicating:
										Text("Connecting . .")
											.font(.title2)
											.foregroundColor(.orange)
									case .retrievingDatabase:
										Text("Retreiving nodes . .")
											.font(.callout)
											.foregroundColor(.orange)
									case .retrying(let attempt, let maxAttempts):
										Text("Connection Attempt \(attempt) of \(maxAttempts)")
											.font(.callout)
											.foregroundColor(.orange)
									default:
										EmptyView()
									}
								}
								.padding()
								.swipeActions {
									if accessoryManager.allowDisconnect {
										Button(role: .destructive) {
											Task {
												try await accessoryManager.disconnect()
											}
										} label: {
											Label("Disconnect", systemImage: "antenna.radiowaves.left.and.right.slash")
										}
										.tint(.red)
									}
								}
								
							} else {
								
								if let lastError = accessoryManager.lastConnectionError as? Error {
									Text(lastError.localizedDescription).font(.callout).foregroundColor(.red)
								}
								HStack {
									Image("custom.link.slash")
										.resizable()
										.symbolRenderingMode(.hierarchical)
										.foregroundColor(.red)
										.frame(width: 60, height: 60)
										.padding(.trailing)
									Text("No device connected").font(.title3)
								}
								.padding()
							}
						}
					}
					.textCase(nil)

					if let firmwareUpdateNotice, accessoryManager.isConnected {
						Section {
							FirmwareUpdateConnectNotice(
								notice: firmwareUpdateNotice,
								onUpdate: startFirmwareUpdate,
								onOpen: { openFirmwareUpdateDestination(firmwareUpdateNotice) }
							)
						}
						.textCase(nil)
					}

#if os(iOS) && !targetEnvironment(macCatalyst)
					// Widgets don't need a radio; a running Live Activity keeps the row even
					// under lockdown, so it can always be stopped.
					if liveActivities.currentMode != nil || !lockdown.isBlockingSession {
						WidgetsSection(liveActivities: liveActivities, inventory: widgetInventory) {
							showingWidgetsSheet = true
						}
					}
#endif
					
					if !(accessoryManager.isConnected || accessoryManager .isConnecting) {
						Group {
							Section(header: HStack {
								Text("Available Radios").font(.title)
								Spacer()
								ManualConnectionMenu(isSwitchingRadio: $isSwitchingRadio)
							}) {
									// #2175: the system "Bluetooth is turned off" alert is intentionally suppressed
									// (#2162), so this is the only in-app signal telling a BLE user why no devices
									// are appearing here. Shown alongside — not instead of — any devices already
									// found over other transports (TCP/manual).
									if accessoryManager.isBluetoothPoweredOff {
										BluetoothPoweredOffRow()
									}
									ForEach(sortedAvailableDevices) { device in
										DeviceConnectRow(device: device, isSwitchingRadio: $isSwitchingRadio)
								}
							}
						if manualConnections.connectionsList.count > 0 {
							Section(header: Text("Manual Connections").font(.title)) {
								ForEach(manualConnections.connectionsList) { device in
										DeviceConnectRow(device: device, isSwitchingRadio: $isSwitchingRadio)
#if targetEnvironment(macCatalyst)
										.contextMenu {
											Button {
												manualConnections.remove(device: device)
											} label: {
												Label("Delete", systemImage: "trash")
											}
										}
#endif
								}.onDelete { offsets in
									manualConnections.remove(atOffsets: offsets)
								}

							}
						}

						// ── Wi-Fi Provisioning (mPWRD-OS / nymea-networkmanager) ──
						// Devices broadcasting nymea-networkmanager service are picked
						// up by the passive scan started in .onAppear below.
						if !nymeaProvisioning.discoverable.isEmpty {
							Section(header: Text("Wi-Fi Setup").font(.title)) {
								ForEach(nymeaProvisioning.discoverable) { device in
								NymeaDeviceConnectRow(device: device) {
									pendingNymeaDevice = device
								}
								}
							}
						}
						}
						.textCase(nil)
					}
				}
#if targetEnvironment(macCatalyst)
				// A view under the list, even an empty one, lifts the list off the
				// bottom safe area. The tab bar inset then shows as a blank strip.
				.safeAreaInset(edge: .bottom, spacing: 0) {
					if accessoryManager.allowDisconnect {
						HStack {
							Spacer()
							Button(role: .destructive, action: {
								if accessoryManager.allowDisconnect {
									Task {
										try await accessoryManager.disconnect()
									}
								}
							}) {
								Label("Disconnect", systemImage: "antenna.radiowaves.left.and.right.slash")
							}
							.buttonStyle(.bordered)
							.buttonBorderShape(.capsule)
							.controlSize(.large)
							.padding()
							Spacer()
						}
						.padding(.bottom, 10)
						.background(Color(.systemGroupedBackground))
					}
				}
#endif
			.disabled(isSwitchingRadio)
			.overlay {
				if isSwitchingRadio {
					ZStack {
						Color.black.opacity(0.2)
							.ignoresSafeArea()

						VStack(spacing: 14) {
							ProgressView()
								.controlSize(.large)
							Text("Switching Radio")
								.font(.headline)
						}
						.padding(.horizontal, 28)
						.padding(.vertical, 22)
						.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
					}
				}
			}
			.onChange(of: accessoryManager.radioSwitchFailure) { _, failure in
				if failure != nil { showingSwitchFailure = true }
			}
			.hostedAlert("Radio Not Switched", isPresented: $showingSwitchFailure) {
				Button("OK", role: .cancel) { accessoryManager.radioSwitchFailure = nil }
			} message: {
				Text(accessoryManager.radioSwitchFailure ?? "")
			}
			.navigationTitle("Connect")
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					MeshtasticLogo()
				}
				ToolbarItem(placement: .topBarTrailing) {
					ConnectedDevice(
						deviceConnected: accessoryManager.isConnected,
						name: accessoryManager.activeConnection?.device.shortName ?? "?",
						mqttProxyConnected: accessoryManager.mqttProxyConnected,
						mqttTopic: accessoryManager.mqttManager.topics.first ?? ""
					)
				}
			}
			// Attached to the list (not the connected-device subtree, which unmounts
			// on disconnect) so the confirmation survives a connection state change between
			// the long-press and the user tapping "Shutdown Node?".
			.hostedConfirmation(
				"Are you sure?",
				isPresented: $showingShutdownConfirm,
				titleVisibility: .visible
			) {
				Button("Shutdown Node?", role: .destructive) {
					Task {
						// Resolve the target at confirm time rather than capturing it ahead of the
						// dialog: a cached @Model can fault if the context is recreated (disconnect/
						// reconnect, node switch) while the dialog is up, and reading a faulted model
						// traps. shutdownTarget gates on modelContext != nil and verifies the live
						// node still matches the identity captured when the menu was opened, so the
						// shutdown can't drift to a node connected after the long-press.
						guard let user = Connect.shutdownTarget(for: node, expectedNum: pendingShutdownNodeNum) else {
							Logger.mesh.warning("Shutdown skipped: no live connected node or connection changed")
							return
						}
						do {
							try await accessoryManager.sendShutdown(fromUser: user, toUser: user)
						} catch {
							Logger.mesh.error("Shutdown Failed: \(error)")
						}
					}
				}
			}
			// Attached here for the same reason as the dialog above: the connected-device
			// row unmounts on disconnect, which would tear the sheet down with it.
			.hostedSheet(isPresented: $showingShareContactQR) {
				if let shareContactNode {
					// This menu only ever shows on the connected radio, which is verified by
					// definition.
					ShareContactQRDialog(manuallyVerified: true, node: shareContactNode)
				}
			}
			// On the list, not its row: the list redraws with every packet, and a sheet
			// attached to a row it rebuilds loses its choices mid-edit.
#if os(iOS) && !targetEnvironment(macCatalyst)
			.hostedSheet(isPresented: $showingWidgetsSheet) {
				WidgetsSheet(liveActivities: liveActivities, inventory: widgetInventory)
			}
#endif
		}
		.hostedSheet(item: $firmwareUpdatePlan) { plan in
			switch plan.file.firmwareType {
			case .otaZip:
				NRFDFUSheet(firmwareToFlash: plan.file.localUrl, bootloaderAdvice: plan.bootloaderAdvice, platformioTarget: plan.firmwareTarget)
					.environment(\.firmwareUpdateRadio, plan.radio)
					.trackScreen(.nordicDFUUpdate)
					// An update has to keep running and can't be backed out of mid-transfer, which a page
					// on the cinema screen can't promise; it runs in the app window.
					.hostedWindowOnly()
			case .bin:
				ESP32OTAIntroSheet(binFileURL: plan.file.localUrl)
					.environment(\.firmwareUpdateRadio, plan.radio)
					.trackScreen(.esp32Update)
					.hostedWindowOnly()
			case .uf2:
				// Never planned: the phone only installs DFU zips and OTA bins.
				EmptyView()
			}
		}
		.hostedSheet(isPresented: $showSecurityVersionNag) {
			SecurityVersionNag(minimumSecureVersion: accessoryManager.securityVersion, version: accessoryManager.activeConnection?.device.firmwareVersion ?? "?.?.?")
				.trackScreen(.firmwareSecurityWarning)
				.presentationDetents([.large])
				.presentationDragIndicator(.automatic)
		}
		.onChange(of: self.accessoryManager.state) { _, state in
			if state != .subscribed {
				node = nil
				firmwareUpdateNotice = nil
			}
			refreshConnectedNodeState()
		}
		.hostedSheet(item: $pendingNymeaDevice, onDismiss: {
			updateNymeaDiscovery()
		}) { device in
			WifiProvisioningView(preselectedDevice: device)
				.trackScreen(.wifiProvisioning)
		}
		.onAppear {
			updateNymeaDiscovery()
			refreshConnectedNodeState()
			refreshStoredRadioSetupEntry()
		}
		.onDisappear { nymeaProvisioning.stopDiscovery() }
		// A confirmed connect link for a TCP radio.
		.onReceive(router.$pendingTCPConnection) { connection in
			guard let connection else { return }
			router.pendingTCPConnection = nil
			Task { await connectManually(connection, transportType: .tcp, isSwitchingRadio: $isSwitchingRadio, accessoryManager: accessoryManager, router: router) }
		}
		.onChange(of: scenePhase) { _, _ in updateNymeaDiscovery() }
		.onChange(of: accessoryManager.isConnected) { _, _ in updateNymeaDiscovery() }
		.onChange(of: accessoryManager.isConnecting) { _, _ in updateNymeaDiscovery() }
		// The setup row's stored label follows the radio and the connection's phase. `state`
		// also changes with every node received while the database downloads; those are skipped.
		.onChange(of: accessoryManager.activeDeviceNum) { _, _ in refreshStoredRadioSetupEntry() }
		.onChange(of: accessoryManager.state) { oldState, state in
			if case .retrievingDatabase = oldState, case .retrievingDatabase = state { return }
			refreshStoredRadioSetupEntry()
		}
	}

	/// The cached branding for the currently connected event edition, or nil when on vanilla
	/// firmware or the edition isn't cached yet. Reads from the `@Query` results, so it updates
	/// automatically as the bundled seed / background API refresh populates rows and as the
	/// connected edition changes.
	private var eventFirmware: EventFirmwareEntity? {
		EventFirmwarePresentation.resolve(
			isConnected: accessoryManager.isConnected,
			edition: accessoryManager.firmwareEdition,
			metadata: eventFirmwareEditions,
			deviceFirmwareVersion: accessoryManager.connectedVersion
		)?.info
	}

	/// Starts nymea passive discovery only when the Connect view is foreground-visible
	/// and the app has no primary transport in flight; otherwise stops it.
	private func updateNymeaDiscovery() {
		let canScan = scenePhase == .active
			&& !accessoryManager.isConnected
			&& !accessoryManager.isConnecting
			&& pendingNymeaDevice == nil
			&& !UserDefaults.firstLaunch
		if canScan {
			nymeaProvisioning.startDiscovery()
		} else {
			nymeaProvisioning.stopDiscovery()
		}
	}

	@MainActor
	private func refreshConnectedNodeState() {
		guard let deviceNum = accessoryManager.activeDeviceNum,
		      UserDefaults.preferredPeripheralId.count > 0,
		      accessoryManager.state == .subscribed else {
			firmwareUpdateNotice = nil
			return
		}

		var fetchNodeInfoRequest = FetchDescriptor<NodeInfoEntity>(
			predicate: #Predicate<NodeInfoEntity> { $0.num == deviceNum }
		)
		fetchNodeInfoRequest.fetchLimit = 1

		do {
			node = try context.fetch(fetchNodeInfoRequest).first
		} catch {
			node = nil
			firmwareUpdateNotice = nil
			Logger.data.error("💥 Error fetching node info: \(error.localizedDescription, privacy: .public)")
			return
		}

		refreshFirmwareUpdateNotice()
		if let firmwareVersion = accessoryManager.activeConnection?.device.firmwareVersion, firmwareVersion != "?.?.?" && !firmwareVersion.isEmpty {
			let meetsMinimumVersion = accessoryManager.checkIsVersionSupported(forVersion: accessoryManager.minimumVersion)
			let meetsSecurityVersion = accessoryManager.checkIsVersionSupported(forVersion: accessoryManager.securityVersion)
			showSecurityVersionNag = meetsMinimumVersion && !meetsSecurityVersion
		}
	}

	@MainActor
	private func refreshFirmwareUpdateNotice() {
		firmwareUpdateNotice = FirmwareUpdateNotifier.notice(accessoryManager: accessoryManager)
	}

	/// Downloads the newest stable build if needed, then opens the update screen. Falls back to
	/// the Firmware Updates page when there's no file the phone can install.
	@MainActor
	private func startFirmwareUpdate() async throws {
		guard let plan = FirmwareUpdateNotifier.updatePlan(accessoryManager: accessoryManager) else {
			if let firmwareUpdateNotice {
				openFirmwareUpdateDestination(firmwareUpdateNotice)
			}
			return
		}
		if plan.file.status != .downloaded {
			try await plan.file.download()
		}
		// The download can outlast the connection. If the radio it was for is gone, or another
		// radio is connected now, don't open the update for the wrong one.
		guard accessoryManager.isConnected, accessoryManager.activeDeviceNum == plan.nodeNum else { return }
		firmwareUpdatePlan = plan
	}

	@MainActor
	private func openFirmwareUpdateDestination(_ notice: FirmwareUpdateNotice) {
		guard let url = notice.actionURL else { return }
		if url.scheme == "meshtastic" {
			router.route(url: url)
		} else {
			openURL(url)
		}
	}
	func didDismissSheet() {
		// bleManager.disconnectPeripheral(reconnect: false)
		Task {
			try await accessoryManager.disconnect()
		}
	}
}

/// Inline "Bluetooth is off" row shown in Available Radios when `AccessoryManager
/// .isBluetoothPoweredOff` is true — i.e. the BLE transport's status has settled on
/// `.error(BLETransport.poweredOffStatusMessage)` (see #2161/#2163). The system "Bluetooth is
/// turned off" alert is intentionally suppressed (#2162), so this row is the only in-app
/// signal telling a BLE user why no devices are appearing. Tapping it opens Settings (#2175).
/// Not `private`: `SwiftUIViewSnapshotTests` renders it standalone for `docs/user/bluetooth.md`.
struct BluetoothPoweredOffRow: View {
	@Environment(\.openURL) private var openURL

	var body: some View {
		Button {
			if let url = URL(string: UIApplication.openSettingsURLString) {
				openURL(url)
			}
		} label: {
			HStack(alignment: .top, spacing: 10) {
				Image(systemName: "exclamationmark.triangle.fill")
					.foregroundColor(.orange)
					.accessibilityHidden(true)
				VStack(alignment: .leading, spacing: 2) {
					Text("Bluetooth is off")
						.font(.callout.weight(.semibold))
						.foregroundColor(.primary)
					Text("Turn on Bluetooth in Settings to see nearby radios.")
						.font(.caption)
						.foregroundColor(.secondary)
						.multilineTextAlignment(.leading)
						// Without this, the subtitle competes for space with the icon + Spacer inside
						// the HStack and can get compressed/truncated at larger Dynamic Type sizes
						// instead of wrapping and growing the row — matches FirmwareUpdateConnectNotice.
						.fixedSize(horizontal: false, vertical: true)
				}
				Spacer()
				Image(systemName: "chevron.right")
					.font(.caption)
					.foregroundColor(.secondary)
					.accessibilityHidden(true)
			}
			.padding(.vertical, 6)
		}
		.buttonStyle(.plain)
		.accessibilityElement(children: .combine)
		.accessibilityHint("Opens Settings")
	}
}

struct TransportIcon: View {
	var transportType: TransportType
	@EnvironmentObject var accessoryManager: AccessoryManager
	
	var body: some View {
		let transport = accessoryManager.transportForType(transportType)
		return HStack(spacing: 3.0) {
			if let icon = transport?.type.icon {
				icon
					.font(.title2)
					.foregroundColor(transport?.type == .ble ? Color.accentColor : Color.primary)
			} else {
				Image(systemName: "questionmark")
					.font(.title2)
			}
			Text(transport?.type.rawValue ?? "Unknown".localized)
				.font(.title3)
		}
	}
}

private struct FirmwareUpdateConnectNotice: View {
	let notice: FirmwareUpdateNotice
	/// Downloads the firmware and opens the update screen.
	let onUpdate: () async throws -> Void
	/// Opens Firmware Updates, or the Flasher for radios the phone can't update.
	let onOpen: () -> Void

	@State private var isDownloading = false
	@State private var downloadFailed = false

	var body: some View {
		switch notice.installMethod {
		case .appOTA:
			updateRow
		case .flasher:
			Button(action: onOpen) {
				HStack(alignment: .top, spacing: 12) {
					icon
					text
					Spacer(minLength: 8)
					Image(systemName: "chevron.right")
						.font(.footnote)
						.foregroundColor(.secondary)
						.padding(.top, 4)
						.accessibilityHidden(true)
				}
				.padding(.vertical, 6)
			}
			.buttonStyle(.plain)
			.accessibilityElement(children: .combine)
			.accessibilityHint(notice.accessibilityHint)
		}
	}

	private var updateRow: some View {
		HStack(alignment: .top, spacing: 12) {
			icon
			VStack(alignment: .leading, spacing: 10) {
				text
					.accessibilityElement(children: .combine)
				if downloadFailed {
					Text("Couldn't download the firmware. Check your internet connection and try again.")
						.font(.footnote)
						.foregroundColor(.red)
						.fixedSize(horizontal: false, vertical: true)
				}
				HStack(spacing: 10) {
					Button {
						Task { await update() }
					} label: {
						if isDownloading {
							HStack(spacing: 6) {
								ProgressView()
									.controlSize(.small)
								Text("Downloading")
							}
						} else {
							Text("Update")
						}
					}
					.buttonStyle(.borderedProminent)
					.tint(.accentFill)
					.disabled(isDownloading)
					Button(action: onOpen) {
						Text("Other Versions")
					}
					.buttonStyle(.bordered)
					.accessibilityHint(notice.accessibilityHint)
				}
				.controlSize(.small)
				// Rounded rectangles, not capsules. Bordered styles also keep each tap to its
				// own button; plain buttons in one list row would all fire together.
				.buttonBorderShape(.roundedRectangle(radius: 8))
			}
			Spacer(minLength: 0)
		}
		.padding(.vertical, 6)
	}

	private var icon: some View {
		Image(systemName: FirmwareUpdateNotice.symbolName)
			.font(.title3)
			.foregroundColor(.accentColor)
			.padding(.top, 2)
			.accessibilityHidden(true)
	}

	private var text: some View {
		VStack(alignment: .leading, spacing: 2) {
			Text("Firmware update available")
				.font(.callout)
				.fontWeight(.semibold)
				.foregroundColor(.primary)
			Text(notice.connectMessage)
				.font(.footnote)
				.foregroundColor(.secondary)
				.fixedSize(horizontal: false, vertical: true)
		}
	}

	private func update() async {
		isDownloading = true
		downloadFailed = false
		defer { isDownloading = false }
		do {
			try await onUpdate()
		} catch is CancellationError {
		} catch {
			downloadFailed = true
		}
	}
}

struct ManualConnectionMenu: View {

	@EnvironmentObject var accessoryManager: AccessoryManager
	@EnvironmentObject private var router: Router
	@Environment(\.modelContext) private var context
	@Binding var isSwitchingRadio: Bool

	private struct IterableTransport: Identifiable {
		let id: UUID
		let icon: Image
		let title: String
		let transport: any Transport
	}
	
	private var transports: [IterableTransport]
	
	init(isSwitchingRadio: Binding<Bool>) {
		self._isSwitchingRadio = isSwitchingRadio
		self.transports = AccessoryManager.shared.transports.filter { $0.supportsManualConnection }.map { transport in
			IterableTransport(id: UUID(), icon: transport.type.icon, title: transport.type.rawValue, transport: transport)
		}
	}
	
	@State private var selectedTransport: IterableTransport?
	@State private var showAlert: Bool = false
	@State private var connectionString = ""

	var body: some View {
		Menu {
			ForEach(transports) { transport in
				Button {
					self.selectedTransport = transport
					self.showAlert = true
				} label: {
					Label(title: { Text(transport.title)}, icon: { transport.icon })
				}
			}
		} label: {
			Label("Manual", systemImage: "plus")
		}.hostedFormAlert("Manual connection string", isPresented: $showAlert, presenting: selectedTransport) { selectedTransport in
			// This continues to be quick and dirty. A better system is needed.
			TextField("Enter hostname[:port]", text: $connectionString)
				.keyboardType(.URL)
				.autocapitalization(.none)
				.disableAutocorrection(true)
				.onChange(of: connectionString) { _, newValue in
					// Filter to only allow valid characters for hostname/IP:port
					let allowedCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:")
					let filtered = String(newValue.unicodeScalars.filter { allowedCharacters.contains($0) })
					if filtered != newValue {
						connectionString = filtered
					}
				}
			
			Button("OK", action: {
				if !connectionString.isEmpty {
					Task {
						await connectManually(connectionString, transportType: selectedTransport.transport.type, isSwitchingRadio: $isSwitchingRadio, accessoryManager: accessoryManager, router: router)
					}
				}
			})
		}
	}
}

struct DeviceConnectRow: View {
	@Environment(\.modelContext) private var context
	@EnvironmentObject var accessoryManager: AccessoryManager
	@EnvironmentObject private var router: Router
	let device: Device
	@Binding var isSwitchingRadio: Bool
	
	var body: some View {
		HStack {
			if UserDefaults.preferredPeripheralId == device.id.uuidString {
				Image(systemName: "star.fill")
					.imageScale(.large).foregroundColor(.yellow)
					.padding(.trailing)
			} else {
				Image(systemName: "circle.fill")
					.imageScale(.large).foregroundColor(.gray)
					.padding(.trailing)
			}
			VStack(alignment: .leading) {
				Button(action: {
					if UserDefaults.preferredPeripheralId.count > 0 && device.id.uuidString != UserDefaults.preferredPeripheralId {
						Task {
							await performRadioSwitch(device, isSwitchingRadio: $isSwitchingRadio, accessoryManager: accessoryManager, router: router)
						}
					} else {
						Task {
							try? await accessoryManager.connect(to: device)
						}
					}
				}) {
					Text(device.name).font(.callout)
				}
				// Show transport type
#if !targetEnvironment(macCatalyst)
				HStack(alignment: .center) {
					TransportIcon(transportType: device.transportType)
					if device.isManualConnection && (device.longName != nil || device.shortName != nil) {
						VStack(alignment: .leading) {
							Text("Last seen device:")
							Text("\(String(describing: device))")
						}
					}
				}.padding(.top, 3.0)
#else
				// Different alignment for Mac
				HStack(alignment: .firstTextBaseline) {
					TransportIcon(transportType: device.transportType)
					if device.isManualConnection && (device.longName != nil || device.shortName != nil) {
						Text("Last seen device: \(String(describing: device))")
					}
				}
#endif
			}
			Spacer()
			VStack {
				device.getSignalStrength().map {
					SignalStrengthIndicator(signalStrength: $0)
				}
			}
		}.padding([.bottom, .top])
	}
}

/// Connects to a radio typed in by hand, or named by a connect link: reconnects when it is the
/// preferred radio, otherwise switches to it.
@MainActor
func connectManually(_ connectionString: String, transportType: TransportType, isSwitchingRadio: Binding<Bool>, accessoryManager: AccessoryManager, router: Router) async {
	guard let transport = accessoryManager.transportForType(transportType),
		  let device = transport.device(forManualConnection: connectionString) else {
		Logger.transport.error("🔗 Can't make a \(transportType.rawValue, privacy: .public) connection from \(connectionString, privacy: .private)")
		return
	}
	if UserDefaults.preferredPeripheralId == device.id.uuidString {
		try? await transport.manuallyConnect(toDevice: device)
	} else {
		await performRadioSwitch(device, isSwitchingRadio: isSwitchingRadio, accessoryManager: accessoryManager, router: router)
	}
}

@MainActor
func performRadioSwitch(_ device: Device, isSwitchingRadio: Binding<Bool>, accessoryManager: AccessoryManager, router: Router) async {
	isSwitchingRadio.wrappedValue = true

	await switchToDevice(
		device,
		accessoryManager: accessoryManager,
		appState: accessoryManager.appState,
		router: router,
		onRestoreComplete: {
			isSwitchingRadio.wrappedValue = false
		}
	)
}

// The caller resolves `currentNodeNum` BEFORE starting its switch flow. Re-deriving it
// here broke after the switch began writing the target's num into preferredPeripheralNum
// up front and disconnect nils activeDeviceNum — the "current" node resolved to the
// target and the backup was silently skipped on every switch, losing everything written
// since the previous backup.
/// Returns false when the current radio's data needed a backup and it failed. Callers clear the
/// store next, so they stop instead: the clear would delete that radio's messages for good.
@MainActor
@discardableResult
func backupCurrentDatabase(forTargetNode targetNodeNum: Int64?, currentNodeNum: Int64?, accessoryManager: AccessoryManager) async -> Bool {
	let currentNodeName = currentNodeNum.flatMap { num in
		accessoryManager.devices.first(where: { $0.num == num })?.longName
	}

	await MeshPackets.shared.flushDebouncedSaves()
	try? accessoryManager.context.save()

	if let currentNodeNum, currentNodeNum != targetNodeNum {
		Logger.backup.info("💾 Creating backup for current node \(currentNodeNum) before restore")
		let backupResult = await NodeBackupManager.shared.createBackup(
			forNode: currentNodeNum,
			deviceId: accessoryManager.connectedDeviceId,
			nodeName: currentNodeName
		)
		switch backupResult {
		case .success(let entry):
			Logger.backup.info("💾 Backup created: \(entry.fileSize) bytes for node \(currentNodeNum)")
		case .skipped(let reason):
			Logger.backup.error("💾 Backup failed: \(reason, privacy: .public)")
			return false
		case .noBackupFound:
			break
		}
	} else if currentNodeNum == targetNodeNum {
		Logger.backup.info("💾 Skipping current backup because target backup is for the active node")
	} else {
		Logger.backup.warning("💾 No current node num — skipping backup")
	}
	return true
}

/// The current radio's data could not be backed up, so nothing was cleared.
struct RadioSwitchBackupError: LocalizedError {
	var errorDescription: String? {
		String(localized: "This radio's messages and nodes could not be backed up, so nothing was deleted.")
	}
}

@MainActor
func backupCurrentAndRestoreDatabase(
	forNode targetNodeNum: Int64?,
	currentNodeNum: Int64?,
	accessoryManager: AccessoryManager,
	appState: AppState,
	router: Router,
	selectedTab: NavigationState.Tab,
	disconnectCurrentDevice: Bool = false
) async throws -> NodeBackupResult {
	guard await backupCurrentDatabase(forTargetNode: targetNodeNum, currentNodeNum: currentNodeNum, accessoryManager: accessoryManager) else {
		throw RadioSwitchBackupError()
	}

	if disconnectCurrentDevice, accessoryManager.allowDisconnect {
		Logger.backup.info("💾 Disconnecting current device before restore")
		try? await accessoryManager.disconnect()
	}

	// Every window drops the detail views that are about to point at a destroyed
	// store. Only the window that started the switch changes tab.
	appState.sceneRouters.popAllStacks()
	router.popAllStacks()
	router.selectedTab = selectedTab

	// Unmount every @Query holder (the gate replaces the tree AND the query-owning wrappers —
	// see ContentView.gatedContent / EventFirmwareTintScope) before touching the store. Stale
	// subscriptions process store-change notifications from ANY SwiftData save in the process
	// (TipKit's internal store saves on background queues) against the swapped-out container —
	// the switch-nodes SIGTRAP, Datadog 324bff02-6b22-11f1.
	//
	// Sequencing is load-bearing, learned from on-device crash reports:
	// 1. Settle FIRST with the tree intact, so the confirmation dialog's dismissal animation
	//    finishes — flipping mid-dismissal produced dead-view SIGTRAPs in UIKit/CA commits.
	// 2. Flip WITHOUT animation: animated List removal goes through UICollectionView batch
	//    updates, which assert ("attempt to delete item…") when the data churns mid-flight;
	//    non-animated replacement reloads instead.
	// 3. Settle again so the unmount commits before the store work begins.
	try? await Task.sleep(for: .milliseconds(350))
	var gateTransaction = Transaction()
	gateTransaction.disablesAnimations = true
	withTransaction(gateTransaction) { appState.isDatabaseResetting = true }
	defer {
		var dropTransaction = Transaction()
		dropTransaction.disablesAnimations = true
		withTransaction(dropTransaction) { appState.isDatabaseResetting = false }
	}
	await Task.yield()
	try? await Task.sleep(for: .milliseconds(300))

	await MeshPackets.shared.flushDebouncedSaves()

	// The clear is unconditional and IN PLACE, on the one process-lifetime container — a
	// switch must NEVER dump the new radio's nodes on top of the old radio's (nodes have no
	// owner column; the store is global). Deliberately NO repointToFreshContainer here:
	// replacing the container mints an immortal stale observer bridge — SwiftUI's
	// _SwiftData_SwiftUI bridges unregister from NotificationCenter only on dealloc and stay
	// retained after any amount of unmounting, so the next save's synchronous callout traps
	// in SwiftData (caught live in lldb: restore saves, and post-swap dump saves, on any
	// thread, gate up or down — every container-replacement variant died there). Keeping the
	// container's identity means every observer processes every save against the store it
	// actually belongs to. The mounted-view hazard that container recreation was introduced
	// for (#1922's "destroyed by ModelContext.reset") is covered by the reset gate above —
	// nothing is mounted during the clear — plus the databaseResetID remount below.
	let cleared = await MeshPackets.shared.clearDatabase(includeRoutes: false)
	if !cleared {
		// The per-model clear aborted part-way (e.g. a relationship constraint failed a batch
		// delete). A half-cleared store MUST NOT receive the next radio's dump, so escalate:
		// destroy the store files and reopen a guaranteed-empty container. This rare path
		// does replace the container (accepting the stale-bridge risk) because proceeding on
		// a half-cleared store is how one radio's nodes bleed into another's session.
		Logger.backup.error("💾 clearDatabase failed — escalating to store destruction before the switch")
		PersistenceController.shared.destroyStoreAndRecreateContainer()
		// destroy… already recreated the container; rebind rather than repoint so the
		// escalation recreates exactly once (every recreation mints a potential stale
		// observer bridge).
		accessoryManager.rebindToCurrentContainer()
	}

	// The restore imports the backup's object graph into the SAME live container. With no
	// resolvable target node (first connect to a never-seen radio) there is no backup, and
	// the radio populates the now-empty store fresh.
	let restoreResult: NodeBackupResult
	if let targetNodeNum {
		restoreResult = await NodeBackupManager.shared.restoreFromBackup(
			forNode: targetNodeNum,
			into: PersistenceController.shared.container
		)
	} else {
		restoreResult = .noBackupFound
	}

	// The clear ran on the MeshPackets context and the restore imported through a separate
	// liveContext, neither of which the UI's main context observes — and a batch delete sends
	// no change notification, so the existing @Query views keep their previously-fetched
	// results (the previous node's nodes/pins linger; e.g. switching back to a local node
	// still shows the other node's map pins). Bumping databaseResetID re-identifies the root
	// view, forcing every @Query to re-execute its fetch and return only the restored data.
	appState.databaseResetID = UUID()

	return restoreResult
}

// MARK: - Node Switch Helper

/// Handles the full node-switch lifecycle: backup, clear, restore, connect.
///
/// Flow:
/// 1. Capture current node number
/// 2. Flush pending writes
/// 3. Create backup of current node's database (full SQLite file copy); stop here if it fails
/// 4. Disconnect from current device
/// 5. Clear database via MeshPackets actor (empties @Query results safely)
/// 6. Swap database files and recreate ModelContainer (full restore)
/// 7. Trigger UI reset so views rebind to the new container
/// 8. Connect to new device (radio sends updates on top of restored data)
@MainActor
func switchToDevice(
	_ device: Device,
	accessoryManager: AccessoryManager,
	appState: AppState,
	router: Router,
	onRestoreComplete: (@MainActor () -> Void)? = nil
) async {
	let resolvedTargetNodeNum = await NodeBackupManager.shared.resolveNodeNum(forPeripheralId: device.id.uuidString)
	let targetNodeNum = device.num ?? resolvedTargetNodeNum
	let currentNodeNum = accessoryManager.activeDeviceNum ?? {
		let num = Int64(UserDefaults.preferredPeripheralNum)
		return num > 0 ? num : nil
	}()
	Logger.backup.info("💾 Node switch — current: \(currentNodeNum.map { String($0) } ?? "nil", privacy: .public), target: \(targetNodeNum.map { String($0) } ?? "unknown", privacy: .public)")

	// The user's explicit choice IS the new preferred radio — record it at switch
	// initiation, not only deep in the connect flow (Step 5 writes it again on success).
	// When it moved only on a fully-successful connect, any failed switch left the OLD
	// preferred in place, so the error-path auto-reconnect bounced back to the previous
	// radio instead of retrying the node the user asked for — and that reconnect
	// (a plain connect, no clear) dumped the previous radio's nodes on top of the target's
	// freshly restored database. The node num moves with it (0 = unknown for a never-seen
	// radio) so nothing keyed on the num keeps pointing at the abandoned node.
	let previousPeripheralId = UserDefaults.preferredPeripheralId
	let previousPeripheralNum = UserDefaults.preferredPeripheralNum
	UserDefaults.preferredPeripheralId = device.id.uuidString
	UserDefaults.preferredPeripheralNum = Int(targetNodeNum ?? 0)

	// Mark the switch in flight so the disconnect's teardown doesn't re-arm discovery and
	// auto-connect can't launch a second connect + node dump while the store is mid-reset.
	accessoryManager.isSwitchingDevices = true
	defer {
		accessoryManager.isSwitchingDevices = false
		// closeConnection suppressed its usual discovery restart during the switch; if the
		// switch's connect didn't succeed, restart discovery now so devices reappear.
		if !accessoryManager.isConnected {
			accessoryManager.startDiscovery()
		}
	}

	// Back up, disconnect, clear (always) and restore (when the target has a backup). The clear
	// runs even when the target node number is unknown — a switch to a never-seen radio
	// previously skipped it and dumped the new radio's nodes on top of the old radio's data.
	// The backup comes before the disconnect so a failed one leaves the user where they were.
	let restoreResult: NodeBackupResult
	do {
		restoreResult = try await backupCurrentAndRestoreDatabase(
			forNode: targetNodeNum,
			currentNodeNum: currentNodeNum,
			accessoryManager: accessoryManager,
			appState: appState,
			router: router,
			selectedTab: .connect,
			disconnectCurrentDevice: true
		)
	} catch {
		Logger.backup.error("💾 Switch stopped before clearing: \(error.localizedDescription, privacy: .public)")
		UserDefaults.preferredPeripheralId = previousPeripheralId
		UserDefaults.preferredPeripheralNum = previousPeripheralNum
		accessoryManager.radioSwitchFailure = error.localizedDescription
		onRestoreComplete?()
		return
	}
	switch restoreResult {
	case .success:
		Logger.backup.info("💾 Backup restored for target node \(targetNodeNum.map { String($0) } ?? "?", privacy: .public)")
	case .skipped(let reason):
		Logger.backup.warning("💾 Restore skipped: \(reason, privacy: .public)")
	case .noBackupFound:
		Logger.backup.info("💾 No backup for target node \(targetNodeNum.map { String($0) } ?? "unknown", privacy: .public) — radio will populate fresh data")
	}

	onRestoreComplete?()

	// 8. Clear notifications and connect to new device
	clearNotifications()
	do {
		try await accessoryManager.connect(to: device, refreshDeviceHardwareFromAPI: true)
		Logger.backup.info("💾 Connected to target device successfully")
	} catch {
		Logger.backup.error("💾 Failed to connect to target: \(error.localizedDescription, privacy: .public)")
	}
}

// MARK: - Nymea (mPWRD-OS) discovery row

/// A row representing a discovered nymea-networkmanager device that needs Wi-Fi
/// provisioning. Tapping it begins the provisioning workflow targeted at the device.
struct NymeaDeviceConnectRow: View {
	let device: NymeaDiscoveredDevice
	let onSelect: () -> Void

	var body: some View {
		HStack {
			Image(systemName: "circle.fill")
				.foregroundColor(.gray)
			VStack(alignment: .leading) {
				Text(device.name).font(.callout)
				HStack(alignment: .center) {
					Image(systemName: "wifi.router")
						.foregroundColor(.accentColor)
					Text("Wi-Fi Setup")
						.font(.caption)
						.foregroundColor(.secondary)
				}.padding(.top, 3.0)
			}
			Spacer()
			SignalStrengthIndicator(signalStrength: rssiToSignalStrength(device.rssi))
		}
		.padding([.bottom, .top])
		.contentShape(Rectangle())
		.onTapGesture { onSelect() }
		.accessibilityElement(children: .combine)
		.accessibilityLabel(device.name)
		.accessibilityValue("\(String(localized: "Wi-Fi Setup")), \(signalStrengthAccessibilityDescription)")
		.accessibilityAddTraits(.isButton)
		.accessibilityAction {
			onSelect()
		}
	}

	private func rssiToSignalStrength(_ rssi: Int) -> BLESignalStrength {
		switch rssi {
		case ..<(-80): return .weak
		case -80 ..< -65: return .normal
		default: return .strong
		}
	}

	/// Mirrors `SignalStrengthIndicator.accessibilityDescription`. Combining this row into a
	/// single accessibility element (for the tap-gesture trait fix) replaces, rather than
	/// appends to, the indicator's own `.accessibilityValue` — so its "Signal strength
	/// weak/normal/strong" announcement has to be folded in here or VoiceOver users lose it.
	private var signalStrengthAccessibilityDescription: String {
		switch rssiToSignalStrength(device.rssi) {
		case .weak: return String(localized: "Signal strength weak")
		case .normal: return String(localized: "Signal strength normal")
		case .strong: return String(localized: "Signal strength strong")
		}
	}
}
