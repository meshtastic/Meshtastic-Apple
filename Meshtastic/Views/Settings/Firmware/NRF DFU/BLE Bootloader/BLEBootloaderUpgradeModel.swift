//
//  BLEBootloaderUpgradeModel.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/3/26.
//

import Foundation
import NordicDFU
import OSLog

/// What the Bluetooth bootloader upgrade installs: the bootloader package, then the firmware.
struct BLEBootloaderJob: Identifiable {
	let id = UUID()
	let package: BLEBootloaderPackage
	let firmware: FirmwareFile
	/// The radio the package and firmware were chosen for. The upgrade only starts on it.
	let nodeNum: Int64
}

enum BLEBootloaderReinstall {
	/// The firmware to put back after the bootloader: the version the radio runs now, from any
	/// release channel. Failing that, the newest stable release that isn't older, and failing that
	/// the nearest newer alpha, so the radio is never moved back and never jumps further ahead
	/// than it has to. Nightly builds and imported files are only used when they are the running
	/// version. Nil when the radio's version is unknown and there is nothing to compare against.
	static func firmware(current: String?, files: [FirmwareFile]) -> FirmwareFile? {
		// A file already found missing on the server can't be put back.
		let zips = files.filter { $0.firmwareType == .otaZip && $0.status != .unavailable }
		guard let current, !current.isEmpty else { return nil }
		let running = FirmwareUpdateNotificationPolicy.normalizedVersion(current)
		if let same = zips.first(where: { FirmwareUpdateNotificationPolicy.normalizedVersion($0.versionId) == running }) {
			return same
		}
		let notOlder = zips.filter { !FirmwareUpdateNotificationPolicy.isUpdateAvailable(current: $0.versionId, latestStable: current) }
		let isOlder: (FirmwareFile, FirmwareFile) -> Bool = {
			FirmwareUpdateNotificationPolicy.isUpdateAvailable(current: $0.versionId, latestStable: $1.versionId)
		}
		return notOlder.filter { $0.releaseType == .stable }.max(by: isOlder)
			?? notOlder.filter { $0.releaseType == .alpha }.min(by: isOlder)
	}
}

/// Upgrades an nRF52 radio's bootloader over Bluetooth, then reinstalls its firmware, the way
/// Meshtastic-Android does.
///
/// 1. Download and check both packages before the radio is touched: the SoftDevice + bootloader
///    package against its pinned SHA-256 and its size split, and the firmware.
/// 2. Restart the radio into its bootloader and find it: the radio's own identifier first, then
///    a single unambiguous bootloader. Two candidates and it stops, rather than guess.
/// 3. Read what the bootloader reports and refuse unless it is exactly the board and SoftDevice
///    the package is for. This runs again before every bootloader write. Nothing has been
///    written up to here, and a refused bootloader is sent back to its firmware.
/// 4. Write the SoftDevice + bootloader. From the moment the bootloader session starts the
///    radio's firmware may be gone, so every later failure resumes from where it stopped.
/// 5. Wait for the new bootloader to install itself and come back, check it again, and write
///    the firmware to it.
@MainActor
final class BLEBootloaderUpgradeModel: NSObject, ObservableObject {

	enum Stage: Equatable {
		case ready
		case downloading
		case findingBootloader
		case writingBootloader
		case installingBootloader
		case writingFirmware
		/// `reportedVersion` is set when the new bootloader reports a version other than the
		/// package's, after the firmware went back on.
		case done(reportedVersion: String?)
		/// The bootloader already reports this release or newer. Nothing was written and the
		/// radio went back to its firmware.
		case alreadyCurrent(String)
		case failed(String)
	}

	/// Where a retry picks up. Once the bootloader write has started the radio may have no
	/// firmware, and going back to the start would look for a radio that can't answer.
	enum ResumePoint: Equatable {
		case start
		case writeBootloader
		case writeFirmware
	}

