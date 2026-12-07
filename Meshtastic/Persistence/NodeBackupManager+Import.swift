//
//  NodeBackupManager+Import.swift
//  Meshtastic
//
//  Copyright(c) Meshtastic 2025.
//

import SwiftData

extension NodeBackupManager {

	// MARK: - Import Helpers

	/// With `existing`, nodes the live store already has are kept as they are and returned in the
	/// map, so the rows imported after them link to the live node.
	nonisolated static func importNodes(from backupContext: ModelContext, into liveContext: ModelContext, existing: StoreMergeIndex? = nil) throws -> [Int64: NodeInfoEntity] {
		let backupNodes = try backupContext.fetch(FetchDescriptor<NodeInfoEntity>())
		var nodesByNum: [Int64: NodeInfoEntity] = existing?.nodesByNum ?? [:]
		for src in backupNodes {
			if let live = existing?.nodesByNum[src.num] {
				// Kept as it is, except for a newer battery reading from the backup.
				if let level = src.batteryLevel, let time = src.batteryLevelTime {
					live.updateBatteryLevel(level, at: time)
				}
				continue
			}
			let dst = NodeInfoEntity()
			dst.batteryLevel = src.batteryLevel
			dst.batteryLevelTime = src.batteryLevelTime
			dst.airQualityAQI = src.airQualityAQI
			dst.airQualityAQIExpiry = src.airQualityAQIExpiry
			dst.bleName = src.bleName
			dst.channel = src.channel
			dst.favorite = src.favorite
			dst.firstHeard = src.firstHeard
			dst.hasBeenAdministered = src.hasBeenAdministered
			dst.hasXeddsaSigned = src.hasXeddsaSigned
			dst.heardOnCurrentLora = src.heardOnCurrentLora
			dst.hopsAway = src.hopsAway
			dst.id = src.id
			dst.ignored = src.ignored
			dst.isKeyManuallyVerified = src.isKeyManuallyVerified
			dst.lastHeard = src.lastHeard
			dst.nodeStatus = src.nodeStatus
			dst.num = src.num
			dst.peripheralId = src.peripheralId
			dst.powerChannelLabels = src.powerChannelLabels
			dst.rssi = src.rssi
			dst.sessionExpiration = src.sessionExpiration
			dst.sessionPasskey = src.sessionPasskey
			dst.snr = src.snr
			dst.viaMqtt = src.viaMqtt
			liveContext.insert(dst)
			nodesByNum[dst.num] = dst
		}
		return nodesByNum
	}

	nonisolated static func importUsers(from backupContext: ModelContext, into liveContext: ModelContext, nodesByNum: [Int64: NodeInfoEntity], existing: StoreMergeIndex? = nil) throws -> [Int64: UserEntity] {
		let backupUsers = try backupContext.fetch(FetchDescriptor<UserEntity>())
		var usersByNum: [Int64: UserEntity] = existing?.usersByNum ?? [:]
		for src in backupUsers {
			if existing?.usersByNum[src.num] != nil { continue }
			// Each `dst` is a freshly-created entity that we insert into the live context — this copy never
			// overwrites the public key of an already-populated *live* record, so the inbound-mesh
			// first-wins key protection (UpdateSwiftData / MeshPackets) doesn't apply here. This is a
			// user-initiated restore of the user's own trusted backup, carrying `keyMatch`/`newPublicKey`
			// forward verbatim.
			let dst = UserEntity()
			dst.hwDisplayName = src.hwDisplayName
			dst.hwModel = src.hwModel
			dst.hwModelId = src.hwModelId
			dst.isLicensed = src.isLicensed
			dst.keyMatch = src.keyMatch
			dst.lastMessage = src.lastMessage
			dst.longName = src.longName
			dst.mute = src.mute
			dst.newPublicKey = src.newPublicKey
			dst.num = src.num
			dst.numString = src.numString
			dst.pkiEncrypted = src.pkiEncrypted
			dst.publicKey = src.publicKey
			dst.role = src.role
			dst.shortName = src.shortName
			dst.unmessagable = src.unmessagable
			dst.userId = src.userId
			if let srcNode = src.userNode, let liveNode = nodesByNum[srcNode.num] {
				dst.userNode = liveNode
			}
			liveContext.insert(dst)
			usersByNum[dst.num] = dst
		}
		return usersByNum
	}

