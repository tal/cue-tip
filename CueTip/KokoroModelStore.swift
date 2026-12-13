import FluidAudio
import Foundation

enum KokoroModelState: Equatable {
    /// This Mac cannot run the model; the text says why.
    case unsupported(String)
    case notDownloaded
    case downloading(TransferProgress)
    case ready
    case failed(String)
}

/// Owns the Kokoro model, on disk and in memory.
///
/// Nothing is downloaded except by `download()`. FluidAudio would fetch whatever it misses on its own, so the files are
/// checked against a manifest, written once a download is complete and has loaded, before the library may touch them.
@MainActor
final class KokoroModelStore: ObservableObject {
    static let shared = KokoroModelStore(directory: defaultDirectory)

    /// The download, rounded, for Settings.
    static let downloadSize = "216 MB"

    @Published private(set) var state: KokoroModelState

    /// Relative paths and sizes of every downloaded file.
    private typealias Manifest = [String: Int]

    /// What the next download may do with the files on disk.
    private enum LeftoverFiles { case keep, discard }

    private static let manifestName = "manifest.json"
    /// Sizes in MB, which weigh the progress. The check at the end comes on top, at 100%.
    private static let modelsWeight = 132.0
    private static let pronunciationWeight = 2.0
    private static let lexiconWeight = 10.0
    private static let voicesWeight = 72.0
    private static let totalWeight = modelsWeight + pronunciationWeight + lexiconWeight + voicesWeight
    private static let progressStep = 0.005
    private static let bytesPerWeight = 1_000_000.0
    private static let speedInterval: TimeInterval = 1
    /// The library stores a voice of 2.6 MB in 0.52 MB.
    private static let voiceShrinkage = 5.0
    private static let parallelVoices = 4
    private nonisolated static let voiceAttempts = 3
    /// The loaded model takes hundreds of megabytes, and about 0.1 s to load again.
    private static let idleLimit: TimeInterval = 300

    private let directory: URL
    private var leftovers = LeftoverFiles.keep
    /// Bumped by every download and cancel, so a download that is winding down cannot change the state.
    private var attempt = 0
    private var downloadTask: Task<Void, Never>?
    private var speedTask: Task<Void, Never>?
    /// Bytes downloaded for each byte that the files grow.
    private var bytesPerStoredByte = 1.0
    /// Shared by every request. Dropping it is safe at any time: a request holds the model it is using.
    private var loadTask: Task<KokoroModel, Error>?
    private var idleTimer: Timer?

    init(directory: URL) {
        self.directory = directory
        if let reason = Self.unsupportedReason(on: ProcessInfo.processInfo.operatingSystemVersion) {
            state = .unsupported(reason)
        } else {
            state = Self.isComplete(directory) ? .ready : .notDownloaded
        }
    }