	enum Timing {
		/// Before looking for the bootloader after the restart.
		static let rebootWait: Duration = .seconds(3)
		/// Looks for radios already in their bootloaders before this one is restarted.
		static let bystanderScan: TimeInterval = 3
		static let scanWindow: TimeInterval = 10
		/// How long a check at one of the radio's own identifiers waits for a connection.
		static let probeTimeout: TimeInterval = 4
		static let findAttempts = 3
		/// The bootloader copies itself into place before it advertises again.
		static let swapFirstLook: Duration = .seconds(30)
		/// With the first look, about the ten minutes the screen promises.
		static let swapTimeout: Duration = .seconds(570)
		/// After this long without the new bootloader, the screen says it may be waiting on USB.
		static let usbHintAfter: Duration = .seconds(180)
		static let swapPause: Duration = .seconds(1)
		static let connectionTimeout: TimeInterval = 25
		/// How long a stop waits for NordicDFU to confirm it aborted.
		static let abortTimeout: Duration = .seconds(10)
	}

	@Published private(set) var stage: Stage = .ready
	@Published private(set) var progress: Double = 0
	@Published private(set) var detail = ""
	@Published private(set) var resumePoint: ResumePoint = .start
	/// The restart into the bootloader went out and the radio hasn't been sent back since.
	@Published private(set) var restartSent = false
	/// False when the radio was found already current but the reset back to its firmware
	/// didn't go out.
	@Published private(set) var returnedToFirmware = true
	/// True once the bootloader session started: from then on the radio may have no firmware
	/// until the update finishes.
	@Published private(set) var firmwareMayBeGone = false
	/// False after a refusal that a retry can't change, such as a bootloader for another board.
	@Published private(set) var canRetry = true
	/// The last failure for the update report: a class and an English reason, the same in
	/// every language.
	private(set) var lastFailure: (errorClass: String, message: String)?

	let package: BLEBootloaderPackage
	let firmware: FirmwareFile

	private let link = BLEBootloaderLink()
	private var bootloaderPackage: DFUFirmware?
	private var firmwarePackage: DFUFirmware?
	/// The radio while it runs its firmware, kept for a retry that starts over: by then the app
	/// has let go of its connection.
	private var radioIdentifier: UUID?
	/// The bootloader the bootloader write went to, so the firmware goes to the same radio.
	private var bootloaderIdentifier: UUID?
	/// The bootloader last checked as this radio's board and SoftDevice, before anything was written.
	private var checkedBootloader: UUID?
	/// The one bootloader the last scan showed, taken as this radio's when nothing else answers.
	private var seenBootloader: UUID?
	/// Bootloaders already advertising before this radio was restarted: other radios'.
	private var bystanders: Set<UUID> = []
	/// Sends an untouched radio back to its firmware after a stop or a failure. A retry waits for it.
	private var returnTask: Task<Void, Never>?
	/// What the new bootloader reported once it came back, so a retry of the firmware step
	/// doesn't wait out the install again.
	private var newBootloader: BLEBootloaderIdentity?
	/// When the wait for the new bootloader first began. Kept across retries, so the USB hint
	/// and the first look count from the install, not from the latest try.
	private var installWaitStarted: ContinuousClock.Instant?
	private var controller: DFUServiceController?
	private var session: CheckedContinuation<Void, Error>?
	private var task: Task<Void, Never>?
	private var isRunning = false
	private var stopRequested = false
	private var writingBootloaderSession = false
	/// Activate was sent in the bootloader session: the radio installs the new bootloader
	/// whatever the app hears next.
	private var bootloaderActivated = false

	init(package: BLEBootloaderPackage, firmware: FirmwareFile) {
		self.package = package
		self.firmware = firmware
	}

	var isUnderWay: Bool { isRunning }

	// MARK: - Running

