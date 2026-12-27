// swift-tools-version:5.9
// org.meshtastic:kim4 (im4 image decoder) as the XCFramework each kim4 release attaches.
// To update, copy the url and checksum from that release's Package.swift.
import PackageDescription

let package = Package(
	name: "Kim4",
	platforms: [.iOS(.v15), .macOS(.v12), .macCatalyst(.v15), .visionOS(.v1)],
	products: [
		.library(name: "Kim4", targets: ["Kim4"])
	],
	targets: [
		.binaryTarget(
			name: "Kim4",
			url: "https://github.com/meshtastic/kim4/releases/download/v0.1.0/Kim4.xcframework.zip",
			checksum: "0000000000000000000000000000000000000000000000000000000000000000"
		)
	]
)
