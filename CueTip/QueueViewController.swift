import AppKit

private final class QueueTableView: NSTableView {
    var onDeleteKey: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { // delete / forward delete
            onDeleteKey?()
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor
final class QueueViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private enum Row {
        case group(QueueGroup)
        case item(QueueItem)
    }

    private enum SelectionHandling { case active, suppressed }

    private unowned let coordinator: AppCoordinator
    private var store: QueueStore { coordinator.store }
    private var playback: PlaybackController { coordinator.playback }

    private var rows: [Row] = []
    private var selectedID: UUID?
    private var selectionHandling: SelectionHandling = .active
    private var storeToken: ObservationToken?
    private var playbackToken: ObservationToken?

    private let table = QueueTableView()
    private let queueNote = NSTextField(labelWithString: "")
    private let pasteBox = NSTextView()

    private let detailStack: NSStackView
    private let emptyLabel = NSTextField(labelWithString: "Nothing in the queue yet.\nFinished Claude Code turns, selections and pasted text appear here.")
    private let heading = NSTextField(labelWithString: "")
    private let metadata = NSTextField(labelWithString: "")
    private let modeControl = NSSegmentedControl(labels: ["Full", "Summary"], trackingMode: .selectOne, target: nil, action: nil)
    private let versionControl = NSSegmentedControl(labels: ["Speakable", "Original"], trackingMode: .selectOne, target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let rewriteStatus = NSTextField(labelWithString: "")
    private let retryButton = NSButton(title: "Retry", target: nil, action: nil)
    private let fallbackLabel = NSTextField(labelWithString: "fallback")
    private let fallbackNote = NSTextField(labelWithString: "")
    private let body = NSTextView()
    private let playButton = NSButton(title: "Play", target: nil, action: nil)
    private let skipButton = NSButton(title: "Skip", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let speedPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let playbackStatus = NSTextField(labelWithString: "")

    private let timeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()
    private let absoluteFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var selectedItemID: UUID? { selectedID }

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.detailStack = NSStackView()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: View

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
        split.addArrangedSubview(buildSidebar())
        split.addArrangedSubview(buildDetail())
        split.setPosition(300, ofDividerAt: 0)
    }

    private func buildSidebar() -> NSView {
        let sidebar = NSView()
        sidebar.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true

        let queueTitle = NSTextField(labelWithString: "Listening queue")
        queueTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        queueNote.font = .systemFont(ofSize: 11)
        queueNote.textColor = .secondaryLabelColor

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.dataSource = self
        table.delegate = self
        table.onDeleteKey = { [weak self] in self?.removeSelected() }
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        let queueScroll = NSScrollView()
        queueScroll.documentView = table
        queueScroll.hasVerticalScroller = true
        queueScroll.drawsBackground = false
        queueScroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        pasteBox.isEditable = true
        pasteBox.isRichText = false
        pasteBox.font = .systemFont(ofSize: 13)
        pasteBox.textContainerInset = NSSize(width: 4, height: 4)
        pasteBox.autoresizingMask = [.width]
        pasteBox.isVerticallyResizable = true
        pasteBox.isHorizontallyResizable = false
        pasteBox.textContainer?.widthTracksTextView = true
        let pasteScroll = NSScrollView()
        pasteScroll.documentView = pasteBox
        pasteScroll.hasVerticalScroller = true
        pasteScroll.borderType = .bezelBorder
        pasteScroll.heightAnchor.constraint(equalToConstant: 72).isActive = true

        let addButton = NSButton(title: "Add", target: self, action: #selector(addPasted))
        addButton.bezelStyle = .rounded
        let pasteLabel = NSTextField(labelWithString: "Paste text to listen to later")
        pasteLabel.font = .systemFont(ofSize: 11)
        pasteLabel.textColor = .secondaryLabelColor

        let sidebarStack = stack([queueTitle, queueNote, queueScroll, pasteLabel, pasteScroll, addButton], spacing: 10)
        pin(sidebarStack, inside: sidebar, inset: 20)
        return sidebar
    }

    private func buildDetail() -> NSView {
        let detail = NSView()
        sectionStyle()

        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        versionControl.target = self
        versionControl.action = #selector(versionChanged)
        let modeLabel = NSTextField(labelWithString: "Rewrite")
        modeLabel.textColor = .secondaryLabelColor
        let versionLabel = NSTextField(labelWithString: "Text")
        versionLabel.textColor = .secondaryLabelColor
        let selectors = NSStackView(views: [modeLabel, modeControl, versionLabel, versionControl])
        selectors.spacing = 10

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        rewriteStatus.textColor = .secondaryLabelColor
        retryButton.bezelStyle = .rounded
        retryButton.controlSize = .small
        retryButton.target = self
        retryButton.action = #selector(retryRewrite)
        fallbackLabel.font = .systemFont(ofSize: 11, weight: .medium)
        fallbackLabel.textColor = .systemOrange
        let statusRow = NSStackView(views: [spinner, rewriteStatus, retryButton, fallbackLabel])
        statusRow.spacing = 8

        fallbackNote.textColor = .secondaryLabelColor
        fallbackNote.font = .systemFont(ofSize: 12)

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
        textScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true

        configure(playButton, symbol: "play.fill", action: #selector(playTapped))
        configure(skipButton, symbol: "forward.end.fill", action: #selector(skipTapped))
        configure(stopButton, symbol: "stop.fill", action: #selector(stopTapped))
        speedPopup.removeAllItems()
        var value = PlaybackController.minRate
        while value <= PlaybackController.maxRate + 0.001 {
            speedPopup.addItem(withTitle: String(format: "%g×", value))
            speedPopup.lastItem?.representedObject = value
            value += PlaybackController.rateStep
        }
        speedPopup.target = self
        speedPopup.action = #selector(speedChanged)
        playbackStatus.textColor = .secondaryLabelColor
        let controls = NSStackView(views: [playButton, skipButton, stopButton, speedPopup, playbackStatus])
        controls.spacing = 10

        detailStack.setViews([metadata, heading, selectors, statusRow, fallbackNote, textScroll, controls], in: .leading)
        detailStack.orientation = .vertical
        detailStack.alignment = .leading
        detailStack.spacing = 14
        pin(detailStack, inside: detail, inset: 28)

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        detail.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: detail.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: detail.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380)
        ])
        return detail
    }

    private func sectionStyle() {
        heading.font = .systemFont(ofSize: 24, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        metadata.textColor = .secondaryLabelColor
        metadata.font = .systemFont(ofSize: 12)
    }

    private func configure(_ button: NSButton, symbol: String, action: Selector) {
        button.bezelStyle = .rounded
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: button.title)
        button.imagePosition = .imageLeading
        button.target = self
        button.action = action
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        storeToken = store.addObserver { [weak self] change in self?.storeChanged(change) }
        playbackToken = playback.addObserver { [weak self] event in self?.playbackEvent(event) }
        rebuildRows()
        if selectedID == nil, let first = firstItemID() { select(itemID: first) }
        refreshDetail(reason: .full)
        refreshPlaybackControls()
    }

    // MARK: Rows

    private func firstItemID() -> UUID? {
        for case .item(let item) in rows { return item.id }
        return nil
    }

    private func rebuildRows() {
        var built: [Row] = []
        for group in store.groups {
            built.append(.group(group))
            for item in group.items { built.append(.item(item)) }
        }
        rows = built
        selectionHandling = .suppressed
        table.reloadData()
        if let selectedID, let index = rowIndex(of: selectedID) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        selectionHandling = .active
        let count = store.items.count
        queueNote.stringValue = "\(count) \(count == 1 ? "item" : "items") · nothing auto-plays"
    }

    private func rowIndex(of id: UUID) -> Int? {
        rows.firstIndex { if case .item(let item) = $0 { return item.id == id } else { return false } }
    }

    private func select(itemID: UUID) {
        guard let index = rowIndex(of: itemID) else { return }
        selectedID = itemID
        selectionHandling = .suppressed
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        selectionHandling = .active
        table.scrollRowToVisible(index)
        selectionChanged(origin: .programmatic)
    }

    // MARK: Store / playback observation

    private enum DetailRefresh { case full, metadataOnly }

    private func storeChanged(_ change: QueueStore.Change) {
        guard isViewLoaded else { return }
        switch change {
        case .inserted:
            rebuildRows()
            if selectedID == nil, let first = firstItemID() { select(itemID: first) }
        case .updated(let id):
            rebuildRows()
            if id == selectedID { refreshDetail(reason: .metadataOnly) }
        case .removed(let id):
            let removedIndex = rowIndex(of: id)
            rebuildRows()
            if id == selectedID {
                selectedID = nil
                var candidate: UUID?
                if let removedIndex, !rows.isEmpty {
                    let start = min(removedIndex, rows.count - 1)
                    let order = Array(start..<rows.count) + Array((0..<start).reversed())
                    for index in order { if case .item(let item) = rows[index] { candidate = item.id; break } }
                }
                if let candidate { select(itemID: candidate) } else { selectionChanged(origin: .programmatic) }
            }
        }
        refreshPlaybackControls()
    }

    private func playbackEvent(_ event: PlaybackEvent) {
        guard isViewLoaded else { return }
        switch event {
        case .statusChanged, .fallbackChanged:
            refreshPlaybackControls()
        case .rateChanged:
            refreshSpeed()
        case .textChanged, .wordChanged, .voiceChanged, .previewFailed:
            break
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .group = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .group = rows[row] { return 26 }
        return 80
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .group(let group):
            let label = NSTextField(labelWithString: group.title)
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            return label
        case .item(let item):
            return itemCell(item)
        }
    }

    private func itemCell(_ item: QueueItem) -> NSView {
        let glyph = NSImageView()
        glyph.contentTintColor = .controlAccentColor
        switch item.playState {
        case .unplayed:
            glyph.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Unplayed")
            glyph.symbolConfiguration = .init(pointSize: 7, weight: .regular)
        case .playing:
            glyph.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Playing")
        case .paused:
            glyph.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: "Paused")
        case .played:
            glyph.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Played")
            glyph.contentTintColor = .tertiaryLabelColor
        }
        glyph.widthAnchor.constraint(equalToConstant: 14).isActive = true

        let time = NSTextField(labelWithString: timeFormatter.localizedString(for: item.createdAt, relativeTo: Date()))
        time.font = .systemFont(ofSize: 11)
        time.textColor = .secondaryLabelColor
        var topViews: [NSView] = [glyph, time]

        if item.selectedVersion == .speakable, (item.rewrites[item.selectedMode] ?? .pending).state == .pending {
            topViews.append(tag("rewriting…", color: .secondaryLabelColor))
        }
        if item.fallbackMarker == .usedFallback { topViews.append(tag("fallback", color: .systemOrange)) }
        let top = NSStackView(views: topViews)
        top.spacing = 6

        let preview = NSTextField(wrappingLabelWithString: item.preview)
        preview.maximumNumberOfLines = 2
        preview.lineBreakMode = .byTruncatingTail
        preview.font = .systemFont(ofSize: 13)
        preview.textColor = item.playState == .played ? .tertiaryLabelColor : .labelColor

        let cell = NSView()
        let column = NSStackView(views: [top, preview])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        column.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            column.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            column.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            preview.widthAnchor.constraint(equalTo: column.widthAnchor)
        ])
        return cell
    }