	/// Starts, or resumes after a failure. `radioIdentifier` is the radio's Bluetooth identifier
	/// while it runs its firmware; it is only used to restart it into its bootloader.
	func run(radioIdentifier: UUID?, releaseRadio: @escaping () async -> Void) {
		guard !isRunning else { return }
		isRunning = true
		stopRequested = false
		self.radioIdentifier = radioIdentifier ?? self.radioIdentifier
		stage = resumePoint == .start && returnTask == nil ? .downloading : .findingBootloader
		task = Task {
			defer { isRunning = false; task = nil }
			// The link does one thing at a time: let an earlier return to firmware finish. It
			// also decides where this try picks up.
			await returnTask?.value
			returnTask = nil
			do {
				try await prepare()
				switch resumePoint {
				case .start:
					await releaseRadio()
					try await restartIntoBootloader()
					if try await writeBootloader() {
						try await writeFirmware()
					}
				case .writeBootloader:
					if try await writeBootloader() {
						try await writeFirmware()
					}
				case .writeFirmware:
					try await writeFirmware()
				}
			} catch is CancellationError {
				Logger.services.info("BLE bootloader: stopped")
				lastFailure = ("Cancelled", "stopped")
				stage = .failed(failureMessage(for: CancellationError()))
				returnUntouchedRadioToFirmware()
			} catch {
				Logger.services.error("BLE bootloader: failed: \(error.localizedDescription, privacy: .public)")
				lastFailure = Self.report(error, firmwareMayBeGone: firmwareMayBeGone)
				canRetry = !Self.isPermanent(error) || firmwareMayBeGone
				stage = .failed(failureMessage(for: error))
				returnUntouchedRadioToFirmware()
			}
		}
	}

	/// After a stop or a failure before anything was written, the radio is still waiting in its
	/// bootloader with its firmware intact. Sends it back, so the app gets its radio again without
	/// waiting out the bootloader's own timeout. Runs outside the cancelled update task, whose
	/// waits would all end at once. Best effort: a bootloader the app never found can't be reached.
	private func returnUntouchedRadioToFirmware() {
		guard !firmwareMayBeGone, restartSent else { return }
		// Most likely first: a bootloader that passed the check, the one a scan showed, then the
		// radio's own identifiers, where a bonded bootloader sits.
		var targets: [UUID] = []
		for identifier in [checkedBootloader, seenBootloader] + preferredIdentifiers.map(Optional.some) {
			if let identifier, !targets.contains(identifier) { targets.append(identifier) }
		}
		checkedBootloader = nil
		seenBootloader = nil
		guard !targets.isEmpty else { return }
		returnTask = Task { [weak self, link] in
			// A connection the stop cut short is still closing; its late callbacks would end
			// a new connection to the same radio.
			try? await Task.sleep(for: .milliseconds(500))
			for identifier in targets {
				guard await link.resetBootloader(identifier, connectTimeout: Timing.probeTimeout) else { continue }
				// The radio is on its firmware again: a retry starts from the top. Otherwise it
				// may still be in its bootloader, and a retry goes straight to looking for it.
				self?.restartSent = false
				self?.resumePoint = .start
				return
			}
		}
	}

	/// Stops whatever is running. A NordicDFU write is aborted and the session ends only when
	/// NordicDFU confirms it, or after a time limit, so a write can't carry on unseen.
	func stop() {
		stopRequested = true
		task?.cancel()
		guard session != nil else { return }
		_ = controller?.abort()
		Task { [weak self] in
			try? await Task.sleep(for: Timing.abortTimeout)
			self?.finishSession(.failure(CancellationError()))
		}
	}

	// MARK: - Steps

