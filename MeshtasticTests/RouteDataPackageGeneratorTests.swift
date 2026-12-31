import Foundation
import Testing

@testable import Meshtastic

@Suite("Route data package")
struct RouteDataPackageGeneratorTests {

	private let routeXml = """
	<event uid="route-1" type="b-m-r"><detail><contact callsign="Alpha"/>\
	<link point="33.1204,-107.2448,0"/><link point="33.1216,-107.2433,0"/></detail></event>
	"""

	@Test func manifestIsStoredInTheManifestFolder() throws {
		let package = try #require(RouteDataPackageGenerator.generateDataPackage(routeXml: routeXml))

		let files = zipEntryNames(package.zipData).filter { !$0.hasSuffix("/") }.sorted()
		#expect(files == ["route_pkg_route-1/MANIFEST/manifest.xml", "route_pkg_route-1/route-1.kml"])
	}

	/// Entry names from the zip's central directory.
	private func zipEntryNames(_ zip: Data) -> [String] {
		let bytes = [UInt8](zip)
		func word(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
		var names: [String] = []
		var at = 0
		while at + 46 <= bytes.count {
			guard bytes[at] == 0x50, bytes[at + 1] == 0x4B, bytes[at + 2] == 0x01, bytes[at + 3] == 0x02 else {
				at += 1
				continue
			}
			let nameEnd = at + 46 + word(at + 28)
			guard nameEnd <= bytes.count else { break }
			names.append(String(decoding: bytes[(at + 46)..<nameEnd], as: UTF8.self))
			at = nameEnd + word(at + 30) + word(at + 32)
		}
		return names
	}
}
