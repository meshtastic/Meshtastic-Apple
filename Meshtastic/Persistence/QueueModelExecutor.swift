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
final class QueueModelExecutor: ModelExecutor, SerialExecutor, @unchecked Sendable {

	let modelContext: ModelContext
	private let queue: DispatchQueue

	init(modelContext: ModelContext, label: String, qos: DispatchQoS = .userInitiated) {
		self.modelContext = modelContext
		self.queue = DispatchQueue(label: label, qos: qos)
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