	/// Downloads and checks both packages. Each download happens once.
	private func prepare() async throws {
		if bootloaderPackage != nil, firmwarePackage != nil { return }
		stage = .downloading
		detail = String(localized: "Downloading the bootloader and firmware…", comment: "Bluetooth bootloader upgrade status while downloading")
		if bootloaderPackage == nil {
			let (data, response) = try await URLSession.shared.data(from: package.image.url)
			if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
				throw URLError(.badServerResponse)
			}
			guard package.image.matches(data) else {
				throw BLEBootloaderRefusal.packageNotBootloader
			}
			let parsed = try DFUFirmware(zipFile: data, type: .softdeviceBootloader)
			try BLEBootloaderCheck.verifyPackage(
				softDevice: parsed.size.softdevice,
				bootloader: parsed.size.bootloader,
				application: parsed.size.application,
				parts: parsed.parts
			)
			bootloaderPackage = parsed
		}
		if firmwarePackage == nil {
			if !FileManager.default.fileExists(atPath: firmware.localUrl.path) {
				try await firmware.download()
			}
			firmwarePackage = try DFUFirmware(urlToZipFile: firmware.localUrl, type: .application)
		}
		try Task.checkCancellation()
	}

	/// Sends the radio into its bootloader.
	private func restartIntoBootloader() async throws {
		stage = .findingBootloader
		detail = String(localized: "Restarting the radio into its bootloader…", comment: "Bluetooth bootloader upgrade status while the radio restarts into its bootloader")
		try Task.checkCancellation()
		// Before the write is awaited: a stop while it's pending may come after the radio took
		// it, and a reset sent to a radio still on its firmware is ignored there.
		if let radioIdentifier {
			// The radio is on its firmware now, so any bootloader already advertising is another
			// radio's. A Tag's stock bootloader reports the same board as a RAK4631's.
			let before = try await link.scanBootloaders(within: Timing.bystanderScan, preferred: [])
			bystanders = Set(before.map(\.identifier)).subtracting(preferredIdentifiers)
			if !bystanders.isEmpty {
				Logger.services.info("BLE bootloader: \(self.bystanders.count) other bootloaders already in range; they won't be taken")
			}
		}
		restartSent = true
		if let radioIdentifier {
			try await link.triggerBootloader(on: radioIdentifier)
		}
		resumePoint = .writeBootloader
		try await Task.sleep(for: Timing.rebootWait)
	}

	/// The identifiers that can only be this radio, most likely first.
	private var preferredIdentifiers: [UUID] {
		[bootloaderIdentifier, radioIdentifier].compactMap { $0 }
	}

	/// Finds this radio's bootloader. Throws `.ambiguous` when two unknown bootloaders answer.
	private func findBootloader() async throws -> BLEBootloaderLink.Found {
		var ambiguous = false
		for _ in 0..<Timing.findAttempts {
			try Task.checkCancellation()
			let seen = try await link.scanBootloaders(within: Timing.scanWindow, preferred: Set(preferredIdentifiers))
			let choice = BLEBootloaderChoice.choose(from: seen, preferred: preferredIdentifiers, bystanders: bystanders)
			if case .found(let found) = choice, preferredIdentifiers.contains(found.identifier) {
				return found
			}
			if case .secure = choice {
				throw BLEBootloaderRefusal.secureBootloader
			}
			// A bootloader entered from a bonded phone is left out of scan results, so ask at the
			// radio's own identifiers before taking a bootloader the app has never seen.
			let probe = await probeRadioIdentifiers()
			if let direct = probe.bootloader { return direct }
			if probe.firmwareAnswered, let radioIdentifier {
				// The restart didn't take: the radio still runs its firmware, so the firmware is
				// there whatever an earlier try concluded, and any bootloader in range is another
				// radio's. Ask again.
				Logger.services.info("BLE bootloader: the radio is still running its firmware; sending the restart again")
				firmwareMayBeGone = false
				try await link.triggerBootloader(on: radioIdentifier)
				try await Task.sleep(for: Timing.rebootWait)
				continue
			}
			switch choice {
			case .found(let found):
				seenBootloader = found.identifier
				return found
			case .ambiguous:
				Logger.services.warning("BLE bootloader: \(seen.filter { !$0.isSecure }.count) bootloaders in range and none is known to be this radio")
				detail = Self.severalBootloadersDetail
				ambiguous = true
			case .secure, .none:
				Logger.services.info("BLE bootloader: no bootloader seen yet")
			}
		}
		throw ambiguous ? BLEBootloaderRefusal.ambiguous : BLEBootloaderLink.LinkError.notFound
	}

	/// Step 1 of 2: the SoftDevice and bootloader, to a bootloader checked just before. Returns
	/// false when the bootloader is already current and nothing was written.
	private func writeBootloader() async throws -> Bool {
		guard let bootloaderPackage else { throw BLEBootloaderRefusal.packageNotBootloader }
		stage = .findingBootloader
		let found = try await findBootloader()
		detail = String(localized: "Checking the bootloader…", comment: "Bluetooth bootloader upgrade status while reading what the bootloader reports")
		let identity = try await link.readIdentity(of: found.identifier)
		do {
			try BLEBootloaderCheck.verify(identity, against: package, acceptingStock: true)
		} catch {
			if !firmwareMayBeGone, await link.resetBootloader(found.identifier) {
				restartSent = false
				resumePoint = .start
			}
			throw error
		}
		checkedBootloader = found.identifier
		if !firmwareMayBeGone, BLEBootloaderCheck.isCurrent(identity, for: package), let version = identity.version {
			// A radio whose firmware doesn't report its bootloader is only checked here.
			Logger.services.info("BLE bootloader: bootloader \(version.description, privacy: .public) is already current")
			returnedToFirmware = await link.resetBootloader(found.identifier)
			if returnedToFirmware {
				restartSent = false
				resumePoint = .start
			} else {
				// Keep trying in the background; the screen says it wasn't confirmed.
				returnUntouchedRadioToFirmware()
			}
			stage = .alreadyCurrent(version.description)
			return false
		}
		if firmwareMayBeGone, identity.model == package.bleModel, identity.version?.description == package.version {
			// An earlier try's bootloader write finished; only the firmware is left.
			Logger.services.info("BLE bootloader: the new bootloader is already installed")
			bootloaderIdentifier = found.identifier
			newBootloader = identity
			resumePoint = .writeFirmware
			return true
		}
		bootloaderIdentifier = found.identifier
		stage = .writingBootloader
		progress = 0
		detail = String(localized: "Uploading the bootloader, step 1 of 2…", comment: "Bluetooth bootloader upgrade status while the bootloader is written")
		writingBootloaderSession = true
		bootloaderActivated = false
		installWaitStarted = nil
		defer { writingBootloaderSession = false }
		do {
			try await runSession(bootloaderPackage, on: found.identifier)
		} catch {
			// Activate went out: the radio installs the bootloader anyway, and sending it again
			// would write a second time. Carry on with the install wait on the next try.
			if bootloaderActivated { resumePoint = .writeFirmware }
			throw error
		}
		resumePoint = .writeFirmware
		return true
	}

	/// Waits for the new bootloader, checks it, then step 2 of 2: the firmware.
	private func writeFirmware() async throws {
		guard let firmwarePackage else { throw BLEBootloaderRefusal.packageNotBootloader }
		stage = .installingBootloader
		progress = 0
		let started = installWaitStarted ?? ContinuousClock.now
		installWaitStarted = started
		let elapsed = ContinuousClock.now - started
		detail = Self.showsUSBHint(after: elapsed)
			? Self.usbHintDetail
			: String(localized: "Installing the bootloader. This takes about ten minutes.", comment: "Bluetooth bootloader upgrade status while the radio installs its new bootloader")
		let firstLook = newBootloader == nil && elapsed < Timing.swapFirstLook ? Timing.swapFirstLook - elapsed : .zero
		let (target, identity) = try await awaitNewBootloader(firstLook: firstLook, since: started)
		newBootloader = identity
		bootloaderIdentifier = target
		stage = .writingFirmware
		detail = String(localized: "Uploading the firmware, step 2 of 2…", comment: "Bluetooth bootloader upgrade status while the firmware is written")
		try await runSession(firmwarePackage, on: target)
		let reported = identity.version?.description
		stage = .done(reportedVersion: reported == nil || reported == package.version ? nil : reported)
		restartSent = false
		resumePoint = .start
	}

	/// After the bootloader write the radio copies its new bootloader into place and comes
	/// back advertising, often at a new Bluetooth identifier. Looks for it until the time limit,
	/// the way Meshtastic-Android does: it is the bootloader the write went to, or the only one in
	/// range, and it has to report this board and SoftDevice. Its version isn't required to match:
	/// a bootloader that didn't take still gets its firmware back, and the finished screen says
	/// which version it reports. The radio back on the stock bootloader its board ships with
	/// fails with `.notInstalled` instead. Two or more unknown bootloaders and none is taken. A failed
	/// connection or read just means looking again.
	private func awaitNewBootloader(firstLook: Duration, since started: ContinuousClock.Instant) async throws -> (UUID, BLEBootloaderIdentity) {
		let installingDetail = String(localized: "Installing the bootloader. This takes about ten minutes.", comment: "Bluetooth bootloader upgrade status while the radio installs its new bootloader")
		try await Task.sleep(for: firstLook)
		let deadline = ContinuousClock.now + Timing.swapTimeout
		while ContinuousClock.now < deadline {
			try Task.checkCancellation()
			let seen = try await link.scanBootloaders(within: Timing.scanWindow, preferred: Set(preferredIdentifiers))
			let choice = BLEBootloaderChoice.choose(from: seen, preferred: preferredIdentifiers, bystanders: bystanders)
			let late = Self.showsUSBHint(after: ContinuousClock.now - started)
			switch (choice == .ambiguous, late) {
			case (true, true): detail = Self.severalBootloadersDetail + "\n\n" + Self.usbHintDetail
			case (true, false): detail = Self.severalBootloadersDetail
			case (false, true): detail = Self.usbHintDetail
			case (false, false): detail = installingDetail
			}
			switch choice {
			case .found(let scanned):
				var found = scanned
				var isWrittenRadio = preferredIdentifiers.contains(found.identifier)
				if !isWrittenRadio, let direct = await bootloaderByIdentifier() {
					// The written radio answers at its own identifier: take it over a bootloader
					// the app has never seen.
					found = direct
					isWrittenRadio = true
				}
				do {
					let identity = try await link.readIdentity(of: found.identifier)
					// Bystanders are already left out, so the one bootloader in range reporting the
					// stock board is this radio back on the bootloader it had.
					try checkNewBootloader(identity)
					Logger.services.info("BLE bootloader: found the new bootloader (\(isWrittenRadio ? "same identifier" : "new identifier", privacy: .public))")
					return (found.identifier, identity)
				} catch let error as BLEBootloaderLink.LinkError where error != .bluetoothUnavailable {
					Logger.services.info("BLE bootloader: couldn't read the bootloader yet: \(error.localizedDescription, privacy: .public)")
				} catch BLEBootloaderRefusal.notInstalled {
					throw BLEBootloaderRefusal.notInstalled
				} catch is BLEBootloaderRefusal where !isWrittenRadio {
					Logger.services.info("BLE bootloader: ignoring a bootloader for another board")
				}
			case .ambiguous:
				let count = seen.filter { !$0.isSecure }.count
				Logger.services.warning("BLE bootloader: \(count) bootloaders in range and none is known to be this radio; waiting for one")
			case .secure(let found):
				Logger.services.info("BLE bootloader: this radio answered with Secure DFU (\(found.name ?? "unnamed", privacy: .public)); looking again")
			case .none:
				Logger.services.info("BLE bootloader: no bootloader seen yet (\(seen.count) Secure DFU devices ignored)")
			}
			// Whatever the scan showed, this radio's bootloader may be one a scan can't see.
			if let direct = await bootloaderByIdentifier() {
				do {
					let identity = try await link.readIdentity(of: direct.identifier)
					try checkNewBootloader(identity)
					Logger.services.info("BLE bootloader: found the new bootloader by connecting to it")
					return (direct.identifier, identity)
				} catch let error as BLEBootloaderLink.LinkError where error != .bluetoothUnavailable {
					Logger.services.info("BLE bootloader: couldn't read the bootloader yet: \(error.localizedDescription, privacy: .public)")
				}
			}
			try await Task.sleep(for: Timing.swapPause)
		}
		throw BLEBootloaderLink.LinkError.notFound
	}

	/// The bootloader after the write has to be the package's own board. The radio back on its
	/// stock bootloader means the write didn't take: a retry sends the bootloader again.
	private func checkNewBootloader(_ identity: BLEBootloaderIdentity) throws {
		if BLEBootloaderCheck.isStock(identity, for: package) {
			Logger.services.warning("BLE bootloader: the radio came back on its stock bootloader")
			newBootloader = nil
			resumePoint = .writeBootloader
			throw BLEBootloaderRefusal.notInstalled
		}
		try BLEBootloaderCheck.verify(identity, against: package)
	}

	/// A bootloader at one of this radio's own identifiers that a scan can't see. Entered from a
	/// bonded phone, the bootloader keeps the radio's address and advertises without the
	/// discoverable flag, which iOS leaves out of scan results; connecting to the identifier still
	/// works, as NordicDFU does. The bootloader is told from the firmware by its firmware
	/// revision, which carries the SoftDevice ("s140 7.3.0"); the firmware's doesn't.
	/// `firmwareAnswered` is true when the radio is still running its firmware there.
	private func probeRadioIdentifiers() async -> (bootloader: BLEBootloaderLink.Found?, firmwareAnswered: Bool) {
		var firmwareAnswered = false
		for identifier in preferredIdentifiers {
			guard !Task.isCancelled else { break }
			// A radio that is there connects well inside this; one that isn't shouldn't hold up
			// a bootloader the scan has already found.
			guard let identity = try? await link.readIdentity(of: identifier, connectTimeout: Timing.probeTimeout) else { continue }
			if identity.softDevice != nil {
				Logger.services.info("BLE bootloader: reached the bootloader by connecting to the radio's identifier")
				return (BLEBootloaderLink.Found(identifier: identifier, name: nil, isSecure: false), false)
			}
			if identity.firmwareRevision != nil { firmwareAnswered = true }
		}
		return (nil, firmwareAnswered)
	}

	private func bootloaderByIdentifier() async -> BLEBootloaderLink.Found? {
		await probeRadioIdentifiers().bootloader
	}

	/// One NordicDFU write to a radio already in its bootloader.
	private func runSession(_ firmware: DFUFirmware, on target: UUID) async throws {
		try Task.checkCancellation()
		try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				session = continuation
				let initiator = DFUServiceInitiator(queue: .main, delegateQueue: .main)
				// The radio is in its bootloader, checked just before.
				initiator.forceDfu = true
				initiator.packetReceiptNotificationParameter = 8
				initiator.connectionTimeout = Timing.connectionTimeout
				initiator.delegate = self
				initiator.progressDelegate = self
				initiator.logger = self
				controller = initiator.with(firmware: firmware).start(targetWithIdentifier: target)
			}
		} onCancel: {
			Task { @MainActor [weak self] in self?.stop() }
		}
	}

	private func finishSession(_ result: Result<Void, Error>) {
		guard let session else { return }
		self.session = nil
		controller = nil
		session.resume(with: result)
	}
}

