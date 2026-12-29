//
//  ImageDraft.swift
//  Meshtastic
//
//  The one unfinished image a conversation can keep.
//

import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image left unfinished, as it is written to disk.
struct ImageDraft: Codable, Equatable, Sendable {
	static let currentVersion = 1

	/// The radio's node number is in both keys, since channel numbers and message histories are one radio's.
	static func key(radio: Int64, user: Int64) -> String { "\(radio)-user-\(user)" }
	static func key(radio: Int64, channel: Int32) -> String { "\(radio)-channel-\(channel)" }

	var version = ImageDraft.currentVersion
	var items: [SketchItem] = []
	/// The photo as decoded, so at most `PhotoPixels.maxSide` on a side, as a PNG.
	var photo: Data?
	var quarterTurns = 0
	var transform = PhotoTransform()
	var adjust = PhotoAdjust()
	var shape = ComposeShape.square
	var look = ComposeLook.auto
	var band: ComposeColorBand?
	var argb: UInt32 = 0xFF000000
	var lineWidth = ComposeLineWidth.medium
	var fill = false
	var textSize = ComposeTextSize.medium
	var textBackground = false
	var textAlignment = ComposeAlignment.left

	/// Whether the numbers are ones the editor can have written. The encoder aborts on some others.
	var isSound: Bool {
		func isNear(_ values: CGFloat...) -> Bool { values.allSatisfy { abs($0) <= 100_000 } }
		func isSound(_ item: SketchItem) -> Bool {
			switch item.shape {
			case let .stroke(points, width, _):
				return !points.isEmpty && isNear(width) && points.allSatisfy { isNear($0.x, $0.y) }
			case let .line(from, to, width, _):
				return isNear(from.x, from.y, to.x, to.y, width)
			case let .box(rect, width, _, _):
				return isNear(rect.minX, rect.minY, rect.width, rect.height, width)
			case let .label(label):
				return isNear(label.origin.x, label.origin.y, label.boxWidth ?? 0)
					&& SketchItem.Label.sizeRange.contains(label.fontSize)
			}
		}
		return (0..<4).contains(quarterTurns) && PhotoTransform.zoomRange.contains(transform.zoom)
			&& items.allSatisfy(isSound)
	}
}

/// Drafts in app-private storage, one file for each conversation, left out of backups.
struct ImageDraftStore: Sendable {
	/// A draft not saved again for this long is removed.
	static let maxAge: TimeInterval = 30 * 86_400

	let directory: URL

	static let shared = ImageDraftStore(
		directory: URL.applicationSupportDirectory.appending(path: "ImageDrafts", directoryHint: .isDirectory)
	)

	/// The draft and its photo. One that cannot be read is deleted.
	func load(_ key: String) -> (draft: ImageDraft, photo: PhotoPixels?)? {
		guard let data = try? Data(contentsOf: file(key)) else { return nil }
		if let draft = try? JSONDecoder().decode(ImageDraft.self, from: data),
		   draft.version == ImageDraft.currentVersion, draft.isSound {
			guard let png = draft.photo else { return (draft, nil) }
			if let photo = PhotoPixels.decode(png) { return (draft, photo) }
		}
		delete(key)
		return nil
	}

	func save(_ draft: ImageDraft, for key: String) throws {
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		var values = URLResourceValues()
		values.isExcludedFromBackup = true
		var folder = directory
		try folder.setResourceValues(values)
		try JSONEncoder().encode(draft).write(
			to: file(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
		)
	}

	func delete(_ key: String) {
		try? FileManager.default.removeItem(at: file(key))
	}

	/// The drafts of every conversation of `radio`, or of every radio.
	func deleteAll(radio: Int64? = nil) {
		for file in files() where radio.map({ file.lastPathComponent.hasPrefix("\($0)-") }) ?? true {
			try? FileManager.default.removeItem(at: file)
		}
	}

	/// Removes the drafts older than `maxAge`, never the one under `key`.
	func sweep(keeping key: String?, now: Date = .now) {
		let kept = key.map { file($0).lastPathComponent }
		for file in files() where file.lastPathComponent != kept {
			let saved = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
			if let saved, now.timeIntervalSince(saved) > Self.maxAge {
				try? FileManager.default.removeItem(at: file)
			}
		}
	}

	private func files() -> [URL] {
		(try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
	}

	private func file(_ key: String) -> URL {
		directory.appending(path: "\(key).json")
	}
}

/// One editor's hold on its conversation's draft, from opening to closing.
@MainActor
final class ImageDraftSlot {
	/// Nil with no radio connected, and then nothing is kept.
	let key: String?
	private let store: ImageDraftStore
	/// Whether the stored draft has been read, so that an empty editor may delete it.
	private(set) var isOpened = false
	private(set) var isClosed = false

	init(key: String?, store: ImageDraftStore) {
		self.key = key
		self.store = store
	}

	/// The stored draft, read and decoded off the main actor. Old drafts of other conversations go first.
	func open() async -> (draft: ImageDraft, photo: PhotoPixels?)? {
		let store = store
		let key = key
		let saved = await Task.detached {
			store.sweep(keeping: key)
			return key.flatMap { store.load($0) }
		}.value
		isOpened = true
		return saved
	}

	/// Nothing once closed: what was sent or discarded must not come back. An image with nothing in it
	/// keeps no draft.
	func save(_ draft: ImageDraft) throws {
		guard let key, !isClosed else { return }
		if !draft.items.isEmpty || draft.photo != nil {
			try store.save(draft, for: key)
		} else if isOpened {
			store.delete(key)
		}
	}

	func close(deletingDraft: Bool) {
		if let key, deletingDraft, isOpened { store.delete(key) }
		isClosed = true
	}
}

extension PhotoPixels {
	func pngData() -> Data? {
		let data = NSMutableData()
		guard let image = cgImage(),
			  let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
		else { return nil }
		CGImageDestinationAddImage(destination, image, nil)
		return CGImageDestinationFinalize(destination) ? data as Data : nil
	}
}
