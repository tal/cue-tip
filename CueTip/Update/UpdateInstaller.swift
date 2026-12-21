import AppKit
import CryptoKit
import Foundation
import Security

/// Why an update can't be installed by cue-tip itself; the release page is offered instead.
enum ManualReason: Equatable {
    /// Not signed with cue-tip's Developer ID (a local or CI check build). Such builds check but never install.
    case developmentBuild
    /// macOS runs the app from a randomized read-only copy because it was opened where it was downloaded.
    case translocated
    case readOnlyVolume
    case notWritable(URL)

    var message: String {
        switch self {
        case .developmentBuild: return "This is a development build, which doesn't install updates itself."
        case .translocated: return "Move cue-tip to the Applications folder and open it from there to install updates."
        case .readOnlyVolume: return "cue-tip is on a read-only disk, so it can't replace itself."
        case .notWritable(let folder): return "cue-tip can't write to \(folder.path), so it can't replace itself."
        }
    }
}

enum UpdateEligibility: Equatable {
    case selfInstall
    case manualOnly(ManualReason)
}

enum UpdateError: LocalizedError, Equatable {
    case network(String)
    case rateLimited(until: Date)
    case noRelease
    case noAsset
    case tooLarge
    case digestMismatch
    case extractFailed
    case badBundle(String)
    case signatureInvalid(String)
    case notNotarized
    case notWritable
    case swapFailed(String)

    var errorDescription: String? {
        switch self {
        case .network(let detail): return "Couldn't reach GitHub: \(detail)"
        case .rateLimited(let until):
            return "GitHub asked cue-tip to wait. Try again after \(until.formatted(date: .omitted, time: .shortened))."
        case .noRelease: return "No cue-tip release has been published yet."
        case .noAsset: return "The release has no \(GitHubRelease.appAssetName) to install."
        case .tooLarge: return "The download is not the size the release says, or is far too large."
        case .digestMismatch: return "The download's checksum doesn't match the release."
        case .extractFailed: return "The download could not be unpacked."
        case .badBundle(let detail): return "The downloaded app isn't a valid cue-tip update: \(detail)"
        case .signatureInvalid(let detail): return "The downloaded app's signature is not valid: \(detail)"
        case .notNotarized: return "macOS did not accept the downloaded app (not notarized)."
        case .notWritable: return "cue-tip can't replace itself where it is installed."
        case .swapFailed(let detail): return "The update could not be put in place: \(detail)"
        }
    }
}

/// Downloads, verifies and swaps in a release. Authenticity comes from Apple's code signature (cue-tip's Developer ID,
/// its identifier, nested code, all architectures, revocation) plus the running app's own designated requirement and a
/// Gatekeeper (notarization) assessment. The size and SHA-256 checks only catch a damaged download.
///
/// Nothing here relaxes these checks: there is no setting or environment variable that skips one.
enum UpdateInstaller {
    static let bundleIdentifier = "by.tal.cue-tip"
    static let teamIdentifier = "54JQ6X759W"
    static let bundleName = "cue-tip.app"

    /// Developer ID Application, team 54JQ6X759W, identifier by.tal.cue-tip.
    /// `.github/workflows/release.yml` checks every release zip against the same string; keep them equal.
    static let requirementText = #"identifier "by.tal.cue-tip" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "54JQ6X759W""#

    private static let validityFlags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        .union(.enforceRevocationChecks)

    // MARK: Eligibility

    /// Whether this copy may replace itself. The signature, not `CFBundleVersion`, marks a development build: a
    /// Debug build and the real v0.1.0-build.1 both say build 1.
    static func eligibility(bundleURL: URL = Bundle.main.bundleURL) -> UpdateEligibility {
        guard runningAppSatisfiesRequirement() else { return .manualOnly(.developmentBuild) }
        if bundleURL.path.contains("/AppTranslocation/") { return .manualOnly(.translocated) }
        let values = try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        if values?.volumeIsReadOnly == true { return .manualOnly(.readOnlyVolume) }
        let parent = bundleURL.deletingLastPathComponent()
        let files = FileManager.default
        guard files.isWritableFile(atPath: parent.path), files.isWritableFile(atPath: bundleURL.path) else {
            return .manualOnly(.notWritable(parent))
        }
        return .selfInstall
    }

    private static func requirement() -> SecRequirement? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    private static func runningAppSatisfiesRequirement() -> Bool {
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, let requirement = requirement() else { return false }
        return SecCodeCheckValidity(me, [], requirement) == errSecSuccess
    }

    // MARK: Work directory