    private func tag(_ text: String, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.textColor = color
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard selectionHandling == .active else { return }
        let row = table.selectedRow
        var newID: UUID?
        if rows.indices.contains(row), case .item(let item) = rows[row] { newID = item.id }
        guard newID != selectedID else { return }
        selectedID = newID
        selectionChanged(origin: .user)
    }

    /// Who moved the selection. Only a user-driven change away from the playing item stops playback;
    /// programmatic selection (paste box, auto-select on insert/remove) must never interrupt a read.
    private enum SelectionOrigin { case user, programmatic }

    private func selectionChanged(origin: SelectionOrigin) {
        if origin == .user, let current = playback.currentItemID, current != selectedID { playback.stop(.keepAsPaused) }
        refreshDetail(reason: .full)
        refreshPlaybackControls()
    }

    // MARK: Context menu / removal

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard rows.indices.contains(row), case .item = rows[row] else { return }
        let item = NSMenuItem(title: "Remove", action: #selector(removeClicked), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func removeClicked() {
        let row = table.clickedRow
        guard rows.indices.contains(row), case .item(let item) = rows[row] else { return }
        store.remove(item.id)
    }

    private func removeSelected() {
        if let selectedID { store.remove(selectedID) }
    }

    // MARK: Detail

    private func refreshDetail(reason: DetailRefresh) {
        guard let id = selectedID, let item = store.item(id) else {
            detailStack.isHidden = true
            emptyLabel.isHidden = false
            return
        }
        detailStack.isHidden = false
        emptyLabel.isHidden = true

        switch item.source {
        case .claudeCode: heading.stringValue = item.projectName.map { "Claude Code · \($0)" } ?? "Claude Code"
        case .selection: heading.stringValue = "Selection"
        case .clipboard: heading.stringValue = "Clipboard"
        case .paste: heading.stringValue = "Pasted text"
        }
        metadata.stringValue = absoluteFormatter.string(from: item.createdAt)
        modeControl.selectedSegment = item.selectedMode == .full ? 0 : 1
        versionControl.selectedSegment = item.selectedVersion == .speakable ? 0 : 1

        let result = item.rewrites[item.selectedMode] ?? .pending
        spinner.stopAnimation(nil)
        retryButton.isHidden = true
        rewriteStatus.stringValue = ""
        switch result.state {
        case .pending:
            rewriteStatus.stringValue = "Rewriting…"
            spinner.startAnimation(nil)
        case .failed:
            rewriteStatus.stringValue = result.failureReason ?? "Rewrite failed"
            retryButton.isHidden = false
        case .ready:
            break
        }
        fallbackLabel.isHidden = item.fallbackMarker != .usedFallback

        var text = item.original
        fallbackNote.stringValue = ""
        if item.selectedVersion == .speakable {
            if result.state == .ready, let rewritten = result.text {
                text = rewritten
            } else {
                text = MarkdownStrip.strip(item.original)
                fallbackNote.stringValue = "Rewrite not ready — playing will use the plain-text fallback"
            }
        }
        fallbackNote.isHidden = fallbackNote.stringValue.isEmpty
        if body.string != text {
            body.string = text
            if reason == .full { body.scrollToBeginningOfDocument(nil) }
        }
        refreshSpeed()
    }

