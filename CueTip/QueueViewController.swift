import AppKit

final class QueueViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private struct Session {
        let project: String
        let time: String
        let title: String
        let original: String
        let spoken: String
    }

    private let sessions = [
        Session(project: "cue-tip", time: "Just now", title: "Your listening queue is ready",
                original: "## Session complete\n\n- Added a native macOS window.\n- Created a queue sidebar and playback controls.\n- Kept playback opt-in.\n\nNext: connect a Claude Code hook and choose a speech engine.",
                spoken: "Your listening queue is ready. There’s a native macOS window, a sidebar for your sessions, and playback controls. New sessions wait for you to press play. Next, you can connect a Claude Code hook and choose a speech engine."),
        Session(project: "website", time: "12 minutes ago", title: "A little polish for the homepage",
                original: "Updated the homepage spacing and navigation. The layout now adapts to smaller windows. All checks passed.",
                spoken: "The homepage has a little more breathing room. Navigation is clearer, and the layout adapts to smaller windows. All checks passed."),
        Session(project: "Clipboard", time: "28 minutes ago", title: "Something to listen to later",
                original: "Save an interesting paragraph here and come back to it when your eyes need a break.",
                spoken: "Save an interesting paragraph here and come back to it when your eyes need a break.")
    ]

    private let table = NSTableView()
    private let heading = NSTextField(labelWithString: "")
    private let metadata = NSTextField(labelWithString: "")
    private let body = NSTextView()
    private let mode = NSSegmentedControl(labels: ["Speakable", "Original"], trackingMode: .selectOne, target: nil, action: nil)
    private let play = NSButton(title: "Play preview", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "Ready when you are")
    private var isPlaying = false

    override func loadView() {
        view = NSView()
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(split)
        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split.topAnchor.constraint(equalTo: view.topAnchor),
            split.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let sidebar = NSView()
        sidebar.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        let queueTitle = NSTextField(labelWithString: "Listening queue")
        queueTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        let queueNote = NSTextField(labelWithString: "3 sample sessions · nothing auto-plays")
        queueNote.font = .systemFont(ofSize: 11)
        queueNote.textColor = .secondaryLabelColor

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Session"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 78
        table.style = .sourceList
        table.dataSource = self
        table.delegate = self
        let queueScroll = NSScrollView()
        queueScroll.documentView = table
        queueScroll.hasVerticalScroller = true
        queueScroll.drawsBackground = false
        let sidebarStack = stack([queueTitle, queueNote, queueScroll], spacing: 10)
        pin(sidebarStack, inside: sidebar, inset: 20)
        split.addArrangedSubview(sidebar)

        let detail = NSView()
        heading.font = .systemFont(ofSize: 26, weight: .semibold)
        heading.lineBreakMode = .byWordWrapping
        heading.maximumNumberOfLines = 2
        metadata.textColor = .secondaryLabelColor
        mode.selectedSegment = 0
        mode.target = self
        mode.action = #selector(selectTextVersion)

        body.isEditable = false
        body.isSelectable = true
        body.font = .systemFont(ofSize: 17)
        body.textContainerInset = NSSize(width: 12, height: 16)
        body.autoresizingMask = [.width]
        body.isVerticallyResizable = true
        body.isHorizontallyResizable = false
        body.textContainer?.widthTracksTextView = true
        let textScroll = NSScrollView()
        textScroll.documentView = body
        textScroll.hasVerticalScroller = true
        textScroll.borderType = .bezelBorder
        textScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true

        play.bezelStyle = .rounded
        play.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")
        play.imagePosition = .imageLeading
        play.target = self
        play.action = #selector(togglePlayback)
        status.textColor = .secondaryLabelColor
        let controls = NSStackView(views: [play, status])
        controls.spacing = 12
        let mockNote = NSTextField(wrappingLabelWithString: "AppKit mock · Playback controls preview the interface. Speech, yapsody hooks, and speakable rewriting aren’t connected yet.")
        mockNote.font = .systemFont(ofSize: 12)
        mockNote.textColor = .secondaryLabelColor

        let detailStack = stack([metadata, heading, mode, textScroll, controls, mockNote], spacing: 18)
        pin(detailStack, inside: detail, inset: 28)
        split.addArrangedSubview(detail)
        split.setPosition(280, ofDividerAt: 0)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        updateSession()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { sessions.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let session = sessions[row]
        let title = NSTextField(labelWithString: session.project)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let preview = NSTextField(labelWithString: session.title)
        preview.lineBreakMode = .byTruncatingTail
        preview.textColor = .secondaryLabelColor
        let time = NSTextField(labelWithString: session.time)
        time.font = .systemFont(ofSize: 10)
        time.textColor = .tertiaryLabelColor
        return stack([title, preview, time], spacing: 4)
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateSession() }

    @objc private func selectTextVersion() { updateText() }

    @objc private func togglePlayback() {
        isPlaying.toggle()
        play.title = isPlaying ? "Pause preview" : "Play preview"
        play.image = NSImage(systemSymbolName: isPlaying ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        status.stringValue = isPlaying ? "Previewing playback state · no audio" : "Ready when you are"
    }

    private func updateSession() {
        guard sessions.indices.contains(table.selectedRow) else { return }
        let session = sessions[table.selectedRow]
        heading.stringValue = session.title
        metadata.stringValue = "\(session.project)  ·  \(session.time)"
        if isPlaying { togglePlayback() }
        updateText()
    }

    private func updateText() {
        guard sessions.indices.contains(table.selectedRow) else { return }
        let session = sessions[table.selectedRow]
        body.string = mode.selectedSegment == 0 ? session.spoken : session.original
    }

    private func stack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private func pin(_ child: NSView, inside parent: NSView, inset: CGFloat) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset)
        ])
        if let stack = child as? NSStackView {
            for item in stack.arrangedSubviews {
                item.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
    }
}
