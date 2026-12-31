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

		#expect(package.zipData.range(of: Data("/MANIFEST/manifest.xml".utf8)) != nil)
		#expect(package.zipData.range(of: Data("/route-1.kml".utf8)) != nil)
	}
}
