//
//  DeviceImageBackdrop.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/4/26.
//

import SwiftUI

/// Most radios are black, and vanish against a dark card. In dark mode, and always on Vision Pro
/// where the window's glass is dark, a radio's picture or 3D model stands on a soft gray, lighter in
/// the middle like a studio backdrop. In light mode there is none.
struct DeviceImageBackdrop: View {
	var cornerRadius: CGFloat = 16
	/// How far the light middle reaches before it fades to the darker edge.
	var endRadius: CGFloat = 160

	#if !os(visionOS)
	@Environment(\.colorScheme) private var colorScheme
	#endif

	var body: some View {
		#if os(visionOS)
		let dark = true
		#else
		let dark = colorScheme == .dark
		#endif
		if dark {
			RadialGradient(
				colors: [Color(white: 0.52), Color(white: 0.30)],
				center: .center,
				startRadius: 0,
				endRadius: endRadius
			)
			.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
		}
	}
}