// MARK: - Messages

extension BLEBootloaderUpgradeModel {
	/// Whether the install wait has run long enough to suggest the radio is waiting on USB.
	static func showsUSBHint(after elapsed: Duration) -> Bool {
		elapsed >= Timing.usbHintAfter
	}

	/// Shown once the new bootloader is late. Plugged into a computer, a radio with no firmware
	/// waits as a USB drive and doesn't advertise over Bluetooth until it restarts on battery.
	static var usbHintDetail: String {
		String(
			localized: "Still looking for the radio. If it's plugged into a computer, it's waiting there as a USB drive instead of over Bluetooth. Unplug the cable and restart the radio, and the app keeps looking. Or install the firmware over USB.",
			comment: "Bluetooth bootloader upgrade status when the new bootloader hasn't shown up after a few minutes; a radio plugged into a computer waits on USB instead"
		)
	}

	/// Shown while more than one bootloader is in range and none is known to be this radio.
	private static var severalBootloadersDetail: String {
		String(
			localized: "Several radios nearby are waiting in their bootloaders, and the app can't tell which one is yours. Turn the others off or move away from them. The app keeps looking.",
			comment: "Bluetooth bootloader upgrade status while more than one radio nearby is in its bootloader"
		)
	}

	/// Refusals a retry can't change.
	private static func isPermanent(_ error: Error) -> Bool {
		guard let refusal = error as? BLEBootloaderRefusal else { return false }
		switch refusal {
		case .mismatch, .modelUnknown, .packageNotBootloader, .packageSizesUnknown, .secureBootloader:
			return true
		case .ambiguous, .notInstalled:
			return false
		}
	}