	/// With `existing`, a radio the live store already has keeps its own record and channels.
	nonisolated static func importMyInfo(from backupContext: ModelContext, into liveContext: ModelContext, nodesByNum: [Int64: NodeInfoEntity], existing: StoreMergeIndex? = nil) throws -> [Int64: MyInfoEntity] {
		let backupMyInfos = try backupContext.fetch(FetchDescriptor<MyInfoEntity>())
		var myInfosByNodeNum: [Int64: MyInfoEntity] = [:]
		for src in backupMyInfos {
			if existing?.myInfoNodeNums.contains(src.myNodeNum) == true { continue }
			let dst = MyInfoEntity()
			dst.bleName = src.bleName
			dst.deviceId = src.deviceId
			dst.minAppVersion = src.minAppVersion
			dst.myNodeNum = src.myNodeNum
			dst.peripheralId = src.peripheralId
			dst.pioEnv = src.pioEnv
			dst.rebootCount = src.rebootCount
			dst.registered = src.registered
			if let srcNode = src.myInfoNode, let liveNode = nodesByNum[srcNode.num] {
				dst.myInfoNode = liveNode
				myInfosByNodeNum[srcNode.num] = dst
			}
			liveContext.insert(dst)
		}
		return myInfosByNodeNum
	}

	nonisolated static func importChannels(from backupContext: ModelContext, into liveContext: ModelContext, myInfosByNodeNum: [Int64: MyInfoEntity], existing: StoreMergeIndex? = nil) throws {
		let backupChannels = try backupContext.fetch(FetchDescriptor<ChannelEntity>())
		for src in backupChannels {
			// Merging, a channel comes only with a radio record imported above.
			if existing != nil {
				guard let srcNum = src.myInfoChannel?.myInfoNode?.num, myInfosByNodeNum[srcNum] != nil else { continue }
			}
			let dst = ChannelEntity()
			dst.downlinkEnabled = src.downlinkEnabled
			dst.id = src.id
			dst.index = src.index
			dst.mute = src.mute
			dst.name = src.name
			dst.positionPrecision = src.positionPrecision
			dst.psk = src.psk
			dst.role = src.role
			dst.uplinkEnabled = src.uplinkEnabled
			if let srcMyInfo = src.myInfoChannel,
			   let srcNode = srcMyInfo.myInfoNode,
			   let liveMyInfo = myInfosByNodeNum[srcNode.num] {
				dst.myInfoChannel = liveMyInfo
			}
			liveContext.insert(dst)
		}
	}

	nonisolated static func importMetadata(from backupContext: ModelContext, into liveContext: ModelContext, nodesByNum: [Int64: NodeInfoEntity], existing: StoreMergeIndex? = nil) throws {
		let backupMetadata = try backupContext.fetch(FetchDescriptor<DeviceMetadataEntity>())
		for src in backupMetadata {
			if let num = src.metadataNode?.num, existing?.metadataNodeNums.contains(num) == true { continue }
			let dst = DeviceMetadataEntity()
			dst.canShutdown = src.canShutdown
			dst.deviceStateVersion = src.deviceStateVersion
			dst.excludedModules = src.excludedModules
			dst.firmwareVersion = src.firmwareVersion
			dst.hasBluetooth = src.hasBluetooth
			dst.hasEthernet = src.hasEthernet
			dst.hasWifi = src.hasWifi
			dst.hasXeddsa = src.hasXeddsa
			dst.hwModel = src.hwModel
			dst.positionFlags = src.positionFlags
			dst.role = src.role
			dst.time = src.time
			dst.displayWidth = src.displayWidth
			dst.displayHeight = src.displayHeight
			dst.displayFormat = src.displayFormat
			dst.displayPanelClass = src.displayPanelClass
			dst.bootloaderVersion = src.bootloaderVersion
			dst.bleAddress = src.bleAddress
			dst.displayHasTouch = src.displayHasTouch
			if let srcNode = src.metadataNode, let liveNode = nodesByNum[srcNode.num] {
				dst.metadataNode = liveNode
			}
			liveContext.insert(dst)
		}
	}

