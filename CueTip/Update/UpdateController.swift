import AppKit
import Foundation

// TODO(auto-update, decisions for Tal before merging):
// 1. Bootstrap: v0.1.0-build.1 has no updater. Plan two releases (bump MARKETING_VERSION, e.g. 0.2.0, for the
//    first; install it by hand) so the real swap-and-relaunch path is exercised by the second.
// 2. Default schedule: `UpdateCheckSchedule.defaultValue` is `.automatic` (one unauthenticated GitHub request 15 s
//    after launch, then about daily). Switch to `.manual` if checks should be opt-in.
// 3. Rollback: there is no launch watchdog; a build that fails to start needs a manual reinstall.
// 4. Non-writable install locations open the release page; there is no admin-authorization install path.
// 5. release.yml now fails for non-numeric MARKETING_VERSION (e.g. 0.2.0-beta): prereleases are unsupported.
// 6. Git: this work is uncommitted on tal/github-autoupdate. Commit / open a PR when approved.

/// Whether cue-tip looks for updates on its own. Persisted; default automatic.
enum UpdateCheckSchedule: String, CaseIterable {
    case automatic, manual

    static let defaultsKey = "updates.checkSchedule"
    static let defaultValue: UpdateCheckSchedule = .automatic

    var displayName: String {
        switch self {
        case .automatic: return "Automatically"
        case .manual: return "Manually"
        }
    }

    static func saved() -> UpdateCheckSchedule {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(UpdateCheckSchedule.init(rawValue:)) ?? defaultValue
    }
}

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(Date)
    case available(GitHubRelease, ReleaseVersion)
    case downloading(TransferProgress)
    case verifying
    case installing
    case failed(UpdateError)
}

