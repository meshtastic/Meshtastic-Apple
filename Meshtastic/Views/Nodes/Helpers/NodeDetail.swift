/*
 Abstract:
 A view showing the details for a node.
 */

import SwiftUI
import Foundation
import WeatherKit
import MapKit
import CoreLocation
import OSLog
@preconcurrency import SwiftData
import MeshtasticProtobufs

extension NSNotification.Name {
	static let nodeLogAvailabilityDidChange = NSNotification.Name("nodeLogAvailabilityDidChange")
}

private struct NodeDetailLogAvailability {
	var hasDeviceMetrics = false
	var hasPositions = false
	var hasEnvironmentMetrics = false
	var hasAirQualityMetrics = false
	var hasTraceRoutes = false
	var hasPowerMetrics = false
	var hasDetectionSensorMetrics = false
	var hasPax = false
}

struct NodeDetail: View {

	/// One row of the node's trust state: a green glyph, what it is, and how it was earned.
	@ViewBuilder
	private func trustRow(icon: AnyView, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
		HStack {
			Label { Text(title) } icon: { icon }
			Spacer()
			Text(detail)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.trailing)
		}
		.accessibilityElement(children: .combine)
	}
	private let gridItemLayout = Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)
	private static let relativeFormatter: RelativeDateTimeFormatter = {
		let formatter = RelativeDateTimeFormatter()
		formatter.unitsStyle = .full
		return formatter
	}()
	var modemPreset: ModemPresets = ModemPresets(
		rawValue: UserDefaults.modemPreset
	) ?? ModemPresets.longFast
	@Environment(\.modelContext) private var context
	@EnvironmentObject var accessoryManager: AccessoryManager
	@EnvironmentObject var router: Router
	@State private var showingShutdownConfirm: Bool = false
	@State private var showingRebootConfirm: Bool = false
	@State private var showingRemoteShell = false
	@State private var dateFormatRelative: Bool = true
	@Bindable	var node: NodeInfoEntity
	private let nodeNum: Int64
	@Query private var users: [UserEntity]
	private let showMapLink: Bool
	@State private var latestPosition: PositionEntity?
	@State private var latestDeviceMetrics: TelemetryEntity?
	@State private var latestEnvironmentMetrics: TelemetryEntity?
	@State private var latestAirQualityMetrics: TelemetryEntity?
	@State private var airQualityNowCastAQI: Int?
	@State private var latestPowerMetrics: TelemetryEntity?
	@State private var latestHostMetrics: TelemetryEntity?
	@State private var logAvailability = NodeDetailLogAvailability()
	@State private var showingShareContactQR = false
	@State private var deviceModelFullScreen: DeviceModelFullScreenRequest?
	@State private var deviceModelInSpace: DeviceModelFullScreenRequest?
	/// Pushed by a tap on the node's Telemetry widget; a link to the plain details closes it.
	@State private var widgetLog: NodeMetricsLog?

	init(node: NodeInfoEntity, nodeNum: Int64, showMapLink: Bool = true) {
		self.node = node
		self.nodeNum = nodeNum
		self.showMapLink = showMapLink
		_users = Query(filter: #Predicate<UserEntity> { $0.num == nodeNum })
	}

	/// The currently BLE-connected (or remotely administered) node, derived reactively
	/// from accessoryManager.activeDeviceNum so it stays current if the connection changes.
	private var connectedNode: NodeInfoEntity? {
		guard let num = accessoryManager.activeDeviceNum else { return nil }
		return getNodeInfo(id: num, context: context)
	}
	/// Resolve the current user independently of `node.user`. A node detail can remain in a
	/// navigation stack after a store reset, where that relationship can retain faulted backing
	/// data even though the user query has already removed the deleted row.
	private var currentUser: UserEntity? {
		guard let user = users.first,
			user.modelContext != nil,
			!user.isDeleted
		else { return nil }
		return user
	}
	private var connectedUser: UserEntity? {
		guard let num = accessoryManager.activeDeviceNum else { return nil }
		let descriptor = FetchDescriptor<UserEntity>(predicate: #Predicate { $0.num == num })
		guard let user = try? context.fetch(descriptor).first,
			user.modelContext != nil,
			!user.isDeleted
		else { return nil }
		return user
	}
	private var shareContactNode: NodeInfo {
		var shareNode = NodeInfo()
		shareNode.num = UInt32(nodeNum)
		if let currentUser {
			shareNode.user = currentUser.toProto()
		}
		return shareNode
	}
	private var administrationUserPair: (fromUser: UserEntity, toUser: UserEntity)? {
		guard let fromUser = connectedUser,
			  let toUser = currentUser else {
			return nil
		}
		return (fromUser, toUser)
	}
	/// The status row opens the status message editor for the connected node, or for a remote
	/// node we have successfully administered before. Firmware 2.8+ in both cases: the
	/// connected node via `supportsStatusMessage`, a remote target additionally via its own
	/// reported metadata (permissive when unknown, matching the house capability gates).
	private var canEditStatusMessage: Bool {
		guard accessoryManager.supportsStatusMessage else { return false }
		if accessoryManager.activeDeviceNum == nodeNum { return true }
		return node.hasBeenAdministered && node.firmwareSupportsStatusMessage
	}
	@State var showingCompassSheet = false
	@State private var showingMeshView = false
	@State private var nodeForDisplayNameEdit: NodeInfoEntity?
	@State private var nodeForStatusMessageEdit: NodeInfoEntity?
	/// Bumped whenever a local display name is set/cleared to force this view to re-render —
	/// NodeDisplayNameStore is plain UserDefaults, not a SwiftData/@Bindable property, so nothing
	/// else here would pick up the change.
	@State private var displayNameRefresh = 0

	var body: some View {
		if node.modelContext != nil, !node.isDeleted {
			ScrollViewReader { scrollView in
				Color.clear
					.frame(height: 0) // Ensure it has no height
					.id("topOfList")
					nodeDetailList
						.hostedSheet(isPresented: $showingCompassSheet) {
							CompassView(waypointLocation: latestPosition?.nodeCoordinate ?? nil, waypointLongName: currentUser?.displayLongName, waypointShortName: currentUser?.shortName, color: Color(UIColor(hex: UInt32(nodeNum))), showsCloseButton: true)
						}
						#if os(iOS) && !targetEnvironment(macCatalyst)
						.fullScreenCover(isPresented: $showingMeshView) {
							MeshView(node: node)
						}
						#endif
						.hostedSheet(isPresented: $showingShareContactQR) {
							ShareContactQRDialog(
								manuallyVerified: nodeNum == accessoryManager.activeDeviceNum,
								node: shareContactNode
							)
						}
						.displayNameAlert(node: $nodeForDisplayNameEdit)
						.statusMessageAlert(node: $nodeForStatusMessageEdit)
					.onReceive(NotificationCenter.default.publisher(for: NodeDisplayNameStore.didChangeNotification)) { notification in
						// Scoped to this node: the notification's object is unconditionally `nil`
						// otherwise, and `displayNameRefresh` drives `.id()` below (which recreates
						// the list and re-triggers its scroll-to-top onAppear) -- renaming an
						// unrelated node elsewhere must not yank this detail view back to the top.
						guard notification.object as? Int64 == nodeNum else { return }
						displayNameRefresh += 1
					}
					.onAppear {
						refreshNodeSummary()
						scrollView.scrollTo("topOfList", anchor: .top)
					}
						.onChange(of: node.lastHeard) {
							refreshNodeSummary()
						}
						.onReceive(NotificationCenter.default.publisher(for: .nodeLogAvailabilityDidChange)) { notification in
							guard notification.object as? Int64 == nodeNum else { return }
							refreshNodeSummary()
						}
						.task(id: latestAirQualityMetrics != nil) {
							// The NowCast moves at each clock hour even with no new reading, so recompute it then.
							guard latestAirQualityMetrics != nil else { return }
							while !Task.isCancelled {
								let now = Date()
								let wait = EPAAirQuality.nextHourBoundary(after: now).timeIntervalSince(now) + 1
								try? await Task.sleep(for: .seconds(wait))
								guard !Task.isCancelled, node.modelContext != nil, !node.isDeleted else { return }
								airQualityNowCastAQI = node.airQualityNowCastAQI
							}
						}
						.contentMargins(.top, 0, for: .scrollContent)
					.navigationTitle(String((currentUser?.displayLongName ?? "Unknown".localized).addingVariationSelectors))
					.navigationBarTitleDisplayMode(.inline)
					.navigationDestination(item: $widgetLog) { log in
						switch log {
						case .environment: EnvironmentMetricsLog(node: node)
						case .airQuality: AirQualityMetricsLog(node: node)
						case .power: PowerMetricsLog(node: node)
						}
					}
					.onChange(of: router.metricsLogRequest, initial: true) { _, request in
						guard let request, request.nodeNum == nodeNum else { return }
						router.metricsLogRequest = nil
						widgetLog = request.log
					}
					.id(displayNameRefresh)
			}
		} else {
			// Node was deleted or detached (e.g. after a database reset / node switch).
			// Reading any attribute on a faulted @Model traps during render, so render
			// nothing — the navigation stack pops this detail as its data source updates.
			Color.clear
		}
	}

	@ViewBuilder
	private var nodeDetailList: some View {
		List {
			NodeInfoItem(nodeNum: nodeNum, liveScreen: liveScreen)
				.id(nodeNum)
			nodeSection
			environmentSection
			airQualitySection
			powerSection
			hostSection
			logsSection
			actionsSection
			administrationSection
		}
		.listStyle(.insetGrouped)
		// The 3D model opens full screen from here rather than from its row: a sheet on a list row is
		// rebuilt whenever the list rebuilds the row, which it does every few seconds.
		.environment(\.presentDeviceModelFullScreen) { request in
			if request.inSpace {
				deviceModelInSpace = request
			} else {
				deviceModelFullScreen = request
			}
		}
		// A sheet in a window; on the cinema's screen, where sheets never show, a pushed page.
		.hostedSheet(item: $deviceModelFullScreen) { request in
			if #available(iOS 18.0, macCatalyst 18.0, *) {
				DeviceModelFullScreen(request: request, liveScreen: liveScreen)
			}
		}
		// Here rather than on the Remote Shell row, so a reconnect that hides the row doesn't
		// close the shell.
		.hostedFullScreenCover(isPresented: $showingRemoteShell) {
			RemoteShellView(
				nodeNum: nodeNum,
				nodeName: currentUser?.displayLongName ?? nodeNum.toHex(),
				accessoryManager: accessoryManager
			)
		}
		#if os(iOS) && !targetEnvironment(macCatalyst)
		.fullScreenCover(item: $deviceModelInSpace) { request in
			if #available(iOS 18.0, *) {
				DeviceModelARView(request: request, liveScreen: liveScreen)
			}
		}
		#endif
	}

	/// Show the radio's live screen on its 3D model. Screen mirroring only works over the local
	/// connection, so only for the connected radio, while connected, when it reports a display.
	private var liveScreen: Bool {
		nodeNum == accessoryManager.activeDeviceNum && accessoryManager.isConnected && node.metadata?.hasDisplay == true
	}

	// MARK: - Node Section

	@ViewBuilder
	private var nodeSection: some View {
		Section("Node") {
			HStack(alignment: .center) {
				Spacer()
				CircleText(
					text: currentUser?.shortName ?? "?",
					color: Color(UIColor(hex: UInt32(nodeNum))),
					circleSize: 75
				)
				if node.snr != 0 && !node.viaMqtt && node.hopsAway == 0 {
					Spacer()
					VStack {
						let signalStrength = getLoRaSignalStrength(snr: node.snr, rssi: node.rssi, preset: modemPreset, noiseFloor: connectedNode?.recentNoiseFloor)
						LoRaSignalStrengthIndicator(signalStrength: signalStrength)
						Text("Signal \(signalStrength.description)").font(.footnote)
						Text("SNR \(String(format: "%.2f", node.snr))dB")
							.foregroundColor(signalStrength.color)
							.font(.caption)
						Text("RSSI \(node.rssi)dB")
							.foregroundColor(getRssiColor(rssi: node.rssi))
							.font(.caption)
					}
					.accessibilityElement(children: .combine)
				}
				if latestDeviceMetrics != nil {
					Spacer()
					BatteryGauge(node: node)
				}
				Spacer()
			}
			.accessibilityElement(children: .combine)
			.listRowSeparator(.hidden)
			if let user = currentUser {
				if !user.keyMatch {
					Label {
						VStack(alignment: .leading) {
							Text("Public Key Mismatch")
								.font(.title3)
								.foregroundStyle(.red)
							Text("Verify who you are messaging with by comparing public keys in person or over the phone. The most recent public key for this node does not match the previously recorded key. You can delete the node and let it exchange keys again if the key change was due to a factory reset or other intentional action but this also may indicate a more serious security problem.")
								.foregroundStyle(.secondary)
								.font(.callout)
						}
						.accessibilityElement(children: .combine)
					} icon: {
						Image(systemName: "key.slash.fill")
							.symbolRenderingMode(.multicolor)
							.foregroundStyle(.red)
					}
				}
			}
			// Local-only display name shown instead of the device long name. Never leaves this
			// device (not sent over the mesh, not exported/shared) — see NodeDisplayNameStore.
			Button {
				nodeForDisplayNameEdit = node
			} label: {
				HStack {
					Label {
						Text("Name")
					} icon: {
						Image(systemName: "person.crop.circle")
							.symbolRenderingMode(.hierarchical)
					}
					Spacer()
					Text(currentUser?.displayLongName ?? "—")
						.foregroundStyle(.secondary)
						.lineLimit(1)
				}
			}
			.accessibilityElement(children: .combine)
			// When a local display name hides the node's real broadcast long name, show the real
			// one too so it can still be seen without clearing the display name (#2604).
			if let longName = currentUser?.longNameHiddenByDisplayName {
				HStack {
					Label {
						Text("Long Name")
					} icon: {
						Image(systemName: "person.wave.2")
							.symbolRenderingMode(.hierarchical)
					}
					Spacer()
					Text(longName.addingVariationSelectors)
						.foregroundStyle(.secondary)
						.lineLimit(1)
						.textSelection(.enabled)
				}
				.accessibilityElement(children: .combine)
			}
			HStack {
				Label {
					Text("Node Number")
				} icon: {
					Image(systemName: "number")
						.symbolRenderingMode(.hierarchical)
				}
				Spacer()
				Text(String(nodeNum))
					.textSelection(.enabled)
			}
			.accessibilityElement(children: .combine)
			HStack {
				Label {
					Text("User Id")
				} icon: {
					Image(systemName: "person")
						.symbolRenderingMode(.multicolor)
				}
				Spacer()
				Text(nodeNum.toHex())
					.textSelection(.enabled)
			}
			.accessibilityElement(children: .combine)
			// One trust row, the strongest that applies, resolved the same way the node list
			// resolves its glyph — showing both at once said the node was vouched for twice.
			// Affirmative only: a node that has earned none of these gets no row.
			if nodeNum == accessoryManager.activeDeviceNum {
				// You hold this radio, so neither of the other two describes it: you did not
				// meet yourself in person, and its signature is not what makes it trusted.
				trustRow(
					icon: AnyView(VerifiedContactIcon.image.foregroundColor(.green)),
					title: "Connected node",
					detail: "This is your radio"
				)
			} else if node.isKeyManuallyVerified {
				trustRow(
					icon: AnyView(VerifiedContactIcon.image.foregroundColor(.green)),
					title: "Verified contact",
					detail: "Verified in person"
				)
			} else if node.hasXeddsaSigned {
				// NodeInfo is itself a signed broadcast, so the node's identity is verified by
				// extension when the radio accepts the signature.
				trustRow(
					icon: AnyView(SignedNodeIcon.image.foregroundColor(.green)),
					title: "Signed node",
					detail: "Verified by the radio"
				)
			}
			if let user = currentUser, user.keyMatch {
				let publicKey = nodeNum == accessoryManager.activeDeviceNum
				? node.securityConfig?.publicKey?.base64EncodedString() ?? ""
				: user.publicKey?.base64EncodedString() ?? ""
				if publicKey.isEmpty {
					// Nodes we have only heard packets from have no key on file. Matches the yellow
					// open lock the node list shows, rather than a green lock over an empty key.
					Label {
						VStack(alignment: .leading) {
							Text("No Public Key")
							Text("This node has not shared a public key, so direct messages to it cannot be sent. Exchange User Info asks for one.")
								.foregroundStyle(.secondary)
								.font(.callout)
						}
						.accessibilityElement(children: .combine)
					} icon: {
						Image(systemName: "lock.open.fill")
							.foregroundColor(.yellow)
					}
				} else {
					HStack {
						Label {
							Text("Public Key")
						} icon: {
							Image(systemName: "lock.fill")
								.foregroundColor(.green)
						}
						Spacer()
						Button(action: {
							UIPasteboard.general.string = publicKey
						}) {
							HStack {
								Image(systemName: "key.horizontal.fill")
								Text("Copy")
							}
						}
					}
					.accessibilityElement(children: .combine)
				}
			}
			if let metadata = node.metadata {
				HStack {
					Label {
						Text("Firmware Version")
					} icon: {
						Image(systemName: "memorychip")
							.symbolRenderingMode(.multicolor)
					}
					Spacer()
					Text(metadata.firmwareVersion ?? "Unknown".localized)
				}
				.accessibilityElement(children: .combine)
			}
			if let role = currentUser?.role, let deviceRole = DeviceRoles(rawValue: Int(role)) {
				HStack {
					Label {
						Text("Role")
					} icon: {
						Image(systemName: deviceRole.systemName)
							.symbolRenderingMode(.multicolor)
					}
					Spacer()
					Text(deviceRole.name)
				}
				.accessibilityElement(children: .combine)
			}
			// User-authored status broadcast by the node. Untrusted free text — rendered
			// verbatim as plain text, never markup. `Text(_: String)` does not parse markdown.
			// Detail has more room than the cards (design#115), so it shows the full
			// status rather than the 2-line card clamp — but still capped so a remote
			// node broadcasting newline-laden text (the 80-byte cap is only enforced on
			// the local save path) can't grow the row without bound.
			// For the connected node or an administered node the row is a button that opens
			// the same status editor as the node list context menu, and it stays visible
			// (with an em-dash) when no status is set. Read-only otherwise, and omitted
			// entirely when empty (no placeholder).
			if canEditStatusMessage {
				Button {
					nodeForStatusMessageEdit = node
				} label: {
					HStack(alignment: .top) {
						Label {
							Text("Status Message")
						} icon: {
							Image(systemName: NodeStatusStyle.glyph)
								.symbolRenderingMode(.hierarchical)
						}
						Spacer()
						Text(node.statusMessageDisplay ?? "—")
							.foregroundStyle(.secondary)
							.multilineTextAlignment(.trailing)
							.lineLimit(6)
					}
				}
				.accessibilityElement(children: .combine)
			} else if let status = node.statusMessageDisplay {
				HStack(alignment: .top) {
					Label {
						Text("Status Message")
					} icon: {
						Image(systemName: NodeStatusStyle.glyph)
							.symbolRenderingMode(.hierarchical)
					}
					Spacer()
					Text(status)
						.multilineTextAlignment(.trailing)
						.lineLimit(6)
						.textSelection(.enabled)
				}
				.accessibilityElement(children: .combine)
			}
			if currentUser?.unmessagable ?? false {
				HStack {
					Label {
						Text("Messaging")
					} icon: {
						Image(systemName: "iphone.slash")
							.symbolRenderingMode(.multicolor)
					}
					Spacer()
					Text("Unmonitored")
				}
				.accessibilityElement(children: .combine)
			}
				if let dm = latestDeviceMetrics, let uptimeSeconds = dm.uptimeSeconds {
					HStack {
						Label {
							Text("\("Uptime".localized)")
					} icon: {
						Image(systemName: "checkmark.circle.fill")
							.foregroundColor(.green)
							.symbolRenderingMode(.hierarchical)
					}
					Spacer()
					let now = Date.now
					let later = now + TimeInterval(uptimeSeconds)
					let uptime = (now..<later).formatted(.components(style: .narrow))
					Text(uptime)
						.textSelection(.enabled)
				}
				.accessibilityElement(children: .combine)
			}
			if let firstHeard = node.firstHeard, firstHeard.timeIntervalSince1970 > 0 && firstHeard < Calendar.current.date(byAdding: .year, value: 1, to: Date())! {
				HStack {
					Label {
						Text("First heard")
					} icon: {
						Image(systemName: "clock")
							.symbolRenderingMode(.multicolor)
					}
					Spacer()
					if dateFormatRelative, let text = Self.relativeFormatter.string(for: firstHeard) {
						Text(text)
							.textSelection(.enabled)
					} else {
						Text(firstHeard.formatted())
							.textSelection(.enabled)
					}
				}
				.accessibilityElement(children: .combine)
				.onTapGesture {
					dateFormatRelative.toggle()
				}
				.accessibilityAddTraits(.isButton)
				.accessibilityAction {
					dateFormatRelative.toggle()
				}
			}
			if let lastHeard = node.lastHeard, lastHeard.timeIntervalSince1970 > 0 && lastHeard < Calendar.current.date(byAdding: .year, value: 1, to: Date())! {
				HStack {
					Label {
						Text("Last heard")
					} icon: {
						Image(systemName: "clock.arrow.circlepath")
							.symbolRenderingMode(.multicolor)
					}
					Spacer()
					if dateFormatRelative, let text = Self.relativeFormatter.string(for: lastHeard) {
						if lastHeard.formatted() != "Unknown Age".localized {
							Text(text)
								.textSelection(.enabled)
						}
					} else {
						Text(lastHeard.formatted())
							.textSelection(.enabled)
					}
				}
				.accessibilityElement(children: .combine)
				.onTapGesture {
					dateFormatRelative.toggle()
				}
				.accessibilityAddTraits(.isButton)
				.accessibilityAction {
					dateFormatRelative.toggle()
				}
			}
			if node.isUnheardOnCurrentLora {
				Label {
					Text(UnheardOnCurrentLora.label)
				} icon: {
					Image(systemName: UnheardOnCurrentLora.systemImage)
						.foregroundStyle(.secondary)
						.accessibilityHidden(true)
				}
			}
		}
	}

	// MARK: - Environment Section

	@ViewBuilder
	private var environmentSection: some View {
		// The node's own sensor readings come first; WeatherKit fills in only for a node with a
		// position and no readings, and only when the WeatherKit setting is on.
		let metrics = latestEnvironmentMetrics.flatMap { hasEnvironmentReadings($0) ? $0 : nil }
		let weatherLocation = UserDefaults.environmentEnableWeatherKit ? latestPosition?.nodeLocation : nil
		if metrics != nil || weatherLocation != nil {
			Section("Environment") {
				VStack(spacing: 0) {
					if let metrics {
						VStack {
							LazyVGrid(columns: gridItemLayout) {
								// Tapping it opens the IAQ legend.
								if let iaq = metrics.iaq, iaq > 0 {
									IndoorAirQuality(iaq: Int(iaq), displayMode: .tile)
								}
								if let temperature = metrics.temperature?.shortFormattedTemperature() {
									WeatherConditionsCompactWidget(temperature: String(temperature), symbolName: "cloud.sun", description: "TEMP")
								}
								// Int(exactly:) skips a NaN or out-of-range value from the radio instead of trapping.
								if let humidity = metrics.relativeHumidity, let humidityPercent = Int(exactly: humidity.rounded()) {
									if let temperature = metrics.temperature {
										let dewPoint = calculateDewPoint(temp: temperature, relativeHumidity: humidity)
											.formatted(.number.precision(.fractionLength(0))) + "°"
										HumidityCompactWidget(humidity: humidityPercent, dewPoint: dewPoint)
									} else {
										HumidityCompactWidget(humidity: humidityPercent, dewPoint: nil)
									}
								}
								if let pressure = metrics.barometricPressure {
									PressureCompactWidget(pressure: pressure.formatted(.number.grouping(.never).precision(.fractionLength(0))), unit: "hPa", low: pressure <= 1009.144)
								}
								if let windSpeed = metrics.windSpeed {
									let windSpeedMeasurement = Measurement(value: Double(windSpeed), unit: UnitSpeed.metersPerSecond)
									let windGust = metrics.windGust.map { Measurement(value: Double($0), unit: UnitSpeed.metersPerSecond) }
									let direction = cardinalValue(from: Double(metrics.windDirection ?? 0))
									WindCompactWidget(speed: windSpeedMeasurement.formatted(.measurement(width: .abbreviated, numberFormatStyle: .number.precision(.fractionLength(0)))),
													  gust: metrics.windGust ?? 0.0 > 0.0 ? windGust?.formatted(.measurement(width: .abbreviated, numberFormatStyle: .number.precision(.fractionLength(0)))) : "", direction: direction)
								}
								if let rainfall1h = metrics.rainfall1H {
									let locale = NSLocale.current as NSLocale
									let usesMetricSystem = locale.usesMetricSystem
									let unit = usesMetricSystem ? UnitLength.millimeters : UnitLength.inches
									let unitLabel = usesMetricSystem ? "mm" : "in"
									let measurement = Measurement(value: Double(rainfall1h), unit: UnitLength.millimeters)
									let decimals = usesMetricSystem ? 0 : 1
									let formattedRain = measurement.converted(to: unit).value.formatted(.number.precision(.fractionLength(decimals)))
									RainfallCompactWidget(timespan: .rainfall1H, rainfall: formattedRain, unit: unitLabel)
								}
								if let rainfall24h = metrics.rainfall24H {
									let locale = NSLocale.current as NSLocale
									let usesMetricSystem = locale.usesMetricSystem
									let unit = usesMetricSystem ? UnitLength.millimeters : UnitLength.inches
									let unitLabel = usesMetricSystem ? "mm" : "in"
									let measurement = Measurement(value: Double(rainfall24h), unit: UnitLength.millimeters)
									let decimals = usesMetricSystem ? 0 : 1
									let formattedRain = measurement.converted(to: unit).value.formatted(.number.precision(.fractionLength(decimals)))
									RainfallCompactWidget(timespan: .rainfall24H, rainfall: formattedRain, unit: unitLabel)
								}
								if let radiation = metrics.radiation {
									RadiationCompactWidget(radiation: radiation.formatted(.number.precision(.fractionLength(1))), unit: "µR/hr")
								}
								// The same units as the charts and tables, so the UK sees kg and mm here too.
								if let weight = metrics.weight {
									WeightCompactWidget(weight: MetricsLocaleUnits.mass(fromKilograms: weight).formatted(.number.precision(.fractionLength(1))), unit: MetricsLocaleUnits.massLabel)
								}
								if let distance = metrics.distance {
									let distDecimals = MetricsLocaleUnits.length == .millimeters ? 0 : 1
									DistanceCompactWidget(distance: MetricsLocaleUnits.length(fromMillimeters: distance).formatted(.number.precision(.fractionLength(distDecimals))), unit: MetricsLocaleUnits.lengthLabel)
								}
								if let soilTemperature = metrics.soilTemperature {
									let locale = NSLocale.current as NSLocale
									let localeUnit = locale.object(forKey: NSLocale.Key(rawValue: "kCFLocaleTemperatureUnitKey"))
									let unit = (localeUnit as? String) == "Fahrenheit" ? "°F" : "°C"
									SoilTemperatureCompactWidget(temperature: soilTemperature.localeTemperature().formatted(.number.precision(.fractionLength(0))), unit: unit)
								}
								if let soilMoisture = metrics.soilMoisture {
									SoilMoistureCompactWidget(moisture: soilMoisture.formatted(.number.precision(.fractionLength(0))), unit: "%")
								}
							}
							.padding(.vertical)
						}
					} else {
						LocalWeatherConditions(location: weatherLocation)
					}
				}
				.accessibilityElement(children: .combine)
			}
		}
	}

	// MARK: - Air Quality Section

	@ViewBuilder
	private var airQualitySection: some View {
		if let metrics = latestAirQualityMetrics,
		   metrics.pm25Standard != nil || metrics.pm10Standard != nil || metrics.pm100Standard != nil || metrics.co2 != nil
		   || metrics.vocIndex != nil || metrics.noxIndex != nil {
			Section("Air Quality") {
				VStack {
					LazyVGrid(columns: gridItemLayout) {
						// The indexes first, then CO2, then the raw particulate readings (µg/m³).
						// design#54: once PM2.5 readings exist in 2 of the last 3 hours, lead with the NowCast-derived
						// EPA AQI tile. Without that the tile is omitted and only the raw readings show — never a
						// misleading instantaneous AQI. The value is recomputed on new readings and at the top of
						// each hour, so it goes away as readings age. Tapping it opens the AQI legend.
						if let aqi = airQualityNowCastAQI {
							AirQualityIndex(aqi: aqi, displayMode: .tile)
						}
						if let voc = metrics.vocIndex {
							VocIndexReading(index: voc)
						}
						if let nox = metrics.noxIndex {
							ReadingCompactWidget(systemImage: "aqi.medium", title: "NOx", value: nox.formatted(.number.precision(.fractionLength(0))))
						}
						if let co2 = metrics.co2 {
							Co2CompactWidget(ppm: co2)
						}
						if let pm25 = metrics.pm25Standard {
							ParticulateMatterCompactWidget(label: "PM2.5", value: pm25)
						}
						if let pm10 = metrics.pm10Standard {
							ParticulateMatterCompactWidget(label: "PM1.0", value: pm10)
						}
						if let pm100 = metrics.pm100Standard {
							ParticulateMatterCompactWidget(label: "PM10", value: pm100)
						}
					}
					.padding(.vertical)
				}
			}
			.accessibilityElement(children: .combine)
		}
	}

	// MARK: - Power Section

	@ViewBuilder
	private var powerSection: some View {
		if let powerMetrics = latestPowerMetrics {
			Section("Power") {
				VStack {
					PowerMetrics(metric: powerMetrics, labels: node.powerChannelLabels)
				}
				.accessibilityElement(children: .combine)
			}
		}
	}

	// MARK: - Host Section

	@ViewBuilder
	private var hostSection: some View {
		if let hostMetrics = latestHostMetrics {
			Section("Host") {
				HostMetricsReading(metrics: hostMetrics)
			}
		}
	}

	// MARK: - Logs Section

	@ViewBuilder
	private var logsSection: some View {
		let hasDeviceMetrics = logAvailability.hasDeviceMetrics
		let hasPositions = logAvailability.hasPositions
		let hasEnvironmentMetrics = logAvailability.hasEnvironmentMetrics
		let hasAirQualityMetrics = logAvailability.hasAirQualityMetrics
		let hasTraceRoutes = logAvailability.hasTraceRoutes
		let hasPowerMetrics = logAvailability.hasPowerMetrics
		let hasDetectionSensorMetrics = logAvailability.hasDetectionSensorMetrics
		let hasPax = logAvailability.hasPax

		Section("Logs") {
			HStack {
				NavigationLink {
					DeviceMetricsLog(node: node)
				} label: {
					Label {
						Text("Device Metrics Log")
					} icon: {
						Image(systemName: "flipphone")
							.symbolRenderingMode(.multicolor)
					}
				}
				.disabled(!hasDeviceMetrics)
				telemetryRequest(.device)
			}
			if showMapLink {
				NavigationLink {
					NodeMapSwiftUI(node: node, showUserLocation: accessoryManager.activeDeviceNum == nodeNum)
				} label: {
					Label {
						Text("Node Map")
					} icon: {
						Image(systemName: "map")
							.symbolRenderingMode(.multicolor)
					}
				}
				.disabled(!hasPositions)
				if hasPositions {
					Button {
						router.selectedTab = .map
						router.mapState = .coverageEstimate(nodeNum)
					} label: {
						Label {
							Text("Estimate Coverage")
						} icon: {
							Image("custom.radio.tower")
						}
					}
				}
			}
			NavigationLink {
				PositionLog(node: node)
			} label: {
				Label {
					Text("Position Log")
				} icon: {
					Image(systemName: "mappin.and.ellipse")
						.symbolRenderingMode(.multicolor)
				}
			}
			.disabled(!hasPositions)
			HStack {
				NavigationLink {
					EnvironmentMetricsLog(node: node)
				} label: {
					Label {
						Text("Environment Metrics Log")
					} icon: {
						Image(systemName: "cloud.sun.rain")
							.symbolRenderingMode(.multicolor)
					}
				}
				.disabled(!hasEnvironmentMetrics)
				telemetryRequest(.environment)
			}
			HStack {
				NavigationLink {
					AirQualityMetricsLog(node: node)
				} label: {
					Label {
						Text("Air Quality Metrics Log")
					} icon: {
						Image(systemName: "aqi.medium")
							.symbolRenderingMode(.multicolor)
					}
				}
				.disabled(!hasAirQualityMetrics)
				telemetryRequest(.airQuality)
			}
			NavigationLink {
				TraceRouteLog(node: node)
			} label: {
				Label {
					Text("Trace Route Log")
				} icon: {
					Image(systemName: "signpost.right.and.left")
						.symbolRenderingMode(.multicolor)
				}
			}
			.disabled(!hasTraceRoutes)
			HStack {
				NavigationLink {
					PowerMetricsLog(node: node)
				} label: {
					Label {
						Text("Power Metrics Log")
					} icon: {
						Image(systemName: "bolt")
							.symbolRenderingMode(.multicolor)
					}
				}
				.disabled(!hasPowerMetrics)
				telemetryRequest(.power)
			}
			NavigationLink {
				DetectionSensorLog(node: node)
			} label: {
				Label {
					Text("Detection Sensor Log")
				} icon: {
					Image(systemName: "sensor")
						.symbolRenderingMode(.multicolor)
				}
			}
			.disabled(!hasDetectionSensorMetrics)
			HStack {
				NavigationLink {
					LocalStatsLog(node: node)
				} label: {
					Label {
						Text("Local Stats Log")
					} icon: {
						Image(systemName: "chart.bar")
							.symbolRenderingMode(.multicolor)
					}
				}
				.disabled(!node.hasLocalStats)
				telemetryRequest(.localStats)
			}
			if node.isLinuxNative || latestHostMetrics != nil {
				HStack {
					NavigationLink {
						HostMetricsLog(node: node)
					} label: {
						Label {
							Text("Host Metrics Log")
						} icon: {
							Image(systemName: "server.rack")
								.symbolRenderingMode(.multicolor)
						}
					}
					.disabled(latestHostMetrics == nil)
					if node.isLinuxNative {
						telemetryRequest(.host)
					}
				}
			}
			if hasPax {
				NavigationLink {
					PaxCounterLog(node: node)
				} label: {
					Label {
						Text("paxcounter.log")
					} icon: {
						Image(systemName: "figure.walk.motion")
							.symbolRenderingMode(.multicolor)
					}
				}
				.disabled(!hasPax)
			}
		}
	}

	/// The request for a log's telemetry, beside its row: for another node, while connected.
	@ViewBuilder
	private func telemetryRequest(_ kind: TelemetryRequestKind) -> some View {
		// activeDeviceNum, not connectedNode, which fetches; this runs for every log row.
		if accessoryManager.isConnected, let active = accessoryManager.activeDeviceNum, active != nodeNum {
			TelemetryRequestButton(node: node, kind: kind)
		}
	}

	// MARK: - Actions Section

	@ViewBuilder
	private var actionsSection: some View {
		Section("Actions") {
			if let user = currentUser {
				NodeAlertsButton(
					context: context,
					node: node,
					user: user
				)
				if ShareContactQR.canShareContact(for: shareContactNode) {
					Button {
						showingShareContactQR = true
					} label: {
						Label("Share Contact", systemImage: "qrcode")
					}
				}
			}
			if let connectedNode {
				FavoriteNodeButton(
					node: node
				)
				if accessoryManager.activeDeviceNum != nodeNum {
					if currentUser?.showsDirectMessageAction == true {
						Button(action: {
							if let url = URL(string: "meshtastic:///messages?userNum=\(nodeNum)") {
								UIApplication.shared.open(url)
							}
						}) {
							Label("Message", systemImage: "message")
						}
					}
					ExchangePositionsButton(
						node: node,
						connectedNode: connectedNode
					)
					ExchangeUserInfoButton(
						node: node,
						connectedNode: connectedNode
					)
					TraceRouteButton(
						node: node
					)
					TrackInLiveActivityButton(nodeNum: nodeNum)
					if node.isStoreForwardRouter {
						ClientHistoryButton(
							connectedNode: connectedNode,
							node: node
						)
					}
					// Liveness screen: `latestPosition` is a @State handle refreshed on a cadence;
					// if ingestion deleted the row since the last refresh, reading a persisted
					// property on it traps in SwiftData. Skip rendering until the next refresh.
					if let latestPosition, latestPosition.modelContext != nil, !latestPosition.isDeleted {
					// No heading on visionOS, so the compass would never turn.
					#if !targetEnvironment(macCatalyst) && !os(visionOS)
						if latestPosition.isPreciseLocation {
							Button {
								showingCompassSheet = true
							} label: {
								Label {
									Text("Open Compass")
								} icon: {
									Image(systemName: "safari")
								}
							}
						}
					#endif
					#if os(iOS) && !targetEnvironment(macCatalyst)
						if MeshViewSensors.isSupported {
							Button {
								showingMeshView = true
							} label: {
								Label {
									Text("Open Mesh View")
								} icon: {
									Image(systemName: "camera.viewfinder")
								}
							}
						}
					#endif
						NavigateToButton(node: node)
							.hostedWindowOnly()
						#if os(visionOS)
						ShowInSpatialMapButton(nodeNum: nodeNum)
						#endif
					}
					#if !targetEnvironment(macCatalyst)
					if WatchSessionManager.shared.isWatchAvailable {
						Button {
							WatchSessionManager.shared.sendNodeForFoxhunt(nodeNum)
						} label: {
							Label {
								Text("Foxhunt on your watch")
							} icon: {
								Image("custom.foxhunt")
							}
						}
					}
					#endif
					IgnoreNodeButton(
						node: node
					)
					DeleteNodeButton(
						connectedNode: connectedNode,
						node: node
					)
				}
			}
		}
	}

	// MARK: - Administration Section

	/// Linux `meshtasticd` nodes on 2.8.2 or later, or whose version isn't known yet, offer a
	/// remote shell. It runs over remote admin, so never for the connected radio.
	private var showsRemoteShell: Bool {
		UserDefaults.enableAdministration
			&& nodeNum != accessoryManager.activeDeviceNum
			&& node.isLinuxNative
			&& node.firmwareSupportsRemoteShell
	}

	@ViewBuilder
	private var administrationSection: some View {
		if node.metadata != nil || showsRemoteShell,
		   connectedNode != nil,
		   accessoryManager.isConnected {
			let metadata = node.metadata
			Section {
				if showsRemoteShell {
					Button {
						showingRemoteShell = true
					} label: {
						Label {
							VStack(alignment: .leading, spacing: 2) {
								Text("Remote Shell")
								Text("Opens a shell on this node, starting a remote admin session first if needed")
									.font(.caption)
									.foregroundStyle(.secondary)
							}
						} icon: {
							Image(systemName: "apple.terminal")
						}
					}
				}
				// Screen mirroring only works over the local connection, so only for the connected radio.
				if let metadata, nodeNum == accessoryManager.activeDeviceNum, metadata.hasDisplay {
					NavigationLink {
						DeviceScreenView(metadata: metadata)
					} label: {
						Label {
							Text("Device Screen")
						} icon: {
							Image(systemName: "display")
						}
					}
				}
				let administrationUserPair = self.administrationUserPair
				if UserDefaults.enableAdministration {
					Button {
						Task {
							guard let administrationUserPair else { return }
							do {
								_ = try await accessoryManager.requestDeviceMetadata(
									fromUser: administrationUserPair.fromUser,
									toUser: administrationUserPair.toUser
								)
								Logger.mesh.info("Sent node metadata request from node details")
							} catch {
								Logger.mesh.error("Failed to send node metadata request from node details")
							}
						}
					} label: {
						Label {
							Text("Refresh device metadata")
						} icon: {
							Image(systemName: "arrow.clockwise")
						}
					}
					.disabled(administrationUserPair == nil)
				}
				if metadata?.canShutdown == true {
					Button {
						showingShutdownConfirm = true
					} label: {
						Label("Power Off", systemImage: "power")
					}.hostedConfirmation(
						"Are you sure?",
						isPresented: $showingShutdownConfirm
					) {
						Button("Shutdown Node?", role: .destructive) {
							Task {
								guard let administrationUserPair else { return }
								do {
									try await accessoryManager.sendShutdown(
										fromUser: administrationUserPair.fromUser,
										toUser: administrationUserPair.toUser
									)
								} catch {
									Logger.mesh.warning("Shutdown Failed")
								}
							}
						}
					}
					.disabled(administrationUserPair == nil)
				}
				if metadata != nil {
					Button {
						showingRebootConfirm = true
					} label: {
						Label(
							"Reboot",
							systemImage: "arrow.triangle.2.circlepath"
						)
					}.hostedConfirmation(
						"Are you sure?",
						isPresented: $showingRebootConfirm
					) {
						Button("Reboot node?", role: .destructive) {
							Task {
								guard let administrationUserPair else { return }
								do {
									try await accessoryManager.sendReboot(
										fromUser: administrationUserPair.fromUser,
										toUser: administrationUserPair.toUser
									)
								} catch {
									Logger.mesh.warning("Reboot Failed")
								}
							}
						}
					}
					.disabled(administrationUserPair == nil)
				}
			} header: {
				Text("Administration")
			} footer: {
				if showsRemoteShell, RemoteShellSession.adminSessionIsActive(node) {
					Text("Remote admin session active")
				}
			}
		}
	}

	private func refreshNodeSummary() {
		let deviceMetrics = node.latestDeviceMetrics
		let environmentMetrics = node.latestEnvironmentMetrics
		let airQualityMetrics = node.latestAirQualityMetrics
		let airQualityAQI = node.airQualityNowCastAQI
		let powerMetrics = node.latestPowerMetrics
		let position = node.latestPosition
		latestDeviceMetrics = deviceMetrics
		latestEnvironmentMetrics = environmentMetrics
		latestAirQualityMetrics = airQualityMetrics
		airQualityNowCastAQI = airQualityAQI
		latestPowerMetrics = powerMetrics
		latestHostMetrics = node.latestHostMetrics
		latestPosition = position
		logAvailability = NodeDetailLogAvailability(
			hasDeviceMetrics: deviceMetrics != nil,
			hasPositions: position != nil,
			hasEnvironmentMetrics: environmentMetrics != nil,
			hasAirQualityMetrics: airQualityMetrics != nil,
			hasTraceRoutes: node.hasTraceRoutes,
			hasPowerMetrics: powerMetrics != nil,
			hasDetectionSensorMetrics: node.hasDetectionSensorMetrics,
			hasPax: node.hasPax
		)
	}

	/// Whether `metrics` has any reading the Environment section shows.
	private func hasEnvironmentReadings(_ metrics: TelemetryEntity) -> Bool {
		metrics.iaq ?? -1 > 0 || metrics.temperature != nil || metrics.relativeHumidity != nil
			|| metrics.barometricPressure != nil || metrics.windSpeed != nil || metrics.rainfall1H != nil
			|| metrics.rainfall24H != nil || metrics.radiation != nil || metrics.weight != nil
			|| metrics.distance != nil || metrics.soilTemperature != nil || metrics.soilMoisture != nil
	}
}

func abbreviatedCardinalValue(from heading: Double) -> String {
	switch heading {
	case 0 ..< 22.5:
		return "N"
	case 22.5 ..< 67.5:
		return "NE"
	case 67.5 ..< 112.5:
		return "E"
	case 112.5 ..< 157.5:
		return "E"
	case 157.5 ..< 202.5:
		return "S"
	case 202.5 ..< 247.5:
		return "SW"
	case 247.5 ..< 292.5:
		return "W"
	case 292.5 ..< 337.5:
		return "NW"
	case 337.5 ... 360.0:
		return "N"
	default:
		return ""
	}
}
