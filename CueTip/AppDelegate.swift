import AppKit

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: AppCoordinator?
    private var signalSources: [DispatchSourceSignal] = []
    private(set) var quit: QuitProgress = .notStarted

    enum QuitProgress {
        case notStarted
        /// Handing other media back; AppKit is waiting for the `.terminateLater` reply.
        case preparing
        /// Still handing back, but AppKit went on to `applicationWillTerminate` without the reply, which waits there.
        case preparingInWillTerminate
        case ready
    }

    @MainActor
    static func main() {
        if let status = CommandTool.run(Array(CommandLine.arguments.dropFirst())) { exit(status) }
        // Writes to a helper that already exited must fail with EPIPE instead of killing the app.
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMenu()
        PluginLink.install()

        let coordinator = AppCoordinator()
        self.coordinator = coordinator
        coordinator.start()
        installTerminationSignalHandlers()

        if ProcessInfo.processInfo.environment["CUETIP_OPEN_WINDOW_AT_LAUNCH"] == "1" {
            coordinator.openMainWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Opening the app again while it runs (Dock, Finder, Spotlight, `open`) brings up the history and settings window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator?.openMainWindow()
        return false
    }

    /// How long quitting waits for other media to be played again. An adapter call can't be interrupted, so past
    /// this the app quits anyway.
    private static let handBackLimit: TimeInterval = 2

    /// Quits at once when nothing is owed to other media. Otherwise hands it back off the main thread and answers
    /// AppKit's `.terminateLater` through `QuitPreparation`, which reaches the main thread without the main dispatch
    /// queue: `terminate(_:)` is also called from main-queue blocks (the signal sources below, the hand-off to a
    /// running instance, the update installer), and AppKit's wait for the reply does not drain that queue then.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch quit {
        case .ready:
            return .terminateNow
        case .preparing, .preparingInWillTerminate:
            // Not reached in practice: while a reply is pending AppKit does not ask again. A second `terminate(_:)`
            // goes straight to `applicationWillTerminate`, which finishes the hand-back itself.
            return .terminateLater
        case .notStarted:
            guard let handBack = coordinator?.prepareForQuit() else {
                quit = .ready
                return .terminateNow
            }
            quit = .preparing
            QuitPreparation.run(handBack, limit: Self.handBackLimit) { [self] end in
                if end == .timedOut {
                    NSLog("cue-tip: other media was not handed back within %.0f s; quitting anyway", Self.handBackLimit)
                }
                let waiting = quit
                quit = .ready
                if waiting == .preparing { NSApp.reply(toApplicationShouldTerminate: true) }
            }
            return .terminateLater
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // A second quit request while the reply was pending (another Apple Event quit, Cmd-Q, log out) lands here
        // with the hand-back still running. Exiting now would leave the media cue-tip paused, paused. Wait for it
        // on the run loop; `QuitPreparation` ends it at `handBackLimit` at the latest.
        if quit == .preparing {
            quit = .preparingInWillTerminate
            while quit == .preparingInWillTerminate {
                CFRunLoopRunInMode(.defaultMode, 0.05, true)
            }
        }
        coordinator?.shutdown()
    }

    /// Routes SIGTERM and SIGINT through a normal quit so applicationWillTerminate unlinks the socket. A signal that
    /// arrives while a quit is already under way does nothing.
    private func installTerminationSignalHandlers() {
        for signalNumber in [SIGTERM, SIGINT] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { NSApp.terminateFromRunLoop() }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func installMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About cue-tip", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let checkForUpdates = appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        checkForUpdates.target = self
        appMenu.addItem(.separator())
        let settings = appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit cue-tip", action: #selector(NSApplication.terminateFromRunLoop(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        menu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        NSApp.mainMenu = menu
    }

    @MainActor
    @objc private func openSettings() { coordinator?.openSettings() }

    @MainActor
    @objc private func checkForUpdates() { coordinator?.checkForUpdates() }
}

extension NSApplication {
    /// How cue-tip's own code and menus ask to quit: `terminate(_:)`, called from a main run-loop block, and only
    /// when no quit is under way.
    ///
    /// - From a run-loop block, because some callers are inside a main-queue block (a dispatch source,
    ///   `DispatchQueue.main.async`, a main-actor task). AppKit waits for a `.terminateLater` reply in a nested run
    ///   loop, and a nested loop started from a main-queue block does not drain the main queue. Quit itself no longer
    ///   needs that queue (`QuitPreparation`), but letting go of Now Playing does, and until it lands other media is
    ///   not played again.
    /// - Only once, because a second `terminate(_:)` while the reply is pending makes AppKit skip the wait and go
    ///   straight to `applicationWillTerminate` (kill, then Ctrl-C). The delegate already has the quit in hand.
    @MainActor
    @objc func terminateFromRunLoop(_ sender: Any? = nil) {
        let mainLoop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(mainLoop, CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated {
                // Checked when the block runs: two requests can be queued before the first one starts.
                if let delegate = NSApp.delegate as? AppDelegate, delegate.quit != .notStarted { return }
                NSApp.terminate(nil)
            }
        }
        CFRunLoopWakeUp(mainLoop)
    }
}
