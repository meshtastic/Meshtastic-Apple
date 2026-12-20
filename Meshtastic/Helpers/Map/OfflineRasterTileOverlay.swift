//
//  OfflineRasterTileOverlay.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/19/26.
//
//  Draws an imported raster map (PNG, JPEG or WebP tiles in an MBTiles or PMTiles file)
//  on the map. Tiles come straight from the file; nothing touches the network.
//

import CoreGraphics
import Foundation
import ImageIO
import MapKit
import UniformTypeIdentifiers

final class OfflineRasterTileOverlay: MKTileOverlay, @unchecked Sendable {

	/// A tile address in the slippy-map scheme (row 0 at the top).
	struct TilePath: Equatable, Hashable, Sendable {
		let z: Int
		let x: Int
		let y: Int
	}

	/// A tile cut from a shallower one: which tile to read, and the part of it to keep, as
	/// fractions of its width and height measured from the top left.
	struct AncestorCrop: Equatable, Sendable {
		let tile: TilePath
		let originX: Double
		let originY: Double
		let size: Double
	}

	/// How many zooms above a missing tile to look for one to enlarge. Six zooms in, a 256 px
	/// tile is stretched from 4 px, which is past useful; beyond that nothing is drawn.
	static let maxAncestorLevels = 6

	// The archives lock their own reads; the cache is thread-safe. Nothing else is mutable.
	private let source: OfflineTileSource
	private let bounds: GeoBounds
	private let sourceMinZoom: Int
	private let sourceMaxZoom: Int
	private let ancestorImages = NSCache<NSString, CGImage>()

	init(source: OfflineTileSource, bounds: GeoBounds) {
		self.source = source
		self.bounds = bounds
		sourceMinZoom = Int(source.tileMinZoom)
		sourceMaxZoom = Int(source.tileMaxZoom)
		super.init(urlTemplate: nil)
		tileSize = CGSize(width: 256, height: 256)
		canReplaceMapContent = false
		minimumZ = sourceMinZoom
		// MapKit stops drawing an overlay past its maximum, so this stays open and zooms past
		// the file's own detail are filled from the deepest tiles it has.
		maximumZ = 22
		ancestorImages.countLimit = 24
	}

	/// Only the file's own area, so MapKit asks for no tiles outside it.
	override var boundingMapRect: MKMapRect {
		let topLeft = MKMapPoint(CLLocationCoordinate2D(latitude: min(bounds.maxLat, 85.0511), longitude: bounds.minLon))
		let bottomRight = MKMapPoint(CLLocationCoordinate2D(latitude: max(bounds.minLat, -85.0511), longitude: bounds.maxLon))
		return MKMapRect(
			x: topLeft.x,
			y: topLeft.y,
			width: max(0, bottomRight.x - topLeft.x),
			height: max(0, bottomRight.y - topLeft.y)
		)
	}

	override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
		let tile = TilePath(z: path.z, x: path.x, y: path.y)
		DispatchQueue.global(qos: .userInitiated).async { [self] in
			// A tile the file doesn't have is an empty tile, not an error: MapKit retries errors.
			result(tileData(for: tile) ?? Self.emptyTile, nil)
		}
	}

	/// The image for a tile: the file's own tile when it has one, else the matching part of
	/// the nearest shallower tile, enlarged. Nil when the file has nothing for that spot.
	func tileData(for tile: TilePath) -> Data? {
		guard tile.z >= sourceMinZoom, Self.intersects(tile, bounds: bounds) else { return nil }
		if tile.z <= sourceMaxZoom, let data = read(tile) {
			return data
		}
		for crop in Self.ancestorCrops(of: tile, minZoom: sourceMinZoom, maxZoom: sourceMaxZoom) {
			guard let image = ancestorImage(crop.tile) else { continue }
			return Self.render(image, crop: crop)
		}
		return nil
	}

	private func read(_ tile: TilePath) -> Data? {
		source.tileData(z: UInt8(tile.z), x: UInt32(tile.x), y: UInt32(tile.y))
	}

	/// One parent tile serves many enlarged tiles, so its decoded image is kept.
	private func ancestorImage(_ tile: TilePath) -> CGImage? {
		let key = "\(tile.z)/\(tile.x)/\(tile.y)" as NSString
		if let cached = ancestorImages.object(forKey: key) { return cached }
		guard let data = read(tile),
			  let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
			  let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else { return nil }
		ancestorImages.setObject(image, forKey: key)
		return image
	}

	// MARK: - Tile arithmetic

	/// The shallower tiles that cover `tile`, nearest first, each with the part of it that
	/// `tile` occupies. Only zooms the file holds, and no further up than `maxAncestorLevels`.
	static func ancestorCrops(of tile: TilePath, minZoom: Int, maxZoom: Int) -> [AncestorCrop] {
		let deepest = min(tile.z - 1, maxZoom)
		let shallowest = max(minZoom, tile.z - maxAncestorLevels, 0)
		guard deepest >= shallowest else { return [] }
		return stride(from: deepest, through: shallowest, by: -1).map { zoom in
			let levels = tile.z - zoom
			let perSide = 1 << levels
			let size = 1 / Double(perSide)
			return AncestorCrop(
				tile: TilePath(z: zoom, x: tile.x >> levels, y: tile.y >> levels),
				originX: Double(tile.x & (perSide - 1)) * size,
				originY: Double(tile.y & (perSide - 1)) * size,
				size: size
			)
		}
	}

	/// Whether any part of the tile lies inside the file's area.
	static func intersects(_ tile: TilePath, bounds: GeoBounds) -> Bool {
		guard tile.z >= 0, tile.z <= 30 else { return false }
		let box = GeoBounds.tile(z: tile.z, x: tile.x, y: tile.y)
		return box.minLon < bounds.maxLon && box.maxLon > bounds.minLon
			&& box.minLat < bounds.maxLat && box.maxLat > bounds.minLat
	}

	// MARK: - Rendering

	/// Cuts the crop out of the parent image and enlarges it to a full tile.
	static func render(_ image: CGImage, crop: AncestorCrop) -> Data? {
		let side = 256
		guard let context = CGContext(
			data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
			space: CGColorSpaceCreateDeviceRGB(),
			bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
		) else { return nil }
		context.interpolationQuality = .high
		// Draw the whole parent scaled up so the wanted part lands on the tile. The context's
		// origin is bottom left; the crop's is top left.
		let scale = Double(side) / crop.size
		let drawRect = CGRect(
			x: -crop.originX * scale,
			y: -(1 - crop.originY - crop.size) * scale,
			width: scale,
			height: scale
		)
		context.draw(image, in: drawRect)
		guard let output = context.makeImage() else { return nil }
		return pngData(output)
	}

	private static func pngData(_ image: CGImage) -> Data? {
		let data = NSMutableData()
		guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
		CGImageDestinationAddImage(destination, image, nil)
		guard CGImageDestinationFinalize(destination) else { return nil }
		return data as Data
	}

	/// 1×1 transparent PNG for spots the file doesn't cover.
	static let emptyTile: Data = {
		guard let context = CGContext(
			data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
			space: CGColorSpaceCreateDeviceRGB(),
			bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
		), let image = context.makeImage(), let data = pngData(image) else { return Data() }
		return data
	}()
}