    /// A fresh folder on the app's own volume, so the verified copy is the one that is swapped in, by a rename.
    static func makeWorkDirectory(appropriateFor bundleURL: URL = Bundle.main.bundleURL) throws -> URL {
        do {
            return try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                               appropriateFor: bundleURL, create: true)
        } catch {
            throw UpdateError.notWritable
        }
    }

    static func removeWorkDirectory(_ url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Integrity

    /// The byte count must equal the asset's, then the SHA-256 must equal GitHub's digest or the `.sha256` asset's.
    static func verifyDigest(file: URL, asset: GitHubRelease.Asset, release: GitHubRelease) async throws {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        guard let size = (attributes?[.size] as? NSNumber)?.intValue, size == asset.size,
              GitHubRelease.checkSize(size) == .acceptable
        else { throw UpdateError.tooLarge }

        let expected: String
        if let digest = asset.expectedSHA256() {
            expected = digest
        } else {
            expected = try await fetchChecksumFile(release)
        }
        guard try sha256(of: file) == expected else { throw UpdateError.digestMismatch }
    }

    private static func fetchChecksumFile(_ release: GitHubRelease) async throws -> String {
        guard let asset = release.checksumAsset(), asset.size <= GitHubRelease.maxChecksumBytes,
              GitHubRelease.isAllowedDownloadHost(asset.browserDownloadURL) == .allowed
        else { throw UpdateError.digestMismatch }
        let download = UpdateDownload()
        let file = try await download.run(asset.browserDownloadURL, maxBytes: Int64(GitHubRelease.maxChecksumBytes)) { _, _ in }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let hash = GitHubRelease.parseShasumFile(text, expectedName: GitHubRelease.appAssetName)
        else { throw UpdateError.digestMismatch }
        return hash
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Unpacking

    /// Unzips with `ditto` (which restores the extended attributes `ditto -c -k --sequesterRsrc` stored, so the
    /// signature and stapled ticket survive). The archive must hold exactly one real folder, `cue-tip.app`.
    static func extract(zip: URL, into workDirectory: URL) throws -> URL {
        let destination = workDirectory.appendingPathComponent("unpacked", isDirectory: true)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        } catch {
            throw UpdateError.extractFailed
        }
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, destination.path]).status == 0 else { throw UpdateError.extractFailed }

        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: destination.path),
              entries == [bundleName]
        else { throw UpdateError.badBundle("expected only \(bundleName) in the archive") }
        let app = destination.appendingPathComponent(bundleName, isDirectory: true)
        let values = try? app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values?.isSymbolicLink == false, values?.isDirectory == true else {
            throw UpdateError.badBundle("\(bundleName) is not a folder")
        }
        return app
    }

    // MARK: Verification

    /// Checks the exact copy that will be swapped in. Last step before the swap.
    static func verifyBundle(_ app: URL, expected: ReleaseVersion, running: ReleaseVersion) throws {
        // 1. It says it is the tagged, newer cue-tip.
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw UpdateError.badBundle("no Info.plist") }
        guard info["CFBundleIdentifier"] as? String == bundleIdentifier else {
            throw UpdateError.badBundle("wrong bundle identifier")
        }
        guard let staged = ReleaseVersion.current(info) else { throw UpdateError.badBundle("no version") }
        guard staged == expected else {
            throw UpdateError.badBundle("it is \(staged.display), but the release is \(expected.display)")
        }
        guard staged > running else {
            throw UpdateError.badBundle("\(staged.display) is not newer than \(running.display)")
        }

        // 2. Signed by cue-tip's Developer ID, everywhere, unrevoked.
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            throw UpdateError.signatureInvalid("unreadable code signature")
        }
        guard let requirement = requirement() else { throw UpdateError.signatureInvalid("bad requirement") }
        try check(staticCode, against: requirement, what: "Developer ID")

        // 3. Also satisfies what the running app was signed to be.
        var me: SecCode?
        var myStatic: SecStaticCode?
        var designated: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &myStatic) == errSecSuccess, let myStatic,
              SecCodeCopyDesignatedRequirement(myStatic, [], &designated) == errSecSuccess, let designated
        else { throw UpdateError.signatureInvalid("no designated requirement for the running app") }
        try check(staticCode, against: designated, what: "designated requirement")

        // 4. Gatekeeper accepts it, which needs notarization.
        let assessment = run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path])
        guard assessment.status == 0 else {
            NSLog("cue-tip: spctl rejected update: %@", assessment.output)
            throw UpdateError.notNotarized
        }
    }

    private static func check(_ code: SecStaticCode, against requirement: SecRequirement, what: String) throws {
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, validityFlags, requirement, &error)
        guard status == errSecSuccess else {
            let detail = error?.takeRetainedValue().localizedDescription ?? "OSStatus \(status)"
            throw UpdateError.signatureInvalid("\(what): \(detail)")
        }
    }

    // MARK: Swap and relaunch

    /// Waits for the old process to exit (up to about ten minutes), opens the new app, then deletes the work folder, which by then holds the
    /// old bundle. Values arrive as positional arguments ($1 pid, $2 app path, $3 work folder), never interpolated.
    private static let relaunchScript = """
    pid="$1"; app="$2"; work="$3"
    i=0
    while /bin/kill -0 "$pid" 2>/dev/null; do
      i=$((i + 1))
      # After about ten minutes, stop waiting and carry on, so the work folder never lingers.
      if [ "$i" -gt 6000 ]; then break; fi
      /bin/sleep 0.1
    done
    /usr/bin/open "$app"
    /bin/rm -rf "$work"
    """

    /// Swaps the verified copy into place and quits; the relauncher opens the new copy once this process is gone, so
    /// `shutdown()` has unlinked the socket and the new copy becomes the running instance.
    /// On a failed swap, nothing on disk has changed.
    @MainActor
    static func swapAndRelaunch(staged: URL, workDirectory: URL, bundleURL: URL = Bundle.main.bundleURL,
                                onSwapped: () -> Void) throws {
        if renamex_np(staged.path, bundleURL.path, UInt32(RENAME_SWAP)) != 0 {
            let code = errno
            guard code == ENOTSUP || code == EINVAL else {
                throw UpdateError.swapFailed(String(cString: strerror(code)))
            }
            do {
                _ = try FileManager.default.replaceItemAt(bundleURL, withItemAt: staged)
            } catch {
                throw UpdateError.swapFailed(error.localizedDescription)
            }
        }
        onSwapped()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", relaunchScript, "sh",
                             String(ProcessInfo.processInfo.processIdentifier), bundleURL.path, workDirectory.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            // The new version is in place; it starts next launch.
            NSLog("cue-tip: relauncher failed to start: %@", error.localizedDescription)
        }
        NSApp.terminate(nil)
    }

    // MARK: Processes

    /// Runs a tool with an argument array (no shell) and waits. Call off the main thread.
    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }
}

