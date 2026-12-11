//
//  AppUpdateSheet.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/10/26.
//

import SwiftUI

/// Says a newer version of the app is on the App Store, with its release notes. Update opens
/// the App Store page; Not Now closes the sheet.
struct AppUpdateSheet: View {
	let release: AppStoreRelease
	@Environment(\.dismiss) private var dismiss
	@Environment(\.openURL) private var openURL

	var body: some View {
		OnboardingPage(
			title: String(localized: "New Version Available", comment: "Title of the sheet that says a newer app version is on the App Store"),
			intro: AttributedString(String(localized: "Version \(release.version) of Meshtastic is on the App Store.", comment: "App update sheet; the value is the new app version")),
			buttonTitle: String(localized: "Update"),
			secondaryButtonTitle: String(localized: "Not Now"),
			secondaryAction: { dismiss() },
			action: {
				openURL(release.storeURL)
				dismiss()
			}
		) {
			Image("AppIcon_Thumb")
				.resizable()
				.scaledToFit()
				.frame(width: 96, height: 96)
				.clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
				.frame(maxWidth: .infinity)
				.accessibilityHidden(true)
			if let notes = release.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
				VStack(alignment: .leading, spacing: 8) {
					Text("What's New", comment: "App update sheet: heading over the new version's release notes")
						.font(.headline)
					Text(notes)
						.font(.callout)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				}
				.frame(maxWidth: .infinity, alignment: .leading)
			}
		}
		.padding(.top, 24)
	}
}

#Preview {
	Text(verbatim: "Settings")
		.sheet(isPresented: .constant(true)) {
			AppUpdateSheet(release: AppStoreRelease(
				version: "2.7.31",
				releaseNotes: "New\n- Print a contact as a name tag on a Niimbot label printer.\n\nFixed\n- Firmware downloads try again after a dropped connection.",
				minimumOsVersion: "17.5",
				trackViewUrl: nil
			))
		}
}