	nonisolated static func importPositions(from backupContext: ModelContext, into liveContext: ModelContext, nodesByNum: [Int64: NodeInfoEntity], existing: StoreMergeIndex? = nil) throws {
		let backupPositions = try backupContext.fetch(FetchDescriptor<PositionEntity>())
		for src in backupPositions {
			let srcNum = src.nodePosition?.num ?? 0
			if let existing, existing.positionKeys.contains(.init(num: srcNum, kind: 0, time: src.time)) { continue }
			let dst = PositionEntity()
			dst.altitude = src.altitude
			dst.heading = src.heading
			dst.latest = src.latest
			dst.latitudeI = src.latitudeI
			dst.longitudeI = src.longitudeI
			dst.precisionBits = src.precisionBits
			dst.rssi = src.rssi
			dst.satsInView = src.satsInView
			dst.seqNo = src.seqNo
			dst.snr = src.snr
			dst.speed = src.speed
			dst.time = src.time
			// A node the live store already has keeps its own latest position.
			if existing?.nodesByNum[srcNum] != nil { dst.latest = false }
			if let srcNode = src.nodePosition, let liveNode = nodesByNum[srcNode.num] {
				dst.nodePosition = liveNode
				if dst.latest { liveNode.latestPositionCache = dst }
			}
			liveContext.insert(dst)
		}
	}

	nonisolated static func importTelemetry(from backupContext: ModelContext, into liveContext: ModelContext, nodesByNum: [Int64: NodeInfoEntity], existing: StoreMergeIndex? = nil) throws {
		let backupTelemetry = try backupContext.fetch(FetchDescriptor<TelemetryEntity>())
		for src in backupTelemetry {
			// Backups made before `nodeNum` existed only link the row to its node, so fall back
			// to that. Rows whose node is not in the backup were never shown, so they stay out.
			guard let nodeNum = src.ownerNodeNum, nodesByNum[nodeNum] != nil else { continue }
			if let existing, existing.telemetryKeys.contains(.init(num: nodeNum, kind: src.metricsType, time: src.time)) { continue }
			let dst = TelemetryEntity()
			dst.metricsType = src.metricsType
			dst.time = src.time
			dst.airUtilTx = src.airUtilTx
			dst.barometricPressure = src.barometricPressure
			dst.batteryLevel = src.batteryLevel
			dst.channelUtilization = src.channelUtilization
			dst.current = src.current
			dst.distance = src.distance
			dst.gasResistance = src.gasResistance
			dst.hostDiskFree1Bytes = src.hostDiskFree1Bytes
			dst.hostDiskFree2Bytes = src.hostDiskFree2Bytes
			dst.hostDiskFree3Bytes = src.hostDiskFree3Bytes
			dst.hostFreeMemoryBytes = src.hostFreeMemoryBytes
			dst.hostLoad1 = src.hostLoad1
			dst.hostLoad5 = src.hostLoad5
			dst.hostLoad15 = src.hostLoad15
			dst.hostUserString = src.hostUserString
			dst.iaq = src.iaq
			dst.irLux = src.irLux
			dst.lux = src.lux
			dst.numOnlineNodes = src.numOnlineNodes
			dst.numPacketsRx = src.numPacketsRx
			dst.numPacketsRxBad = src.numPacketsRxBad
			dst.numPacketsTx = src.numPacketsTx
			dst.numRxDupe = src.numRxDupe
			dst.numTotalNodes = src.numTotalNodes
			dst.numTxRelay = src.numTxRelay
			dst.numTxRelayCanceled = src.numTxRelayCanceled
			dst.noiseFloor = src.noiseFloor
			dst.pm10Environmental = src.pm10Environmental
			dst.pm10Standard = src.pm10Standard
			dst.pm25Environmental = src.pm25Environmental
			dst.pm25Standard = src.pm25Standard
			dst.co2 = src.co2
			dst.vocIndex = src.vocIndex
			dst.noxIndex = src.noxIndex
			dst.pm100Environmental = src.pm100Environmental
			dst.pm100Standard = src.pm100Standard
			dst.powerCh1Current = src.powerCh1Current
			dst.powerCh1Voltage = src.powerCh1Voltage
			dst.powerCh2Current = src.powerCh2Current
			dst.powerCh2Voltage = src.powerCh2Voltage
			dst.powerCh3Current = src.powerCh3Current
			dst.powerCh3Voltage = src.powerCh3Voltage
			dst.powerCh4Current = src.powerCh4Current
			dst.powerCh4Voltage = src.powerCh4Voltage
			dst.powerCh5Current = src.powerCh5Current
			dst.powerCh5Voltage = src.powerCh5Voltage
			dst.powerCh6Current = src.powerCh6Current
			dst.powerCh6Voltage = src.powerCh6Voltage
			dst.powerCh7Current = src.powerCh7Current
			dst.powerCh7Voltage = src.powerCh7Voltage
			dst.powerCh8Current = src.powerCh8Current
			dst.powerCh8Voltage = src.powerCh8Voltage
			dst.radiation = src.radiation
			dst.rainfall1H = src.rainfall1H
			dst.rainfall24H = src.rainfall24H
			dst.relativeHumidity = src.relativeHumidity
			dst.rssi = src.rssi
			dst.snr = src.snr
			dst.soilMoisture = src.soilMoisture
			dst.soilTemperature = src.soilTemperature
			dst.temperature = src.temperature
			dst.uptimeSeconds = src.uptimeSeconds
			dst.uvLux = src.uvLux
			dst.voltage = src.voltage
			dst.weight = src.weight
			dst.whiteLux = src.whiteLux
			dst.windDirection = src.windDirection
			dst.windGust = src.windGust
			dst.windLull = src.windLull
			dst.windSpeed = src.windSpeed
			dst.nodeNum = nodeNum
			liveContext.insert(dst)
		}
	}

