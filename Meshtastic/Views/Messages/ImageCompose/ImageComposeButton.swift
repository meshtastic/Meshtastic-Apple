//
//  ImageComposeButton.swift
//  Meshtastic
//

import SwiftUI

struct ImageComposeButton: View {
	let action: () -> Void

	var body: some View {
		Button(action: action) {
			Image(systemName: "photo.badge.plus")
				.foregroundColor(.primary)
				.frame(minWidth: 44, minHeight: 44)
				.contentShape(Rectangle())
		}
		.accessibilityLabel(Text("Add image"))
		.help(Text("Add image"))
	}
}

#Preview {
	ImageComposeButton {}
}
