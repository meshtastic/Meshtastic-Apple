//
//  DeviceModelNotice.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 11/8/26.
//

import Foundation

/// Reads the copyright notice meshtastic/3d-assets embeds in each model (design#169).
///
/// The notice is the layer's documentation and asset info, so it sits in the USD crate's token
/// table (see `USDZTokens`).
enum DeviceModelNotice {

	/// The notice, or nil when the file has none or isn't a USDZ this can read.
	static func copyright(inUSDZ url: URL) -> String? {
		USDZTokens.tokens(inUSDZ: url)?.first { $0.hasPrefix("Copyright") }
	}

	static func copyright(inUSDZData data: Data) -> String? {
		USDZTokens.tokens(inUSDZData: data)?.first { $0.hasPrefix("Copyright") }
	}
}
