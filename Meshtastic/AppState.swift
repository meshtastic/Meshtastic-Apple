import Combine
import MeshtasticProtobufs
import OSLog
@preconcurrency import SwiftData
import SwiftUI

/// A contact parsed from a shared contact URL, waiting for the user to
/// confirm the import. The original base64url payload is kept so the
/// encoded `manually_verified` bit reaches the radio untouched.
struct PendingContact: Identifiable {
	let id = UUID()
	let contact: SharedContact
	let base64UrlString: String
	let exchangeRequested: Bool
}

extension NSNotification.Name {
	/// Posted whenever message read-state changes anywhere (new message saved,
	/// messages marked read in a list, Siri/CarPlay read-aloud). Observers that
	/// display unread state (badge counts, the CarPlay list templates) refresh on
	/// it — before this existed the CarPlay templates only refreshed on
	/// connect/disconnect and went stale for the whole drive.
	/// (NSNotification.Name, not Notification.Name — the app defines its own
	/// `Notification` model type which shadows Foundation's in some files.)
	static let meshMessagesDidChange = NSNotification.Name("MeshMessagesDidChange")

	/// Posted when the radio reports something about a firmware update it was asked to start.
	/// The firmware answers an OTA request with a client notification saying what it did —
	/// rebooting into update mode, or why it would not: no OTA loader, a loader that does not
	/// do this transport, a bad hash. The update sheet shows it instead of waiting to time out
	/// on a device that was never coming. The message is the notification object.
	static let otaDeviceNotice = NSNotification.Name("OTADeviceNotice")
}

/// A route with no main window of its own: a notification tap, or a button in the visionOS
/// spatial map volume. The active main window takes it.
struct PendingRoute: Equatable {
	let id = UUID()
	let url: URL
	/// The window that takes it also comes to the front, for a route asked for from another window.
	var bringForward = false
}

class AppState: ObservableObject {

	/// One router per open window. A store reset pops every registered router;
	/// each window keeps its own tab. See `SceneRouters`.
	let sceneRouters = SceneRouters()
	/// Set by a notification response. Claimed by the active main window.
	@Published var pendingRoute: PendingRoute?
	/// How many main windows are showing. Scene configuration names are nil on visionOS, so the
	/// scene list can't tell a main window from the spatial map volume.
	@Published var mainWindowCount = 0
	/// A one-shot ask for the open main windows to come to the front, from a button on a panel in
	/// the visionOS immersive space that stands in for a control only a window can show. Every main
	/// window answers it.
	@Published var mainWindowForwardRequest: UUID?
	/// Initial tab for a debug performance seed, applied once by the first main window.
	var launchNavigation: NavigationState?
	@Published var unreadChannelMessages: Int
	@Published var unreadDirectMessages: Int
	/// Bumped after a node-switch restore to force @Query-backed views to rebuild and
	/// refetch, so they drop objects cached from the previous node's database. Applied
	/// as `.id(appState.databaseResetID)` on the root content view.
	@Published var databaseResetID = UUID()
	/// True while a node switch is clearing/swapping the SwiftData container. ContentView
	/// replaces the whole tab tree with a lightweight non-SwiftData placeholder for the
	/// duration, so no @Query subscription exists while the store underneath it is cleared,
	/// destroyed, or repointed. Without this, the _SwiftData_SwiftUI bridge can process a
	/// store-change notification against the swapped-out context and trap (SIGTRAP,
	/// Datadog issue 324bff02-6b22-11f1, first seen 2.7.13 — the "repeatable crash when
	/// switching nodes"). The databaseResetID bump alone runs AFTER the swap, which is
	/// too late for subscriptions that are live during it.
	@Published var isDatabaseResetting = false
	/// How many store operations are holding the reset gate up. The gate comes down when the
	/// last one lets go, so one reset finishing cannot mount views under another still running.
	private var databaseResetHolders = 0
	/// The unmount in progress, or finished, for the current hold. Later holders wait on it.
	private var databaseResetGateRaise: Task<Void, Never>?
	/// True while StoreUpgrade brings older data into the store. Set together with
	/// `isDatabaseResetting`, which keeps views off the store; this only changes what the
	/// placeholder says.
	@Published var isUpgradingStore = false
	/// Bumped immediately after the SwiftData container is recreated (rebindToCurrentContainer)
	/// so the scene body re-evaluates and `.modelContainer(...)` hands the NEW container to the
	/// environment. @Query subscriptions then re-bind in place — no view teardown. This is the
	/// counterpart to `databaseResetID`, which changes root identity and unmounts the whole
	/// tree: identity churn mid-switch is what produced the UIKit/CoreAnimation dead-view
	/// SIGTRAPs on device, so container delivery must never ride on it.
	@Published var containerStamp = UUID()
	var totalUnreadMessages: Int {
		unreadChannelMessages + unreadDirectMessages
	}
	private var cancellables: Set<AnyCancellable> = []

	/// Takes every view off the store and keeps them off until `lowerDatabaseResetGate()`.
	/// Returns once the unmount has committed. Each call must be paired with one lower.
	///
	/// The hold is counted before the first suspension, so a second reset that starts while the
	/// first is still unmounting joins it instead of raising the gate again.
	///
	/// The order was learned from crash reports on the radio switch: let a dialog finish
	/// dismissing with the tree intact, swap the tree without animation (an animated List
	/// removal asserts when its data changes mid-flight), then let the unmount commit before
	/// the store changes.
	@MainActor
	func raiseDatabaseResetGate() async {
		databaseResetHolders += 1
		if databaseResetGateRaise == nil, !isDatabaseResetting {
			databaseResetGateRaise = Task { @MainActor [weak self] in
				self?.sceneRouters.popAllStacks()
				try? await Task.sleep(for: .milliseconds(350))
				var transaction = Transaction()
				transaction.disablesAnimations = true
				withTransaction(transaction) { self?.isDatabaseResetting = true }
				await Task.yield()
				try? await Task.sleep(for: .milliseconds(300))
			}
		}
		await databaseResetGateRaise?.value
	}

