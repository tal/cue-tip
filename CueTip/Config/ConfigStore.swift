import AppKit
import SwiftUI

extension Notification.Name {
    /// config.toml was read while the app was running. Posted on the main thread, after `UserDefaults` has its values.
    static let configRead = Notification.Name("CueTip.configRead")
}

/// Both config files, read and checked without using them.
@MainActor
struct ConfigFiles {
    let keys: APIKeyStore.Decoded
    let settings: ConfigSync.ReadResult

    /// Throws when either has a problem.
    init(checking sync: ConfigSync) throws {
        keys = try APIKeyStore.check()
        settings = try sync.check()
    }

    var warnings: [String] {
        switch settings {
        case .missing: return keys.warnings
        case .decoded(let decoded): return keys.warnings + decoded.warnings
        }
    }
}

/// Keeps config.toml and the running app the same: reads the file at launch and when asked, and saves changes made in
/// the app shortly after they happen.
@MainActor
final class ConfigStore: ObservableObject {
    enum Status: Equatable {
        case saved
        /// The file could not be read or written, so it and the app may differ.
        case failed(String)
    }

    enum Phase { case waiting, launched }

    private(set) var phase = Phase.waiting
    @Published private(set) var status = Status.saved
    /// What to know about files that can be used, such as keys that were ignored.
    @Published private(set) var warnings: [String] = []
    /// Goes up with every read, so views that keep their own copy of a setting can start over.
    @Published private(set) var readCount = 0

    private let sync: ConfigSync
    /// The app's values when they last matched the file. Only what differs from them is saved.
    private var synced: ConfigSync.Values
    private var observer: NSObjectProtocol?
    private var pendingSave: Timer?
    /// Long enough that dragging a slider writes the file a few times, not sixty times a second.
    private static let saveDelay: TimeInterval = 0.5

    init(sync: ConfigSync? = nil) {
        let sync = sync ?? AppConfig.sync()
        self.sync = sync
        synced = sync.current()
    }

    /// Call before anything reads a setting. With no config.toml yet, makes one from the current settings.
    func launch() {
        phase = .launched
        do {
            try APIKeyStore.migrate()
            let keys = try APIKeyStore.check()
            APIKeyStore.use(keys)
            warnings = keys.warnings
        } catch {
            fail(error)
        }
        do {
            switch try sync.check() {
            case .missing: try sync.save(sync.current(), changedFrom: nil)
            case .decoded(let decoded):
                sync.apply(decoded)
                warnings += decoded.warnings
            }
        } catch {
            fail(error)
        }
        synced = sync.current()
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleSave() }
        }
    }

    /// Replaces the app's settings and keys with the files'. A change in the app that was about to be saved is saved
    /// first, so it is not lost. If either file has a problem, nothing changes.
    /// Returns warnings about keys that were ignored.
    func read() throws -> [String] {
        if pendingSave != nil { saveChanges() }
        do {
            let files = try ConfigFiles(checking: sync)
            guard case .decoded(let decoded) = files.settings else {
                throw ConfigError(file: sync.file, problems: ["no such file. `cue-tip config write` creates it"])
            }
            APIKeyStore.use(files.keys)
            sync.apply(decoded)
            NotificationCenter.default.post(name: .configRead, object: nil)
            synced = sync.current()
            status = .saved
            readCount += 1
            warnings = files.warnings
            return warnings
        } catch {
            fail(error)
            throw error
        }
    }

    /// Writes every setting to config.toml, over any edits there that were not read. API keys are already in their file.
    func write() throws {
        do {
            let values = sync.current()
            try sync.save(values, changedFrom: nil)
            synced = values
        } catch {
            fail(error)
            throw error
        }
        checkFiles()
    }

    /// Saves a change that is still waiting for its delay, then stops watching.
    func shutdown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        saveChanges()
    }

    private func scheduleSave() {
        // Not restarted by further changes, so a steady stream of them can't hold the save off.
        guard pendingSave == nil else { return }
        let timer = Timer(timeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveChanges() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pendingSave = timer
    }

    private func saveChanges() {
        pendingSave?.invalidate()
        pendingSave = nil
        let values = sync.current()
        guard values != synced else { return }
        do {
            try sync.save(values, changedFrom: synced)
            synced = values
        } catch {
            return fail(error)
        }
        checkFiles()
    }

    /// After a save, the files can still have a problem that it did not touch.
    private func checkFiles() {
        do {
            warnings = try ConfigFiles(checking: sync).warnings
            status = .saved
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        let next = Status.failed(error.localizedDescription)
        guard next != status else { return }
        status = next
        NSLog("cue-tip: config: %@", error.localizedDescription)
    }
}

/// Where the settings are kept, for Settings, and what is wrong with the files.
struct ConfigFileSection: View {
    @ObservedObject var config: ConfigStore

    var body: some View {
        Section {
            LabeledContent {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([ConfigFile.settings.url]) }
                Button("Reload") { _ = try? config.read() }
            } label: {
                Text("Config File")
                Text(verbatim: ConfigFile.settings.displayPath)
            }
        } footer: {
            switch config.status {
            case .saved where !config.warnings.isEmpty:
                problem(config.warnings.joined(separator: "\n"))
            case .saved:
                Text("Changes here are saved to the file. After editing it yourself, click Reload or run “cue-tip config read”.")
                    .settingsFooter()
            case .failed(let message):
                problem(message)
            }
        }
    }

    private func problem(_ text: String) -> some View {
        Text(verbatim: text).foregroundStyle(.orange).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Builds a settings pane again after config.toml is read: `@AppStorage` does not notice changes to keys with dots.
struct ConfigReloading<Content: View>: View {
    @ObservedObject var config: ConfigStore
    @ViewBuilder let content: () -> Content

    var body: some View { content().id(config.readCount) }
}
