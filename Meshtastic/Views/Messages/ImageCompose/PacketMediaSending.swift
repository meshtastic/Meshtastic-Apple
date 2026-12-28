//
//  PacketMediaSending.swift
//  Meshtastic
//

import Foundation

/// Sends an im4 image as a PacketMedia message. Nothing implements it until protobufs has PacketMedia.
@MainActor
protocol PacketMediaSending {
	func sendIm4(_ im4: Data, toUserNum: Int64, channel: Int32, replyID: Int64) async throws
}
