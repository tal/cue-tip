import AppKit
import SwiftUI

/// The "Software Update" window: a plain, non-modal window, so playback and the run loop carry on while it is open.
@MainActor
final class UpdatePromptWindowController: NSWindowController, NSWindowDelegate {
    private unowned let updates: UpdateController

    init(updates: UpdateController) {
        self.updates = updates
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "Software Update"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentViewController = NSHostingController(rootView: UpdatePromptView(updates: updates))
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func show() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.bringToFront()
    }

    override func close() {
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Closing with the button means Later; an error is cleared so the next open shows the release.
        updates.dismissError()
    }
}
