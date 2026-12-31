import AppKit
import Foundation

/// Whether cue-tip looks for updates on its own. Persisted under `defaultsKey`; default automatic.
enum UpdateCheckSchedule: String, CaseIterable {
    case automatic, manual

    static let defaultsKey = "updates.checkSchedule"
    static let defaultValue = UpdateCheckSchedule.automatic

    static var saved: UpdateCheckSchedule {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(UpdateCheckSchedule.init(rawValue:)) ?? defaultValue
    }

    var displayName: String {
        switch self {
        case .automatic: return "Automatically"
        case .manual: return "Manually"
        }
    }
}

/// A newer release on offer, and which kind of check found it.
struct UpdateOffer: Equatable {
    let release: GitHubRelease
    let version: ReleaseVersion
    let foundBy: UpdateCheckKind
}

/// Every state that follows a found release carries it, so it can be offered again after a cancel or failure.
enum UpdateState: Equatable {
    case idle
    /// With the offer from before the check, if any.
    case checking(UpdateOffer?)
    case upToDate
    case available(UpdateOffer)
    case downloading(UpdateOffer, TransferProgress)
    case verifying(UpdateOffer)
    case installing(UpdateOffer)
    case failed(UpdateError, UpdateOffer?)

    var offer: UpdateOffer? {
        switch self {
        case .idle, .upToDate: return nil
        case .checking(let offer), .failed(_, let offer): return offer
        case .available(let offer), .downloading(let offer, _), .verifying(let offer), .installing(let offer): return offer
        }
    }
}

/// Finds newer GitHub releases and, when the person says so, installs one and relaunches.
///
/// Automatic checks run 15 s after launch and then about every 24 hours (± 1 h, so many Macs don't line up), and are
/// silent when they fail. A release an automatic check finds is offered once, never while something is being read aloud.
@MainActor
final class UpdateController: ObservableObject {
    private enum Keys {
        static let lastCheckDate = "updates.lastCheckDate"
        static let etag = "updates.etag"
        static let cachedRelease = "updates.cachedRelease"
        static let skippedTag = "updates.skippedTag"
        static let promptedTag = "updates.promptedTag"
        static let backoffUntil = "updates.backoffUntil"
        static let pendingInstallTag = "updates.pendingInstallTag"
        static let pendingWorkDirectory = "updates.pendingWorkDirectory"
    }

    private static let launchDelay: TimeInterval = 15
    private static let interval: TimeInterval = 24 * 3_600
    private static let jitter: TimeInterval = 3_600

    @Published private(set) var state: UpdateState = .idle
    @Published private(set) var lastCheckDate: Date?
    /// The result of the last self-install, reported once after relaunch.
    @Published private(set) var installNote: String?
    @Published var schedule: UpdateCheckSchedule {
        didSet {
            UserDefaults.standard.set(schedule.rawValue, forKey: UpdateCheckSchedule.defaultsKey)
            armTimer()
        }
    }

    /// Whether this copy may replace itself. Checking the running app's signature takes a moment, so it waits for
    /// the first reader rather than slowing launch.
    private(set) lazy var eligibility = UpdateInstaller.eligibility()
    /// The running app's version, as its Info.plist says.
    let currentVersion: ReleaseVersion?
    /// What checks compare against: `currentVersion`, unless a Debug build pretends otherwise.
    private let comparisonVersion: ReleaseVersion?

    private let playback: PlaybackController
    private let checker: UpdateChecker
    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var checkTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?
    private var speed = TransferSpeed()
    private var playbackToken: ObservationToken?
    private lazy var promptWindow = UpdatePromptWindowController(updates: self)

    init(playback: PlaybackController) {
        self.playback = playback
        let current = ReleaseVersion.current(Bundle.main.infoDictionary ?? [:])
        currentVersion = current
        comparisonVersion = Self.pretendVersion() ?? current
        checker = UpdateChecker(version: current)
        schedule = .saved
        lastCheckDate = defaults.object(forKey: Keys.lastCheckDate) as? Date
    }

    /// Debug builds only: `CUETIP_UPDATE_PRETEND_VERSION=0.0.1-build.0` makes checks compare against that version, so
    /// the prompt can be tried. It changes nothing about eligibility or verification.
    private static func pretendVersion() -> ReleaseVersion? {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["CUETIP_UPDATE_PRETEND_VERSION"] {
            let version = ReleaseVersion(tag: value.hasPrefix("v") ? value : "v" + value)
            NSLog("cue-tip: pretending to be %@ for update checks", version?.display ?? "(unparseable \(value))")
            return version
        }
        #endif
        return nil
    }