	/// What the update report says about a failure, in English.
	private static func report(_ error: Error, firmwareMayBeGone: Bool) -> (errorClass: String, message: String) {
		let stage = firmwareMayBeGone ? "after write started" : "nothing written"
		switch error {
		case let refusal as BLEBootloaderRefusal:
			return ("BLEBootloaderRefusal", "\(refusal) (\(stage))")
		case BLEBootloaderUpgradeError.transfer(let message):
			return ("DFUError", "\(message) (\(stage))")
		case let linkError as BLEBootloaderLink.LinkError:
			return ("BLEBootloaderLink", "\(linkError) (\(stage))")
		default:
			return (FirmwareFlashAttempt.errorClass(of: error), "\(FirmwareFlashAttempt.reportableMessage(of: error)) (\(stage))")
		}
	}

	private func failureMessage(for error: Error) -> String {
		guard firmwareMayBeGone else {
			if error is CancellationError {
				return String(localized: "The update was stopped. Nothing was written.", comment: "Bluetooth bootloader upgrade status after the user stopped it before anything was written")
			}
			return error.localizedDescription
		}
		let reason: String
		if error is CancellationError {
			reason = String(localized: "The update was stopped.", comment: "Bluetooth bootloader upgrade status after the user stopped it")
		} else if let refusal = error as? BLEBootloaderRefusal, refusal == .notInstalled {
			reason = refusal.localizedDescription
		} else if resumePoint == .writeFirmware, let linkError = error as? BLEBootloaderLink.LinkError, linkError == .notFound {
			reason = String(
				localized: "The app couldn't find the radio's new bootloader. If the radio is plugged into a computer, unplug the cable and restart the radio first.",
				comment: "Bluetooth bootloader upgrade failure: the new bootloader never showed up over Bluetooth after it was installed; a radio plugged into a computer waits on USB instead"
			)
		} else if error is BLEBootloaderRefusal {
			reason = String(localized: "The radio's bootloader couldn't be confirmed.", comment: "Bluetooth bootloader upgrade failure: the bootloader check failed after writing had started")
		} else {
			reason = error.localizedDescription
		}
		return String(
			localized: "\(reason) The radio is waiting in its bootloader without firmware. Tap Try Again to finish, or install the firmware over USB.",
			comment: "Bluetooth bootloader upgrade failure after something was written; the reason, then what to do"
		)
	}
}

