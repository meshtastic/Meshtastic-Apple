//
//  OfflineRasterTileOverlayTests.swift
//  MeshtasticTests
//
//  Copyright(c) Garth Vander Houwen 12/19/26.
//
import CoreGraphics
import Foundation
import ImageIO
import MapKit
import Testing
import UniformTypeIdentifiers
@testable import Meshtastic

@Suite("Offline raster tile overlay")
struct OfflineRasterTileOverlayTests {

	typealias TilePath = OfflineRasterTileOverlay.TilePath

	/// A raster archive held in memory: one tile per address it was given.
	private final class FakeSource: OfflineTileSource {
		var tiles: [TilePath: Data] = [:]
		let tileMinZoom: UInt8
		let tileMaxZoom: UInt8
		let geographicBounds: GeoBounds?
		let isVectorTiles = false

		init(minZoom: UInt8, maxZoom: UInt8, bounds: GeoBounds) {
			tileMinZoom = minZoom
			tileMaxZoom = maxZoom
			geographicBounds = bounds
		}

		func tileData(z: UInt8, x: UInt32, y: UInt32) -> Data? {
			guard z >= tileMinZoom, z <= tileMaxZoom else { return nil }
			return tiles[TilePath(z: Int(z), x: Int(x), y: Int(y))]
		}
	}

	private static let world = GeoBounds(minLon: -180, minLat: -85, maxLon: 180, maxLat: 85)

	private struct RGB: Equatable {
		let red: UInt8
		let green: UInt8
		let blue: UInt8
	}

	private static let red = RGB(red: 255, green: 0, blue: 0)
	private static let green = RGB(red: 0, green: 255, blue: 0)
	private static let blue = RGB(red: 0, green: 0, blue: 255)
	private static let white = RGB(red: 255, green: 255, blue: 255)

