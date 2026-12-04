//
//  ConnectLabelContent.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/1/26.
//

import Foundation
import MeshtasticProtobufs

/// What a connect label shows for the connected radio: its names and node ID like a name
/// tag, a QR of the design#177 connect link, and a line saying how scanning connects.
struct ConnectLabelContent {
	enum Network: Equatable {
		case bluetooth
		case wifi
		case ethernet
	}

	var shortName: String
	var longName: String
	var nodeID: String
	/// The link with the PIN when the radio has a fixed one.
	var link: ConnectLink
	var network: Network

	var hasPIN: Bool { link.pin != nil }

	/// The connect label for the connected radio, or nil when there's nothing a scan could
	/// connect to: a serial connection, a Bluetooth radio that hasn't reported the address it
	/// advertises on (iOS hides it), or a TCP address the link can't carry.
	init?(node: NodeInfoEntity, device: Device) {
		let address: ConnectLink.Address
		switch device.transportType {
		case .ble:
			guard let mac = node.metadata?.bleAddress, !mac.isEmpty,
				  let parsed = ConnectLink.address("x" + mac) else { return nil }
			address = parsed
			network = .bluetooth
		case .tcp:
			// Bonjour hosts end in a dot ("radio.local."), which the link doesn't take.
			let identifier = device.identifier.replacingOccurrences(of: ".:", with: ":")
			guard let parsed = ConnectLink.address("t" + identifier) else { return nil }
			address = parsed
			network = node.networkConfig?.ethEnabled == true ? .ethernet : .wifi
		case .serial:
			return nil
		}
		// The link only carries a PIN for Bluetooth; a network connection doesn't pair.
		link = ConnectLink(address: address, pin: network == .bluetooth ? Self.fixedPIN(of: node) : nil)
		shortName = node.user?.shortName ?? ""
		longName = node.user?.longName ?? ""
		nodeID = node.user?.userId ?? String(format: "!%08x", node.num)
		if nodeID.isEmpty { nodeID = String(format: "!%08x", node.num) }
	}

	init(shortName: String, longName: String, nodeID: String, link: ConnectLink, network: Network) {
		self.shortName = shortName
		self.longName = longName
		self.nodeID = nodeID
		self.link = link
		self.network = network
	}

	/// The radio's PIN when it pairs with a fixed one in the range a link can carry
	/// (design#185 requirement 9). Random-PIN and no-PIN radios get no PIN on the label.
	private static func fixedPIN(of node: NodeInfoEntity) -> String? {
		guard let config = node.bluetoothConfig,
			  config.mode == Int32(Config.BluetoothConfig.PairingMode.fixedPin.rawValue) else { return nil }
		let pin = String(config.fixedPin)
		return ConnectLink.isPIN(pin) ? pin : nil
	}

	func urlString(includingPIN: Bool) -> String {
		ConnectLink(address: link.address, pin: includingPIN ? link.pin : nil).urlString
	}

	enum Failure: LocalizedError {
		case qrTooBig
		var errorDescription: String? {
			String(localized: "The radio's address makes a QR too dense for this label.", comment: "Label printing: the connect label's QR is too big to print")
		}
	}

	/// Throws when the link's QR can't fit in `side` dots at 2 dots per module with a quiet
	/// zone, the smallest that scans off thermal paper. The address can't be trimmed.
	func checkQRFits(side: Int, includingPIN: Bool) throws {
		guard let modules = NameTagRenderer.qrMatrix(urlString(includingPIN: includingPIN)) else { return }
		guard (modules.count + 2) * 2 <= side else { throw Failure.qrTooBig }
	}

	/// The node's names and the link as name tag content, so the label lays out like one.
	func nameTag(includingPIN: Bool) -> NameTagContent {
		let url = urlString(includingPIN: includingPIN)
		return NameTagContent(shortName: shortName, longName: longName, nodeID: nodeID) { _ in url }
	}

	private var networkName: String {
		switch network {
		case .bluetooth: return String(localized: "Bluetooth")
		case .wifi: return String(localized: "Wi-Fi", comment: "Printed connect label: how scanning connects")
		case .ethernet: return String(localized: "Ethernet", comment: "Printed connect label: how scanning connects")
		}
	}

	/// The B1 card's line, longest first: the renderer prints the first that fits. Says the PIN
	/// is in the code, so whoever holds the label knows a scan can pair.
	func transportLines(includingPIN: Bool) -> [String] {
		let connects = String(localized: "Connects over \(networkName)", comment: "Printed connect label: how scanning connects, e.g. Connects over Bluetooth")
		if includingPIN, hasPIN {
			return [networkName + " · " + String(localized: "PIN included", comment: "Printed connect label: the pairing PIN is in the QR"), shortLine(includingPIN: true)]
		}
		if case .tcp(let host, let port) = link.address {
			let address = port == ConnectLink.defaultTCPPort ? host : "\(host):\(port)"
			return [networkName + " · " + address, connects, networkName]
		}
		return [connects, networkName]
	}

	/// The D110's bottom row, where the name tag has the node ID, longest first: the ID and how
	/// scanning connects, then just how it connects when both don't fit beside the mark.
	func compactFooters(includingPIN: Bool) -> [String] {
		[nodeID + " · " + shortLine(includingPIN: includingPIN), shortLine(includingPIN: includingPIN)]
	}

	private func shortLine(includingPIN: Bool) -> String {
		guard includingPIN, hasPIN else { return networkName }
		return networkName + " · " + String(localized: "PIN", comment: "Printed connect label: short form of PIN included")
	}
}