/// Finds newer GitHub releases and, when the person says so, installs one and relaunches.
///
/// Automatic checks run 15 s after launch and then about every 24 hours (± 1 h, so many Macs don't line up), and are
/// silent when they fail. A found update is offered once per release, never while something is being read aloud.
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
    }

    /// Whether an automatic find waits to be shown.
    private enum PendingPrompt { case none, afterPlayback }

    private static let launchDelay: TimeInterval = 15
    private static let interval: TimeInterval = 24 * 3_600
    private static let jitter: TimeInterval = 3_600

    @Published private(set) var state: UpdateState = .idle {
        didSet { if state != oldValue { emit() } }
    }
    @Published private(set) var lastCheckDate: Date?
    /// The newest release found, kept while downloading or after a failure so its page can be opened.
    @Published private(set) var latest: (release: GitHubRelease, version: ReleaseVersion)?
    /// The result of the last self-install, reported once after relaunch.
    @Published private(set) var installNote: String?
    @Published var schedule: UpdateCheckSchedule {
        didSet {
            UserDefaults.standard.set(schedule.rawValue, forKey: UpdateCheckSchedule.defaultsKey)
            scheduleTimer(after: schedule == .automatic ? Self.launchDelay : nil)
        }
    }

    let eligibility: UpdateEligibility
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
    private var download: UpdateDownload?
    private var pendingPrompt = PendingPrompt.none
    private var playbackToken: ObservationToken?
    private var observers: [UUID: @MainActor (UpdateState) -> Void] = [:]
    private lazy var promptWindow = UpdatePromptWindowController(updates: self)

    init(playback: PlaybackController) {
        self.playback = playback
        let current = ReleaseVersion.current(Bundle.main.infoDictionary ?? [:])
        currentVersion = current
        comparisonVersion = Self.pretendVersion() ?? current
        eligibility = UpdateInstaller.eligibility()
        checker = UpdateChecker(version: current)
        schedule = UpdateCheckSchedule.saved()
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
            guard let self, case .statusChanged(let status) = event else { return }
            if case .playing = status { return }
            if self.pendingPrompt == .afterPlayback {
                self.pendingPrompt = .none
                // Only offer what is still on offer: not skipped, installed or replaced by a failure meanwhile.
                guard case .available(let release, _) = self.state else { return }
                self.defaults.set(release.tagName, forKey: Keys.promptedTag)
                self.presentPrompt()
            }
        }
        scheduleTimer(after: schedule == .automatic ? Self.launchDelay : nil)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        checkTask?.cancel()
        download?.cancel()
        installTask?.cancel()
        playbackToken?.cancel()
        playbackToken = nil
    }

    func addObserver(_ handler: @escaping @MainActor (UpdateState) -> Void) -> ObservationToken {
        let key = UUID()
        observers[key] = handler
        return ObservationToken { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.observers[key] = nil }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.observers[key] = nil } }
            }
        }
    }

    private func emit() {
        for handler in observers.values { handler(state) }
    }

    /// The release that is waiting to be installed, if any.
    var waitingUpdate: ReleaseVersion? {
        if case .available(_, let version) = state { return version }
        return nil
    }

    var isBusy: UpdateActivity {
        switch state {
        case .checking, .downloading, .verifying, .installing: return .busy
        case .idle, .upToDate, .available, .failed: return .quiet
        }
    }

    // MARK: Pending install

    private func resolvePendingInstall() {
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
        guard isBusy == .quiet, checkTask == nil else { return }
        if kind == .automatic, schedule == .manual { return }
        let now = Date()
        if let until = defaults.object(forKey: Keys.backoffUntil) as? Date, until > now {
            if kind == .manual { state = .failed(.rateLimited(until: until)) }
            return
        }
        guard let comparisonVersion else {
            if kind == .manual { state = .failed(.badBundle("this copy of cue-tip has no readable version")) }
            return
        }

        let previous = state
        state = .checking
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
            state = kind == .manual ? .failed(updateError) : previous
            return
        case .success(.rateLimited(let until)):
            defaults.set(until, forKey: Keys.backoffUntil)
            state = kind == .manual ? .failed(.rateLimited(until: until)) : previous
            return
        case .success(.notModified):
            guard let cached else { state = kind == .manual ? .failed(.network("GitHub sent no release")) : previous; return }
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
            latest = nil
            state = .upToDate(now)
        case .unparseable:
            NSLog("cue-tip: latest release tag %@ is not v<version>-build.<n>", release.tagName)
            latest = nil
            state = kind == .manual ? .failed(.badBundle("the latest release, \(release.tagName), has no cue-tip version")) : .upToDate(now)
        case .available(let release, let version):
            latest = (release, version)
            state = .available(release, version)
            if kind == .automatic, defaults.string(forKey: Keys.promptedTag) != release.tagName {
                presentWhenNotPlaying()
            }
        }
    }

    private func cachedRelease() -> GitHubRelease? {
        defaults.data(forKey: Keys.cachedRelease).flatMap { try? GitHubRelease.decode($0) }
    }

    private func presentWhenNotPlaying() {
        if case .playing = playback.status {
            pendingPrompt = .afterPlayback
        } else {
            if case .available(let release, _) = state { defaults.set(release.tagName, forKey: Keys.promptedTag) }
            presentPrompt()
        }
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
        guard let latest else { return }
        defaults.set(latest.release.tagName, forKey: Keys.skippedTag)
        self.latest = nil
        state = .upToDate(lastCheckDate ?? Date())
        promptWindow.close()
    }

    func openReleasePage() {
        let page = latest.map { GitHubRelease.safeReleasePage($0.release.htmlURL) } ?? GitHubRelease.releasesPageURL
        NSWorkspace.shared.open(page)
    }

    /// Clears a failure so the window or pane shows the release again.
    func dismissError() {
        guard case .failed = state else { return }
        if let latest { state = .available(latest.release, latest.version) } else { state = .idle }
    }

    // MARK: Installing

    func install() {
        guard isBusy == .quiet, let latest else { return }
        switch eligibility {
        case .manualOnly:
            openReleasePage()
            promptWindow.close()
        case .selfInstall:
            guard let current = currentVersion else { state = .failed(.badBundle("unknown running version")); return }
            guard let asset = latest.release.appAsset() else { state = .failed(.noAsset); return }
            guard GitHubRelease.checkSize(asset.size) == .acceptable else { state = .failed(.tooLarge); return }
            runInstall(release: latest.release, version: latest.version, asset: asset, running: current)
        }
    }

    func cancelInstall() {
        download?.cancel()
        installTask?.cancel()
    }

    private func runInstall(release: GitHubRelease, version: ReleaseVersion, asset: GitHubRelease.Asset, running: ReleaseVersion) {
        state = .downloading(TransferProgress(received: 0, total: Int64(asset.size)))
        let download = UpdateDownload()
        self.download = download
        let meter = DownloadMeter(total: Int64(asset.size))
        let onProgress: UpdateDownload.Progress = { [weak self] received, _ in
            Task { @MainActor in
                guard let self, case .downloading = self.state, let progress = meter.record(received) else { return }
                self.state = .downloading(progress)
            }
        }
        installTask = Task { [weak self] in
            var zip: URL?
            var work: URL?
            do {
                let file = try await download.run(asset.browserDownloadURL, maxBytes: Int64(asset.size), progress: onProgress)
                zip = file
                try Task.checkCancellation()
                self?.state = .verifying
                let workDirectory = try UpdateInstaller.makeWorkDirectory()
                work = workDirectory
                // A detached task does not inherit cancellation, so forward it by hand (this also reaches the
                // checksum download, which cancels with its task).
                let verification = Task.detached(priority: .userInitiated) { () throws -> URL in
                    try await UpdateInstaller.verifyDigest(file: file, asset: asset, release: release)
                    try Task.checkCancellation()
                    let app = try UpdateInstaller.extract(zip: file, into: workDirectory)
                    try Task.checkCancellation()
                    try UpdateInstaller.verifyBundle(app, expected: version, running: running)
                    return app
                }
                let staged = try await withTaskCancellationHandler {
                    try await verification.value
                } onCancel: {
                    verification.cancel()
                }
                try? FileManager.default.removeItem(at: file)
                zip = nil
                try Task.checkCancellation()
                guard let self else { throw CancellationError() }
                self.state = .installing
                try UpdateInstaller.swapAndRelaunch(staged: staged, workDirectory: workDirectory) {
                    UserDefaults.standard.set(release.tagName, forKey: Keys.pendingInstallTag)
                }
                // The app is quitting; the relauncher removes the work folder.
            } catch {
                if let zip { try? FileManager.default.removeItem(at: zip) }
                UpdateInstaller.removeWorkDirectory(work)
                guard let self else { return }
                self.download = nil
                self.installTask = nil
                if error is CancellationError {
                    self.state = .available(release, version)
                } else {
                    let updateError = error as? UpdateError ?? .network(error.localizedDescription)
                    NSLog("cue-tip: update failed: %@", updateError.localizedDescription)
                    self.state = .failed(updateError)
                }
            }
        }
    }
}

/// Whether a check or install is under way.
enum UpdateActivity { case quiet, busy }

/// Turns byte counts into progress at most ten times a second.
@MainActor
private final class DownloadMeter {
    private static let interval: TimeInterval = 0.1
    private let total: Int64
    private var speed = TransferSpeed()
    private var lastReport = Date.distantPast

    init(total: Int64) { self.total = total }

    func record(_ received: Int64, at now: Date = Date()) -> TransferProgress? {
        let rate = speed.record(received, at: now)
        guard now.timeIntervalSince(lastReport) >= Self.interval || received >= total else { return nil }
        lastReport = now
        return TransferProgress(received: received, total: total, bytesPerSecond: rate)
    }
}