    func start() {
        resolvePendingInstall()
        playbackToken = playback.addObserver { [weak self] event in
            if case .statusChanged = event { self?.presentIfDue() }
        }
        armTimer()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        checkTask?.cancel()
        installTask?.cancel()
        playbackToken?.cancel()
        playbackToken = nil
    }

    var activity: UpdateActivity {
        switch state {
        case .checking, .downloading, .verifying, .installing: return .busy
        case .idle, .upToDate, .available, .failed: return .quiet
        }
    }

    // MARK: Pending install

    /// Reports how the last self-install went and removes its work folder, which holds the old bundle.
    private func resolvePendingInstall() {
        if let path = defaults.string(forKey: Keys.pendingWorkDirectory) {
            defaults.removeObject(forKey: Keys.pendingWorkDirectory)
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(atPath: path) }
        }
        guard let tag = defaults.string(forKey: Keys.pendingInstallTag) else { return }
        defaults.removeObject(forKey: Keys.pendingInstallTag)
        guard let expected = ReleaseVersion(tag: tag) else { return }
        if let currentVersion, currentVersion >= expected {
            installNote = "Updated to \(expected.display)."
            NSLog("cue-tip: updated to %@", expected.display)
        } else {
            installNote = "The update to \(expected.display) did not complete. Download it from the release page."
            NSLog("cue-tip: update to %@ did not complete; running %@", expected.display, currentVersion?.display ?? "unknown")
        }
    }

    // MARK: Timer

    /// Starts the launch-delay timer when checks are automatic; stops it otherwise.
    private func armTimer() {
        scheduleTimer(after: schedule == .automatic ? Self.launchDelay : nil)
    }

    private func scheduleTimer(after delay: TimeInterval?) {
        timer?.invalidate()
        timer = nil
        guard let delay else { return }
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.check(kind: .automatic)
                self.scheduleTimer(after: Self.interval + Double.random(in: -Self.jitter...Self.jitter))
            }
        }
        timer?.tolerance = min(60, delay / 10)
    }

    // MARK: Checking

    func check(kind: UpdateCheckKind) {
        guard activity == .quiet, checkTask == nil else { return }
        if let until = defaults.object(forKey: Keys.backoffUntil) as? Date, until > Date() {
            if kind == .manual { fail(.rateLimited(until: until)) }
            return
        }
        guard let comparisonVersion else {
            if kind == .manual { fail(.badBundle("this copy of cue-tip has no readable version")) }
            return
        }

        let previous = state
        state = .checking(previous.offer)
        let cached = cachedRelease()
        let etag = cached == nil ? nil : defaults.string(forKey: Keys.etag)
        checkTask = Task { [weak self, checker] in
            let result: Result<FetchResult, Error>
            do { result = .success(try await checker.fetchLatest(etag: etag)) } catch { result = .failure(error) }
            guard let self else { return }
            self.checkTask = nil
            self.finishCheck(result, kind: kind, previous: previous, cached: cached, current: comparisonVersion)
        }
    }

    private func finishCheck(_ result: Result<FetchResult, Error>, kind: UpdateCheckKind, previous: UpdateState,
                             cached: GitHubRelease?, current: ReleaseVersion) {
        let release: GitHubRelease
        switch result {
        case .failure(let error):
            if error is CancellationError { state = previous; return }
            let updateError = error as? UpdateError ?? .network(error.localizedDescription)
            NSLog("cue-tip: update check failed: %@", updateError.localizedDescription)
            state = kind == .manual ? .failed(updateError, previous.offer) : previous
            return
        case .success(.rateLimited(let until)):
            defaults.set(until, forKey: Keys.backoffUntil)
            state = kind == .manual ? .failed(.rateLimited(until: until), previous.offer) : previous
            return
        case .success(.notModified):
            guard let cached else {
                state = kind == .manual ? .failed(.network("GitHub sent no release"), previous.offer) : previous
                return
            }
            release = cached
        case .success(.modified(let fresh, let etag)):
            release = fresh
            if let data = try? fresh.encoded() { defaults.set(data, forKey: Keys.cachedRelease) }
            if let etag { defaults.set(etag, forKey: Keys.etag) } else { defaults.removeObject(forKey: Keys.etag) }
        }

        let now = Date()
        lastCheckDate = now
        defaults.set(now, forKey: Keys.lastCheckDate)
        defaults.removeObject(forKey: Keys.backoffUntil)

        let skipped = defaults.string(forKey: Keys.skippedTag)
        switch GitHubRelease.decide(release: release, current: current, skippedTag: skipped, kind: kind) {
        case .upToDate, .skipped:
            state = .upToDate
        case .unparseable:
            NSLog("cue-tip: latest release tag %@ is not v<version>-build.<n>", release.tagName)
            state = kind == .manual ? .failed(.badBundle("the latest release, \(release.tagName), has no cue-tip version"), nil) : .upToDate
        case .available(let release, let version):
            state = .available(UpdateOffer(release: release, version: version, foundBy: kind))
            presentIfDue()
        }
    }

    private func cachedRelease() -> GitHubRelease? {
        defaults.data(forKey: Keys.cachedRelease).flatMap { try? GitHubRelease.decode($0) }
    }

    /// Shows a release an automatic check found, once per release and not while something is being read aloud.
    /// Called again whenever playback status changes, so a find made during reading shows when it stops.
    private func presentIfDue() {
        guard case .available(let offer) = state, offer.foundBy == .automatic,
              defaults.string(forKey: Keys.promptedTag) != offer.release.tagName
        else { return }
        if case .playing = playback.status { return }
        defaults.set(offer.release.tagName, forKey: Keys.promptedTag)
        presentPrompt()
    }

    private func fail(_ error: UpdateError) {
        state = .failed(error, state.offer)
    }

    // MARK: Prompt actions

    func presentPrompt() {
        promptWindow.show()
    }

    func remindLater() {
        promptWindow.close()
        dismissError()
    }

    func skip() {
        guard let offer = state.offer else { return }
        defaults.set(offer.release.tagName, forKey: Keys.skippedTag)
        state = .upToDate
        promptWindow.close()
    }

    func openReleasePage() {
        let page = state.offer.map { GitHubRelease.safeReleasePage($0.release.htmlURL) } ?? GitHubRelease.releasesPageURL
        NSWorkspace.shared.open(page)
    }

    /// Clears a failure so the window or pane shows the release again.
    func dismissError() {
        guard case .failed(_, let offer) = state else { return }
        state = offer.map(UpdateState.available) ?? .idle
    }

    // MARK: Installing

    func install() {
        guard activity == .quiet, let offer = state.offer else { return }
        switch eligibility {
        case .manualOnly:
            openReleasePage()
            promptWindow.close()
        case .selfInstall:
            guard let running = currentVersion else { fail(.badBundle("unknown running version")); return }
            guard let asset = offer.release.appAsset() else { fail(.noAsset); return }
            guard GitHubRelease.checkSize(asset.size) == .acceptable else { fail(.tooLarge); return }
            runInstall(offer, asset: asset, running: running)
        }
    }

    func cancelInstall() {
        installTask?.cancel()
    }

    private func runInstall(_ offer: UpdateOffer, asset: GitHubRelease.Asset, running: ReleaseVersion) {
        speed = TransferSpeed()
        state = .downloading(offer, TransferProgress(received: 0, total: Int64(asset.size)))
        installTask = Task { [weak self, checker] in
            let result: Result<UpdateInstaller.StagedUpdate, Error>
            do {
                result = .success(try await UpdateInstaller.stage(
                    asset, of: offer.release, expected: offer.version, running: running, checker: checker,
                    progress: { [weak self] received, _ in Task { @MainActor in self?.showProgress(received) } },
                    verifying: { @MainActor [weak self] in self?.state = .verifying(offer) }))
            } catch {
                result = .failure(error)
            }
            self?.finishInstall(result, offer: offer)
        }
    }

    private func showProgress(_ received: Int64) {
        guard case .downloading(let offer, let progress) = state else { return }
        let rate = speed.record(received, at: Date())
        state = .downloading(offer, TransferProgress(received: received, total: progress.total, bytesPerSecond: rate))
    }

    /// Swaps in a staged copy and queues the quit, unless the install was cancelled meanwhile or failed.
    private func finishInstall(_ result: Result<UpdateInstaller.StagedUpdate, Error>, offer: UpdateOffer) {
        installTask = nil
        do {
            let staged = try result.get()
            do {
                try Task.checkCancellation()
                state = .installing(offer)
                try UpdateInstaller.swapAndRelaunch(staged: staged.app) {
                    defaults.set(offer.release.tagName, forKey: Keys.pendingInstallTag)
                    defaults.set(staged.workDirectory.path, forKey: Keys.pendingWorkDirectory)
                }
            } catch {
                try? FileManager.default.removeItem(at: staged.workDirectory)
                throw error
            }
        } catch is CancellationError {
            state = .available(offer)
        } catch {
            let updateError = error as? UpdateError ?? .network(error.localizedDescription)
            NSLog("cue-tip: update failed: %@", updateError.localizedDescription)
            state = .failed(updateError, offer)
        }
    }
}

/// Whether a check or install is under way.
enum UpdateActivity { case quiet, busy }