/// One cancellable HTTPS download that follows redirects only to GitHub's hosts and stops past `maxBytes`.
final class UpdateDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    typealias Progress = @Sendable (_ received: Int64, _ total: Int64) -> Void

    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?
    private var session: URLSession?
    private var progress: Progress = { _, _ in }
    private var maxBytes: Int64 = 0
    private var cancelled = Cancellation.running

    private enum Cancellation { case running, cancelled }

    /// Downloads `url` into a temporary file the caller owns.
    func run(_ url: URL, maxBytes: Int64, progress: @escaping Progress) async throws -> URL {
        guard GitHubRelease.isAllowedDownloadHost(url) == .allowed else { throw UpdateError.network("refused \(url.host ?? "host")") }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 60
                configuration.timeoutIntervalForResource = 30 * 60
                configuration.urlCache = nil
                configuration.httpCookieStorage = nil
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                var request = URLRequest(url: url)
                request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
                let task = session.downloadTask(with: request)
                lock.lock()
                self.continuation = continuation
                self.session = session
                self.task = task
                self.progress = progress
                self.maxBytes = maxBytes
                let state = cancelled
                lock.unlock()
                if state == .cancelled {
                    finish(.failure(CancellationError()))
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            cancel()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = .cancelled
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        lock.unlock()
        session?.invalidateAndCancel()
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, GitHubRelease.isAllowedDownloadHost(url) == .allowed else {
            completionHandler(nil)
            task.cancel()
            finish(.failure(UpdateError.network("refused a redirect to \(request.url?.host ?? "an unknown host")")))
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock()
        let limit = maxBytes
        let report = progress
        lock.unlock()
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            downloadTask.cancel()
            finish(.failure(UpdateError.tooLarge))
            return
        }
        report(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            finish(.failure(UpdateError.network("download answered \(code)")))
            return
        }
        // `location` is deleted when this returns, so move it now.
        let kept = FileManager.default.temporaryDirectory
            .appendingPathComponent("cue-tip-update-\(UUID().uuidString)", isDirectory: false)
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            finish(.success(kept))
        } catch {
            finish(.failure(UpdateError.network(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as? URLError)?.code == .cancelled {
            lock.lock()
            let state = cancelled
            lock.unlock()
            finish(.failure(state == .cancelled ? CancellationError() : UpdateError.network("cancelled")))
        } else {
            finish(.failure(UpdateError.network(error.localizedDescription)))
        }
    }
}