	nonisolated static func importMessages(from backupContext: ModelContext, into liveContext: ModelContext, usersByNum: [Int64: UserEntity], existing: StoreMergeIndex? = nil) throws {
		let backupMessages = try backupContext.fetch(FetchDescriptor<MessageEntity>())
		for src in backupMessages {
			// messageId is unique, so a second copy would overwrite the live one on save.
			if existing?.messageIds.contains(src.messageId) == true { continue }
			let dst = MessageEntity()
			dst.ackError = src.ackError
			dst.ackSNR = src.ackSNR
			dst.ackTimestamp = src.ackTimestamp
			dst.admin = src.admin
			dst.adminDescription = src.adminDescription
			dst.channel = src.channel
			dst.isEmoji = src.isEmoji
			dst.messageId = src.messageId
			dst.messagePayload = src.messagePayload
			dst.messagePayloadMarkdown = src.messagePayloadMarkdown
			dst.messagePayloadTranslated = src.messagePayloadTranslated
			dst.messagePayloadTranslatedMarkdown = src.messagePayloadTranslatedMarkdown
			dst.messageTimestamp = src.messageTimestamp
			dst.pkiEncrypted = src.pkiEncrypted
			dst.portNum = src.portNum
			dst.publicKey = src.publicKey
			dst.read = src.read
			dst.realACK = src.realACK
			dst.receivedACK = src.receivedACK
			dst.relayNode = src.relayNode
			dst.relays = src.relays
			dst.replyID = src.replyID
			dst.rssi = src.rssi
			dst.showTranslatedMessage = src.showTranslatedMessage
			dst.snr = src.snr
			dst.xeddsaSigned = src.xeddsaSigned
			if let fromNum = src.fromUser?.num, let liveUser = usersByNum[fromNum] {
				dst.fromUser = liveUser
			}
			if let toNum = src.toUser?.num, let liveUser = usersByNum[toNum] {
				dst.toUser = liveUser
			}
			liveContext.insert(dst)
		}
	}