    private func refreshSpeed() {
        let rate = playback.rate
        if let index = speedPopup.itemArray.firstIndex(where: { (($0.representedObject as? Float) ?? 0) == rate }) {
            speedPopup.selectItem(at: index)
        }
    }

    private func refreshPlaybackControls() {
        let status = playback.status
        let selected = selectedID
        var title = "Play"
        var symbol = "play.fill"
        var message = ""
        switch status {
        case .idle:
            message = ""
        case .loading(let id):
            message = "Loading audio…"
            if id == selected { title = "Pause"; symbol = "pause.fill" }
        case .playing(let id):
            message = "Playing"
            if id == selected { title = "Pause"; symbol = "pause.fill" }
        case .paused(let id):
            message = "Paused"
            if id == selected { title = "Resume" }
        case .failed(_, let failure):
            message = failure
        }
        playButton.title = title
        playButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        playButton.isEnabled = selected != nil
        let active = playback.currentItemID != nil
        skipButton.isEnabled = active
        stopButton.isEnabled = active
        if active, let fallback = playback.fallback { message += " with \(fallback.message)" }
        playbackStatus.stringValue = message
        playbackStatus.toolTip = message
        refreshSpeed()
    }

    // MARK: Actions

    @objc private func modeChanged() {
        guard let id = selectedID else { return }
        let mode: RewriteMode = modeControl.selectedSegment == 0 ? .full : .summary
        store.update(id) { $0.selectedMode = mode }
        if mode == .summary { coordinator.rewrites.ensure(.summary, for: id) }
        refreshDetail(reason: .full)
    }

    @objc private func versionChanged() {
        guard let id = selectedID else { return }
        let version: TextVersion = versionControl.selectedSegment == 0 ? .speakable : .original
        store.update(id) { $0.selectedVersion = version }
        refreshDetail(reason: .full)
    }

    @objc private func retryRewrite() {
        guard let id = selectedID, let item = store.item(id) else { return }
        coordinator.rewrites.ensure(item.selectedMode, for: id)
    }

    @objc private func playTapped() {
        guard let id = selectedID else { return }
        if playback.currentItemID == id {
            playback.togglePlayPause()
        } else {
            playback.resume(id)   // a row paused partway continues from its word, like its card
        }
    }

    @objc private func skipTapped() { playback.skip() }
    @objc private func stopTapped() { playback.stop() }

    @objc private func speedChanged() {
        if let value = speedPopup.selectedItem?.representedObject as? Float { playback.rate = value }
    }

    @objc private func addPasted() {
        let text = pasteBox.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let item = store.enqueue(source: .paste, text: text)
        pasteBox.string = ""
        select(itemID: item.id)
    }

    // MARK: Layout helpers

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
