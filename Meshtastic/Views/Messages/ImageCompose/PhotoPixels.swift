//
//  PhotoPixels.swift
//  Meshtastic
//

import CoreGraphics
import Foundation
import ImageIO

/// A decoded photo as kim4 takes it: BGRA, premultiplied, little-endian, no row padding.
struct PhotoPixels: Sendable, Equatable {
	/// The longest side a picked photo is decoded to.
	static let maxSide = 2048

	let id = UUID()
	let width: Int
	let height: Int
	let bgra: Data
	let kept = EncoderPhoto()

	static func == (lhs: PhotoPixels, rhs: PhotoPixels) -> Bool {
		lhs.id == rhs.id
	}

	/// Decodes an image file with its orientation applied, no longer than `maxSide` on either side.
	static func decode(_ data: Data, maxSide: Int = PhotoPixels.maxSide) -> PhotoPixels? {
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceShouldCacheImmediately: true,
			kCGImageSourceThumbnailMaxPixelSize: maxSide
		]
		guard let source = CGImageSourceCreateWithData(data as CFData, nil),
			  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
			  let space = CGColorSpace(name: CGColorSpace.sRGB)
		else { return nil }
		let width = image.width
		let height = image.height
		var bytes = Data(count: width * height * 4)
		let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
			guard let context = CGContext(
				data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
				space: space, bitmapInfo: bitmapInfo
			) else { return false }
			context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
			return true
		}
		return drawn ? PhotoPixels(width: width, height: height, bgra: bytes) : nil
	}

	/// The photo turned a quarter turn clockwise.
	func rotated() -> PhotoPixels {
		var turned = Data(count: bgra.count)
		turned.withUnsafeMutableBytes { target in
			bgra.withUnsafeBytes { source in
				let from = source.bindMemory(to: UInt32.self)
				let to = target.bindMemory(to: UInt32.self)
				for y in 0..<width {
					for x in 0..<height {
						to[y * height + x] = from[(height - 1 - x) * width + y]
					}
				}
			}
		}
		return PhotoPixels(width: height, height: width, bgra: turned)
	}

	/// The color at a pixel as opaque 0xAARRGGBB, clamped to the photo.
	func argb(x: Int, y: Int) -> UInt32 {
		let offset = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
		let pixel = [UInt8](bgra[bgra.startIndex + offset..<bgra.startIndex + offset + 4])
		let alpha = Int(pixel[3])
		guard alpha > 0 else { return 0xFFFFFFFF }
		func plain(_ value: UInt8) -> UInt32 { UInt32(min(Int(value) * 255 / alpha, 255)) }
		return 0xFF000000 | plain(pixel[2]) << 16 | plain(pixel[1]) << 8 | plain(pixel[0])
	}

	func cgImage() -> CGImage? {
		guard let provider = CGDataProvider(data: bgra as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
		return CGImage(
			width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
			bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo), provider: provider, decode: nil,
			shouldInterpolate: true, intent: .defaultIntent
		)
	}

	private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
}