    private static var defaultDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("CueTip/Kokoro", isDirectory: true)
    }

    /// macOS 26.4 to 26.5 crash inside Core ML on this model, which no error handling can catch.
    static func unsupportedReason(on version: OperatingSystemVersion) -> String? {
        #if arch(x86_64)
        return "Kokoro needs a Mac with Apple silicon."
        #else
        guard version.majorVersion == 26, (4...5).contains(version.minorVersion) else { return nil }
        return "Kokoro needs macOS 26.6 or later."
        #endif
    }

    // MARK: Download

    /// Downloads the model, keeping whatever an earlier attempt finished.
    func download() {
        switch state {
        case .unsupported, .downloading, .ready: return
        case .notDownloaded, .failed: break
        }
        attempt += 1
        let current = attempt
        let previous = downloadTask
        state = .downloading(TransferProgress(received: 0, total: Int64(Self.totalWeight * Self.bytesPerWeight)))
        downloadTask = Task {
            // Two downloads must not write the same files.
            await previous?.value
            guard current == attempt else { return }
            measureSpeed(current)
            do {
                let model = try await fetch(attempt: current)
                guard current == attempt else { return }
                loadTask = Task { model }
                releaseWhenIdle()
                state = .ready
            } catch {
                guard current == attempt else { return }
                NSLog("cue-tip: could not download Kokoro: %@", String(describing: error))
                state = .failed(Self.message(for: error))
            }
        }
    }

    func cancelDownload() {
        guard case .downloading = state else { return }
        attempt += 1
        downloadTask?.cancel()
        state = .notDownloaded
    }

    private func fetch(attempt current: Int) async throws -> KokoroModel {
        if leftovers == .discard {
            try? FileManager.default.removeItem(at: directory)
            leftovers = .keep
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)

        // `ModelHub.download` compares each file with the published one. The library's own "ensure" calls only look for
        // the folders, so they would take a canceled download for a finished one.
        try await ModelHub.download(.kokoroAne, to: directory,
                                    additionalModelNames: [ModelNames.KokoroAne.vocoderFloat32],
                                    progressHandler: progressHandler(from: 0, weight: Self.modelsWeight, current))
        // Only now: "Try Again" without a connection must not turn complete files into "not downloaded". Until here the
        // manifest is still right, as it holds the size of every file.
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.manifestName))
        var done = Self.modelsWeight
        try await ModelHub.download(.kokoro, to: directory, variant: "g2p-only",
                                    progressHandler: progressHandler(from: done, weight: Self.pronunciationWeight, current))
        done += Self.pronunciationWeight
        let lexicon = await KokoroAneResourceDownloader.ensureEnglishLexicon(directory: directory)
        try Task.checkCancellation()
        guard lexicon != nil else { throw KokoroDownloadError.incomplete }
        done += Self.lexiconWeight
        advance(to: done, current)

        if current == attempt { bytesPerStoredByte = Self.voiceShrinkage }
        try await fetchVoices { finished in
            self.advance(to: done + Self.voicesWeight * finished, current)
        }
        done += Self.voicesWeight

        // Listed before loading, which adds caches of its own.
        let manifest = try Self.files(in: directory)
        let model: KokoroModel
        do {
            model = try await KokoroModel.load(from: directory)
        } catch {
            try Task.checkCancellation()
            if current == attempt { leftovers = .discard }
            NSLog("cue-tip: the downloaded Kokoro model did not load: %@", String(describing: error))
            throw KokoroDownloadError.damaged
        }
        try Task.checkCancellation()
        try JSONEncoder().encode(manifest)
            .write(to: directory.appendingPathComponent(Self.manifestName), options: .atomic)
        return model
    }

    /// Every voice is fetched up front, so that picking one never needs the network. `onProgress` gets 0 to 1.
    private func fetchVoices(onProgress: (Double) -> Void) async throws {
        let repository = KokoroModel.repository(in: directory)
        let voices = KokoroSpeech.shared.voices.map(\.id)
        var waiting = voices[...]
        var finished = 0
        try await withThrowingTaskGroup(of: Void.self) { group in
            for voice in waiting.prefix(Self.parallelVoices) {
                group.addTask { try await Self.fetchVoice(voice, into: repository) }
            }
            waiting = waiting.dropFirst(Self.parallelVoices)
            while try await group.next() != nil {
                finished += 1
                onProgress(Double(finished) / Double(voices.count))
                guard let voice = waiting.popFirst() else { continue }
                group.addTask { try await Self.fetchVoice(voice, into: repository) }
            }
        }
    }

    /// The library reports every failure here, cancellation included, as a voice that does not exist.
    private nonisolated static func fetchVoice(_ voice: String, into repository: URL) async throws {
        for remaining in (0..<voiceAttempts).reversed() {
            try Task.checkCancellation()
            do {
                _ = try await KokoroAneResourceDownloader.ensureVoicePack(voice, repoDirectory: repository)
                return
            } catch {
                try Task.checkCancellation()
                if remaining == 0 { throw error }
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The library counts a download as the first half of its progress; the other half is loading, which it does not do
    /// here.
    private func progressHandler(from done: Double, weight: Double, _ current: Int) -> ProgressHandler {
        { [weak self] progress in
            let fraction = min(1, progress.fractionCompleted * 2)
            Task { @MainActor in self?.advance(to: done + weight * fraction, current) }
        }
    }

    private func advance(to done: Double, _ current: Int) {
        guard current == attempt, case .downloading(var shown) = state else { return }
        let progress = min(1, done / Self.totalWeight)
        // Updates can arrive out of order.
        guard progress >= shown.fraction + Self.progressStep || (progress == 1 && shown.fraction < 1) else { return }
        shown.received = Int64(progress * Double(shown.total))
        state = .downloading(shown)
    }

    /// Follows the growth of the files. The progress cannot give the speed: it jumps over files that an earlier attempt
    /// left here.
    private func measureSpeed(_ current: Int) {
        speedTask?.cancel()
        bytesPerStoredByte = 1
        speedTask = Task { [directory] in
            var speed = TransferSpeed()
            var lastSize: Int64?
            var received: Int64 = 0
            while !Task.isCancelled, current == attempt, case .downloading = state {
                let size = await Task.detached { Self.size(of: directory) }.value
                guard !Task.isCancelled, current == attempt, case .downloading(var shown) = state else { return }
                received += Int64(Double(max(0, size - (lastSize ?? size))) * bytesPerStoredByte)
                lastSize = size
                shown.bytesPerSecond = speed.record(received, at: Date())
                if state != .downloading(shown) { state = .downloading(shown) }
                try? await Task.sleep(for: .seconds(Self.speedInterval))
            }
        }
    }

    private nonisolated static func size(of directory: URL) -> Int64 {
        guard let paths = FileManager.default.enumerator(atPath: directory.path) else { return 0 }
        var size: Int64 = 0
        while paths.nextObject() != nil {
            guard paths.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
            size += (paths.fileAttributes?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return size
    }

    private static func message(for error: Error) -> String {
        if let error = error as? KokoroDownloadError { return error.localizedDescription }
        var next: Error? = error
        while let current = next {
            if let urlError = current as? URLError {
                switch urlError.code {
                case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                     .timedOut:
                    return "Connect to the internet to download Kokoro."
                default: break
                }
            }
            let nsError = current as NSError
            if (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC))
                || (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError) {
                return "There isn’t enough space on this Mac for Kokoro."
            }
            if case DownloadError.downloadFailed(_, let underlying) = current {
                next = underlying
            } else {
                next = nsError.userInfo[NSUnderlyingErrorKey] as? Error
            }
        }
        return KokoroDownloadError.incomplete.localizedDescription
    }

    // MARK: Files

    private static func files(in directory: URL) throws -> Manifest {
        guard let paths = FileManager.default.enumerator(atPath: directory.path) else {
            throw KokoroDownloadError.incomplete
        }
        var files = Manifest()
        while let path = paths.nextObject() as? String {
            guard paths.fileAttributes?[.type] as? FileAttributeType == .typeRegular,
                  let size = paths.fileAttributes?[.size] as? Int else { continue }
            files[path] = size
        }
        return files
    }

    private static func isComplete(_ directory: URL) -> Bool {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(manifestName)),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data), !manifest.isEmpty else { return false }
        return manifest.allSatisfy { path, size in
            let attributes = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(path).path)
            return attributes?[.size] as? Int == size
        }
    }

    // MARK: Loading

    /// The model, loaded by the first request and then shared. Canceling one request does not cancel the load.
    func loadedModel() async throws -> KokoroModel {
        switch state {
        case .unsupported(let reason): throw KokoroError.unsupported(reason)
        case .notDownloaded, .downloading, .failed: throw KokoroError.notDownloaded
        case .ready: break
        }
        releaseWhenIdle()
        if loadTask == nil {
            guard Self.isComplete(directory) else {
                state = .notDownloaded
                throw KokoroError.notDownloaded
            }
            let directory = directory
            loadTask = Task.detached(priority: .userInitiated) { try await KokoroModel.load(from: directory) }
        }
        guard let task = loadTask else { throw KokoroError.notLoaded }
        do {
            return try await Self.value(of: task)
        } catch {
            try Task.checkCancellation()
            // Another request may already have dealt with this failure.
            if loadTask == task {
                NSLog("cue-tip: Kokoro did not load: %@", String(describing: error))
                loadTask = nil
                // "Try Again" repairs the files.
                state = .failed(KokoroError.notLoaded.localizedDescription)
            }
            throw KokoroError.notLoaded
        }
    }

    /// Waits for a shared task, but stops waiting at once when the caller is canceled.
    private static func value(of task: Task<KokoroModel, Error>) async throws -> KokoroModel {
        let results = AsyncThrowingStream<KokoroModel, Error> { continuation in
            Task {
                do {
                    continuation.yield(try await task.value)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
        for try await model in results { return model }
        throw CancellationError()
    }

    private func releaseWhenIdle() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: Self.idleLimit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadTask = nil }
        }
    }
}

private enum KokoroDownloadError: LocalizedError {
    case incomplete
    case damaged

    var errorDescription: String? {
        switch self {
        case .incomplete: return "Kokoro couldn’t be downloaded. Check your connection and try again."
        case .damaged: return "The Kokoro download was damaged. Try again to replace it."
        }
    }
}
