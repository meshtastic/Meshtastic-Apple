//
//  QueueModelExecutor.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/22/26.
//

import Foundation
import SwiftData

/// A model executor that always runs its actor's work on its own serial queue.
///
/// SwiftData's `DefaultSerialModelExecutor`, which `@ModelActor` uses, runs a call on the
/// caller's thread when the caller is the main actor. Every `await` from main-actor code then
/// does the actor's fetches and saves on the main thread, wherever the actor was created.
/// This executor hands every job to its queue, so the main thread only waits on the `await`.
///
/// It makes its context on that queue. On iOS 17 a context made on the main thread belongs to
/// the main thread: SwiftData processes its changes from the main run loop, which then races
/// the queue's writes and crashes.
final class QueueModelExecutor: ModelExecutor, SerialExecutor, @unchecked Sendable {

	let modelContext: ModelContext
	private let queue: DispatchQueue

	init(modelContainer: ModelContainer, label: String, qos: DispatchQoS = .userInitiated) {
		let queue = DispatchQueue(label: label, qos: qos)
		self.queue = queue
		self.modelContext = queue.sync { ModelContext(modelContainer) }
	}

	func enqueue(_ job: consuming ExecutorJob) {
		let job = UnownedJob(job)
		let executor = asUnownedSerialExecutor()
		queue.async {
			job.runSynchronously(on: executor)
		}
	}

	func asUnownedSerialExecutor() -> UnownedSerialExecutor {
		UnownedSerialExecutor(ordinary: self)
	}
}