	nonisolated static func importWaypoints(from backupContext: ModelContext, into liveContext: ModelContext, existing: StoreMergeIndex? = nil) throws {
		let backupWaypoints = try backupContext.fetch(FetchDescriptor<WaypointEntity>())
		for src in backupWaypoints {
			if existing?.waypointIds.contains(src.id) == true { continue }
			let dst = WaypointEntity()
			dst.created = src.created
			dst.createdBy = src.createdBy
			dst.expire = src.expire
			dst.icon = src.icon
			dst.id = src.id
			dst.lastUpdated = src.lastUpdated
			dst.lastUpdatedBy = src.lastUpdatedBy
			dst.latitudeI = src.latitudeI
			dst.locked = src.locked
			dst.isLocal = src.isLocal
			dst.longDescription = src.longDescription
			dst.longitudeI = src.longitudeI
			dst.name = src.name
			dst.geofenceRadius = src.geofenceRadius
			dst.hasBoundingBox = src.hasBoundingBox
			dst.boundingBoxLatitudeNorthI = src.boundingBoxLatitudeNorthI
			dst.boundingBoxLatitudeSouthI = src.boundingBoxLatitudeSouthI
			dst.boundingBoxLongitudeEastI = src.boundingBoxLongitudeEastI
			dst.boundingBoxLongitudeWestI = src.boundingBoxLongitudeWestI
			dst.notifyOnEnter = src.notifyOnEnter
			dst.notifyOnExit = src.notifyOnExit
			dst.notifyFavoritesOnly = src.notifyFavoritesOnly
			liveContext.insert(dst)
		}
	}

	nonisolated static func importTraceRoutes(from backupContext: ModelContext, into liveContext: ModelContext, nodesByNum: [Int64: NodeInfoEntity], existing: StoreMergeIndex? = nil) throws {
		let backupTraceRoutes = try backupContext.fetch(FetchDescriptor<TraceRouteEntity>())
		for src in backupTraceRoutes {
			if existing?.traceRouteIds.contains(src.id) == true { continue }
			let dst = TraceRouteEntity()
			dst.id = src.id
			dst.hasPositions = src.hasPositions
			dst.hopsBack = src.hopsBack
			dst.hopsTowards = src.hopsTowards
			dst.response = src.response
			dst.routeBackText = src.routeBackText
			dst.routeText = src.routeText
			dst.sent = src.sent
			dst.tracedBy = src.tracedBy
			dst.snr = src.snr
			dst.time = src.time
			dst.sentAt = src.sentAt
			dst.rateLimited = src.rateLimited
			dst.fromNum = src.fromNum
			dst.toNum = src.toNum
			if let srcNode = src.node, let liveNode = nodesByNum[srcNode.num] {
				dst.node = liveNode
			}
			liveContext.insert(dst)
			for srcHop in src.hops {
				let dstHop = TraceRouteHopEntity()
				dstHop.back = srcHop.back
				dstHop.index = srcHop.index
				dstHop.name = srcHop.name
				dstHop.num = srcHop.num
				dstHop.snr = srcHop.snr
				dstHop.time = srcHop.time
				dstHop.traceRoute = dst
				liveContext.insert(dstHop)
			}
			for srcPosition in src.nodePositions {
				let dstPosition = TraceRouteNodePositionEntity()
				dstPosition.num = srcPosition.num
				dstPosition.altitude = srcPosition.altitude
				dstPosition.heading = srcPosition.heading
				dstPosition.latitudeI = srcPosition.latitudeI
				dstPosition.longitudeI = srcPosition.longitudeI
				dstPosition.precisionBits = srcPosition.precisionBits
				dstPosition.satsInView = srcPosition.satsInView
				dstPosition.seqNo = srcPosition.seqNo
				dstPosition.snr = srcPosition.snr
				dstPosition.speed = srcPosition.speed
				dstPosition.time = srcPosition.time
				dstPosition.traceRoute = dst
				liveContext.insert(dstPosition)
			}
		}
	}

	nonisolated static func importPaxCounters(from backupContext: ModelContext, into liveContext: ModelContext, nodesByNum: [Int64: NodeInfoEntity], existing: StoreMergeIndex? = nil) throws {
		let backupPax = try backupContext.fetch(FetchDescriptor<PaxCounterEntity>())
		for src in backupPax {
			if let existing, existing.paxKeys.contains(.init(num: src.paxNode?.num ?? 0, kind: 0, time: src.time)) { continue }
			let dst = PaxCounterEntity()
			dst.ble = src.ble
			dst.time = src.time
			dst.uptime = src.uptime
			dst.wifi = src.wifi
			if let srcNode = src.paxNode, let liveNode = nodesByNum[srcNode.num] {
				dst.paxNode = liveNode
			}
			liveContext.insert(dst)
		}
	}
}