	/// A 256 px tile with a different color in each quarter: red top left, green top right,
	/// blue bottom left, white bottom right.
	private static func quarteredTile() throws -> Data {
		let side = 256
		let context = try #require(CGContext(
			data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
			space: CGColorSpaceCreateDeviceRGB(),
			bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
		))
		// The context's origin is bottom left.
		let quarters: [(CGRect, RGB)] = [
			(CGRect(x: 0, y: 128, width: 128, height: 128), red),
			(CGRect(x: 128, y: 128, width: 128, height: 128), green),
			(CGRect(x: 0, y: 0, width: 128, height: 128), blue),
			(CGRect(x: 128, y: 0, width: 128, height: 128), white)
		]
		for (rect, color) in quarters {
			context.setFillColor(red: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255, alpha: 1)
			context.fill(rect)
		}
		let image = try #require(context.makeImage())
		let data = NSMutableData()
		let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
		CGImageDestinationAddImage(destination, image, nil)
		#expect(CGImageDestinationFinalize(destination))
		return data as Data
	}

	/// The color at a point of an encoded tile, measured from the top left as fractions.
	private static func color(in data: Data, atX fractionX: Double, y fractionY: Double) throws -> RGB {
		let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
		let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
		var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
		let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
			guard let context = CGContext(
				data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
				bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
				bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
			) else { return false }
			context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
			return true
		}
		#expect(drawn)
		// Row 0 of the buffer is the top of the image.
		let column = min(image.width - 1, Int(fractionX * Double(image.width)))
		let row = min(image.height - 1, Int(fractionY * Double(image.height)))
		let offset = (row * image.width + column) * 4
		return RGB(red: pixels[offset], green: pixels[offset + 1], blue: pixels[offset + 2])
	}

	private static func size(of data: Data) throws -> CGSize {
		let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
		let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
		return CGSize(width: image.width, height: image.height)
	}

	// MARK: - Tile arithmetic

	@Test("a tile one zoom past the file is a quarter of its parent")
	func oneLevelCrop() {
		let crops = OfflineRasterTileOverlay.ancestorCrops(of: TilePath(z: 5, x: 11, y: 6), minZoom: 2, maxZoom: 4)
		#expect(crops.first == OfflineRasterTileOverlay.AncestorCrop(
			tile: TilePath(z: 4, x: 5, y: 3), originX: 0.5, originY: 0, size: 0.5
		))
	}

	@Test("ancestors run from the nearest zoom up, within the file's zooms")
	func ancestorRange() {
		let crops = OfflineRasterTileOverlay.ancestorCrops(of: TilePath(z: 8, x: 200, y: 100), minZoom: 5, maxZoom: 6)
		#expect(crops.map(\.tile) == [TilePath(z: 6, x: 50, y: 25), TilePath(z: 5, x: 25, y: 12)])
		#expect(crops.map(\.size) == [0.25, 0.125])
		// 200 = 50 * 4 + 0, 100 = 25 * 4 + 0; 200 = 25 * 8 + 0, 100 = 12 * 8 + 4.
		#expect(crops.map(\.originX) == [0, 0])
		#expect(crops.map(\.originY) == [0, 0.5])
	}

	@Test("a tile inside the file's zooms can still fall back to a shallower one")
	func ancestorsInsideRange() {
		let crops = OfflineRasterTileOverlay.ancestorCrops(of: TilePath(z: 6, x: 9, y: 9), minZoom: 4, maxZoom: 10)
		#expect(crops.map(\.tile.z) == [5, 4])
	}

	@Test("nothing is enlarged from further up than the limit")
	func ancestorLimit() {
		let limit = OfflineRasterTileOverlay.maxAncestorLevels
		let within = OfflineRasterTileOverlay.ancestorCrops(of: TilePath(z: 4 + limit, x: 0, y: 0), minZoom: 0, maxZoom: 4)
		#expect(within.map(\.tile.z) == [4])
		let beyond = OfflineRasterTileOverlay.ancestorCrops(of: TilePath(z: 5 + limit, x: 0, y: 0), minZoom: 0, maxZoom: 4)
		#expect(beyond.isEmpty)
	}

	@Test("the file's shallowest zoom has no ancestors")
	func noAncestorsAtMinimum() {
		#expect(OfflineRasterTileOverlay.ancestorCrops(of: TilePath(z: 3, x: 1, y: 1), minZoom: 3, maxZoom: 9).isEmpty)
	}

	@Test("tiles are matched against the file's area")
	func intersection() {
		// Roughly Honshu.
		let japan = GeoBounds(minLon: 135, minLat: 34, maxLon: 140, maxLat: 37)
		// Zoom 2: x 3 spans 90°E to 180°, y 1 spans 0° to about 66°N.
		#expect(OfflineRasterTileOverlay.intersects(TilePath(z: 2, x: 3, y: 1), bounds: japan))
		#expect(!OfflineRasterTileOverlay.intersects(TilePath(z: 2, x: 0, y: 1), bounds: japan))
		#expect(!OfflineRasterTileOverlay.intersects(TilePath(z: 2, x: 3, y: 2), bounds: japan))
	}

	// MARK: - Serving tiles

	@Test("a tile the file holds is served as it is")
	func servesStoredTile() throws {
		let source = FakeSource(minZoom: 2, maxZoom: 2, bounds: Self.world)
		let stored = try Self.quarteredTile()
		source.tiles[TilePath(z: 2, x: 1, y: 1)] = stored
		let overlay = OfflineRasterTileOverlay(source: source, bounds: Self.world)
		#expect(overlay.tileData(for: TilePath(z: 2, x: 1, y: 1)) == stored)
	}

	@Test("past the file's deepest zoom each tile is the matching quarter of its parent")
	func enlargesParentQuarters() throws {
		let source = FakeSource(minZoom: 2, maxZoom: 2, bounds: Self.world)
		source.tiles[TilePath(z: 2, x: 1, y: 1)] = try Self.quarteredTile()
		let overlay = OfflineRasterTileOverlay(source: source, bounds: Self.world)

		let expected: [(TilePath, RGB)] = [
			(TilePath(z: 3, x: 2, y: 2), Self.red),
			(TilePath(z: 3, x: 3, y: 2), Self.green),
			(TilePath(z: 3, x: 2, y: 3), Self.blue),
			(TilePath(z: 3, x: 3, y: 3), Self.white)
		]
		for (tile, color) in expected {
			let data = try #require(overlay.tileData(for: tile), "\(tile)")
			#expect(try Self.size(of: data) == CGSize(width: 256, height: 256))
			// Solid across the tile: the middle and near each corner.
			for (x, y) in [(0.5, 0.5), (0.05, 0.05), (0.95, 0.05), (0.05, 0.95), (0.95, 0.95)] {
				#expect(try Self.color(in: data, atX: x, y: y) == color, "\(tile) at \(x), \(y)")
			}
		}
	}

	@Test("two zooms past the file a tile is the matching sixteenth")
	func enlargesTwoLevels() throws {
		let source = FakeSource(minZoom: 2, maxZoom: 2, bounds: Self.world)
		source.tiles[TilePath(z: 2, x: 1, y: 1)] = try Self.quarteredTile()
		let overlay = OfflineRasterTileOverlay(source: source, bounds: Self.world)
		// The parent's bottom-right quarter is white; its top-left sixteenth is the tile at (6, 6).
		let data = try #require(overlay.tileData(for: TilePath(z: 4, x: 6, y: 6)))
		#expect(try Self.color(in: data, atX: 0.5, y: 0.5) == Self.white)
		// The parent's top-right quarter is green; its bottom-left sixteenth is the tile at (6, 5).
		let other = try #require(overlay.tileData(for: TilePath(z: 4, x: 6, y: 5)))
		#expect(try Self.color(in: other, atX: 0.5, y: 0.5) == Self.green)
	}

	@Test("a gap inside the file's zooms is filled from the zoom above it")
	func fillsGapFromParent() throws {
		let source = FakeSource(minZoom: 2, maxZoom: 3, bounds: Self.world)
		source.tiles[TilePath(z: 2, x: 1, y: 1)] = try Self.quarteredTile()
		let overlay = OfflineRasterTileOverlay(source: source, bounds: Self.world)
		let data = try #require(overlay.tileData(for: TilePath(z: 3, x: 3, y: 2)))
		#expect(try Self.color(in: data, atX: 0.5, y: 0.5) == Self.green)
	}

	@Test("nothing is served where the file has no tile at any zoom")
	func nothingWithoutData() throws {
		let source = FakeSource(minZoom: 2, maxZoom: 2, bounds: Self.world)
		source.tiles[TilePath(z: 2, x: 1, y: 1)] = try Self.quarteredTile()
		let overlay = OfflineRasterTileOverlay(source: source, bounds: Self.world)
		#expect(overlay.tileData(for: TilePath(z: 2, x: 0, y: 0)) == nil)
		#expect(overlay.tileData(for: TilePath(z: 3, x: 0, y: 0)) == nil)
		// Shallower than the file goes.
		#expect(overlay.tileData(for: TilePath(z: 1, x: 0, y: 0)) == nil)
	}

	@Test("nothing is served outside the file's area")
	func nothingOutsideBounds() throws {
		let east = GeoBounds(minLon: 10, minLat: -80, maxLon: 170, maxLat: 80)
		let source = FakeSource(minZoom: 2, maxZoom: 2, bounds: east)
		// A stray tile west of the stated area.
		source.tiles[TilePath(z: 2, x: 0, y: 1)] = try Self.quarteredTile()
		let overlay = OfflineRasterTileOverlay(source: source, bounds: east)
		#expect(overlay.tileData(for: TilePath(z: 2, x: 0, y: 1)) == nil)
	}

	@Test("the overlay covers the file's area and stays drawn past its deepest zoom")
	func overlayExtent() {
		let japan = GeoBounds(minLon: 135, minLat: 34, maxLon: 140, maxLat: 37)
		let overlay = OfflineRasterTileOverlay(source: FakeSource(minZoom: 6, maxZoom: 14, bounds: japan), bounds: japan)
		#expect(overlay.minimumZ == 6)
		#expect(overlay.maximumZ > 14)
		#expect(!overlay.canReplaceMapContent)

		let rect = overlay.boundingMapRect
		#expect(rect.contains(MKMapPoint(CLLocationCoordinate2D(latitude: 35.5, longitude: 137.5))))
		#expect(!rect.contains(MKMapPoint(CLLocationCoordinate2D(latitude: 35.5, longitude: 141))))
		#expect(!rect.contains(MKMapPoint(CLLocationCoordinate2D(latitude: 38, longitude: 137.5))))
	}

	@Test("a basemap layer goes under the overlays that belong above it")
	func insertionIndex() {
		let raster = ClusterMapOverlayStyle.rasterBasemapOrder
		let vector = ClusterMapOverlayStyle.vectorBasemapOrder
		// Vector map pieces, then hillshade and a route: the raster map goes between.
		#expect(ClusterMapOverlayStyle.insertionIndex(for: raster, among: [vector, vector, 0, 0]) == 2)
		// A second raster map goes over the first.
		#expect(ClusterMapOverlayStyle.insertionIndex(for: raster, among: [vector, raster, 0]) == 2)
		#expect(ClusterMapOverlayStyle.insertionIndex(for: vector, among: [raster, 0]) == 0)
		// Nothing above it, and ordinary overlays, go on top.
		#expect(ClusterMapOverlayStyle.insertionIndex(for: raster, among: [vector]) == nil)
		#expect(ClusterMapOverlayStyle.insertionIndex(for: raster, among: []) == nil)
		#expect(ClusterMapOverlayStyle.insertionIndex(for: 0, among: [vector, 0]) == nil)
	}

	@Test("under-the-labels overlays come up over a raster map, basemap layers and the rest stay")
	func raisedOverRaster() {
		let line = MKPolyline()
		let contour = ClusterMapOverlay(id: "contour", overlay: line, style: ClusterMapOverlayStyle(level: .aboveRoads)).raisedOverRaster()
		#expect(contour.style.level == .aboveLabels)
		#expect(contour.id != AnyHashable("contour"))
		#expect(contour.overlay === line)
		#expect(contour.style.zOrder > ClusterMapOverlayStyle.rasterBasemapOrder)
		#expect(contour.style.zOrder < 0)

		var basemapStyle = ClusterMapOverlayStyle(level: .aboveRoads)
		basemapStyle.zOrder = ClusterMapOverlayStyle.vectorBasemapOrder
		let basemap = ClusterMapOverlay(id: "basemap", overlay: line, style: basemapStyle).raisedOverRaster()
		#expect(basemap.style.level == .aboveRoads)
		#expect(basemap.id == AnyHashable("basemap"))

		let route = ClusterMapOverlay(id: "route", overlay: line, style: ClusterMapOverlayStyle()).raisedOverRaster()
		#expect(route.id == AnyHashable("route"))
		#expect(route.style.zOrder == 0)
	}

	@Test("the empty tile is a valid image")
	func emptyTileDecodes() throws {
		#expect(try Self.size(of: OfflineRasterTileOverlay.emptyTile) == CGSize(width: 1, height: 1))
	}
}