// MARK: - NordicDFU

extension BLEBootloaderUpgradeModel: DFUServiceDelegate, DFUProgressDelegate, LoggerDelegate {
	nonisolated func dfuStateDidChange(to state: DFUState) {
		MainActor.assumeIsolated {
			Logger.services.info("BLE bootloader: DFU state \(state.description, privacy: .public)")
			switch state {
			case .connecting, .connected:
				// A stop before NordicDFU's own central was ready only set a flag it then cleared.
				if stopRequested { _ = controller?.abort() }
			case .starting:
				// The bootloader prepares flash when it takes the start; the firmware may be
				// gone from here on.
				if writingBootloaderSession { firmwareMayBeGone = true }
				if stopRequested { _ = controller?.abort() }
			case .disconnecting:
				// Activate went out: the install starts now, even if the session then fails.
				if writingBootloaderSession {
					bootloaderActivated = true
					installWaitStarted = installWaitStarted ?? ContinuousClock.now
				}
			case .completed:
				finishSession(.success(()))
			case .aborted:
				finishSession(.failure(CancellationError()))
			default:
				break
			}
		}
	}

	nonisolated func dfuError(_ error: DFUError, didOccurWithMessage message: String) {
		MainActor.assumeIsolated {
			Logger.services.error("BLE bootloader: DFU error \(message, privacy: .public)")
			finishSession(.failure(BLEBootloaderUpgradeError.transfer(message)))
		}
	}

	nonisolated func dfuProgressDidChange(for part: Int, outOf totalParts: Int, to progress: Int,
	                                      currentSpeedBytesPerSecond: Double, avgSpeedBytesPerSecond: Double) {
		MainActor.assumeIsolated {
			self.progress = Double(progress) / 100
		}
	}

	nonisolated func logWith(_ level: LogLevel, message: String) {
		Logger.services.debug("BLE bootloader DFU: \(message, privacy: .public)")
	}
}

enum BLEBootloaderUpgradeError: Error, LocalizedError {
	case transfer(String)

	var errorDescription: String? {
		switch self {
		case .transfer(let message): return message
		}
	}
}