	/// Holds the gate without waiting, for work that starts before the first frame, when
	/// there is nothing mounted to take down.
	@MainActor
	func holdDatabaseResetGateBeforeFirstFrame() {
		databaseResetHolders += 1
		isDatabaseResetting = true
	}

	/// Lets go of one hold. Views mount again when the last holder lets go.
	@MainActor
	func lowerDatabaseResetGate() {
		databaseResetHolders = max(0, databaseResetHolders - 1)
		guard databaseResetHolders == 0 else { return }
		databaseResetGateRaise = nil
		var transaction = Transaction()
		transaction.disablesAnimations = true
		withTransaction(transaction) { isDatabaseResetting = false }
	}

	init() {
		self.unreadChannelMessages = 0
		self.unreadDirectMessages = 0

		// Keep app icon badge count in sync with messages read status
		$unreadChannelMessages.combineLatest($unreadDirectMessages)
			.sink(receiveValue: { badgeCounts in
				UNUserNotificationCenter.current()
					.setBadgeCount(badgeCounts.0 + badgeCounts.1)
			})
			.store(in: &cancellables)
	}

	/// Recalculate unread message counts from the database and update
	/// the app icon badge. Call this when the app becomes active or
	/// after any bulk read/delete operation to keep the badge in sync.
	@MainActor
	func refreshBadgeCount(context: ModelContext) {
		// NOTE: Comparing an optional relationship to nil in a #Predicate crashes SwiftData on
		// iOS 26 (SIGTRAP / heap corruption from the @Query machinery). Fetch all unread messages
		// and split channel vs DM in Swift — unread counts are small so this is inexpensive.
		let unreadDescriptor = FetchDescriptor<MessageEntity>(
			predicate: #Predicate<MessageEntity> { msg in
				msg.isEmoji == false && msg.read == false
			}
		)
		let unread = (try? context.fetch(unreadDescriptor)) ?? []
		let channelCount = unread.filter { $0.toUser == nil }.count
		let dmCount = unread.filter { $0.toUser != nil && !$0.admin }.count
		if unreadChannelMessages != channelCount {
			unreadChannelMessages = channelCount
		}
		if unreadDirectMessages != dmCount {
			unreadDirectMessages = dmCount
		}
		Logger.data.debug("🔢 Badge refresh: \(channelCount) channel + \(dmCount) DM = \(channelCount + dmCount) total")
	}

	/// The first main window to appear takes the perf-seed tab. Later windows start on Connect.
	func takeLaunchNavigation() -> NavigationState? {
		defer { launchNavigation = nil }
		return launchNavigation
	}

	/// Hands the pending route to one window. The caller must already
	/// be the window that should navigate; a second caller sees nil.
	func claimPendingRoute() -> PendingRoute? {
		guard let pendingRoute else { return nil }
		self.pendingRoute = nil
		return pendingRoute
	}

	/// Whether the visionOS showcase immersive space is showing. Only one may be open at a time.
	@Published var showcaseOpen = false

	/// Whether the visionOS cinema immersive space is showing.
	@Published var cinemaOpen = false

	/// How many spatial map volumes are showing: one at most, but counted rather than flagged
	/// because the view is remade on a database reset and the new one can appear before the old
	/// one is gone.
	@Published var spatialMapWindowCount = 0

	/// A node the spatial map volume should select once it is showing; claimed the same way.
	@Published var spatialMapFocus: SpatialMapFocusRequest?

	func claimSpatialMapFocus() -> Int64? {
		guard let spatialMapFocus else { return nil }
		self.spatialMapFocus = nil
		return spatialMapFocus.nodeNum
	}

	/// Asks the spatial map volume to zoom in on the cinema's city rooftop or sky deck; claimed the
	/// same way.
	@Published var spatialMapRooftop: SpatialMapRooftopRequest?

	/// The key the asked-for site is kept under, or nil when nothing was asked.
	func claimSpatialMapRooftop() -> String? {
		guard let spatialMapRooftop else { return nil }
		self.spatialMapRooftop = nil
		return spatialMapRooftop.siteKey
	}

	/// A trace route the spatial map volume should fly once it is showing; claimed the same way.
	@Published var spatialMapRoute: SpatialMapRouteRequest?

	func claimSpatialMapRoute() -> Int64? {
		guard let spatialMapRoute else { return nil }
		self.spatialMapRoute = nil
		return spatialMapRoute.routeId
	}

	/// True from entering the cinema until it has closed and reopened the spatial map volume in
	/// front of the viewer. The volume leaves focus and route requests unclaimed meanwhile, so the
	/// reopened one takes them.
	@Published var spatialMapReopening = false

	/// What the cinema's front screen should show next, from a tap on one of the tent's boards;
	/// claimed by the cinema the same way.
	@Published var cinemaScreenRequest: CinemaScreenRequest?

	func claimCinemaScreenRequest() -> CinemaScreenRequest? {
		guard let cinemaScreenRequest else { return nil }
		self.cinemaScreenRequest = nil
		return cinemaScreenRequest
	}
}
