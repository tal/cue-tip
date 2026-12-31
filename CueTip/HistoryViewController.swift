import AppKit

/// What the right-hand side of the history window shows.
enum HistoryPage: Equatable { case history, settings }

/// The history window: a sidebar with History and Settings, and the selected page on the right.
@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    private let history: HistoryViewController
    private unowned let coordinator: AppCoordinator

    var selectedItemID: UUID? { history.selectedItemID }

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        history = HistoryViewController(coordinator: coordinator)
        let window = KeyRecordingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "History"
        window.minSize = NSSize(width: 680, height: 460)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.setFrameAutosaveName("CueTip.History")
        super.init(window: window)

        let toolbar = NSToolbar(identifier: "CueTip.History")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.contentViewController = history
        window.recordKey = { [weak coordinator] event in coordinator?.hotkeys.record(event) ?? false }
        window.delegate = self
        if !window.setFrameUsingName("CueTip.History") { window.center() }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ page: HistoryPage?) {
        if let page { history.show(page) }
        window?.bringToFront()
    }

    func windowDidResignKey(_ notification: Notification) { coordinator.hotkeys.cancelRecording() }
    func windowWillClose(_ notification: Notification) { coordinator.hotkeys.cancelRecording() }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        nil   // both are system items
    }
}

private final class HistoryTableView: NSTableView {
    var onDeleteKey: (() -> Void)?
    var onReturnKey: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: onDeleteKey?()      // delete / forward delete
        case 36, 76: onReturnKey?()       // return / keypad enter
        default: super.keyDown(with: event)
        }
    }
}

/// The sidebar's navigation list. Only History is a row; Settings is the button at the bottom.
/// A view controller around a view built elsewhere, for split view items.
private final class ViewHost: NSViewController {
    private let hosted: NSView
    init(_ view: NSView) {
        hosted = view
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }
    override func loadView() { view = hosted }
}

/// Whether pasted text goes through the speakable rewrite. Remembered between launches.
enum PasteRewrite {
    static let defaultsKey = "history.pasteRewrite"
    static let defaultValue = RewriteChoice.rewrite
    static var saved: RewriteChoice {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(RewriteChoice.init(rawValue:)) ?? defaultValue
    }
    static func save(_ choice: RewriteChoice) { UserDefaults.standard.set(choice.rawValue, forKey: defaultsKey) }
}

@MainActor
final class HistoryViewController: NSSplitViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private enum SelectionHandling { case active, suppressed }

    private unowned let coordinator: AppCoordinator
    private var store: QueueStore { coordinator.store }
    private var playback: PlaybackController { coordinator.playback }

    private var rows: [QueueItem] = []
    private var selectedID: UUID?
    private var page: HistoryPage = .history
    private var selectionHandling: SelectionHandling = .active
    private var storeToken: ObservationToken?
    private var configObserver: NSObjectProtocol?

    // Sidebar
    private let navigation = NSTableView()
    private let unreadBadge = NSTextField(labelWithString: "")
    private let settingsButton = NSButton()

    // History page
    private let historyPage = NSView()
    private let table = HistoryTableView()
    private let pasteBox = NSTextView()
    private let rewriteCheckbox = NSButton(checkboxWithTitle: "Make speakable with Claude", target: nil, action: nil)
    private let countLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(wrappingLabelWithString: "Nothing here yet.\nFinished Claude Code and Codex turns, selections and pasted text appear here.")

    // Settings page
    private let settings: SettingsViewController

    private let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()
    private let shortFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    var selectedItemID: UUID? { page == .history ? selectedID : nil }

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        settings = coordinator.makeSettingsViewController()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: View

    override func viewDidLoad() {
        super.viewDidLoad()
        let sidebar = NSSplitViewItem(sidebarWithViewController: ViewHost(buildSidebar()))
        sidebar.minimumThickness = 180
        sidebar.maximumThickness = 280
        sidebar.canCollapse = true
        addSplitViewItem(sidebar)
        let content = ViewHost(buildContent())
        // On a split view controller, addChild would add a third pane; Settings belongs to the content side.
        content.addChild(settings)
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 480
        addSplitViewItem(contentItem)
        splitView.autosaveName = "CueTip.History.Split.v2"

        storeToken = store.addObserver { [weak self] change in self?.storeChanged(change) }
        rebuildRows()
        showPage()
    }

    private func buildSidebar() -> NSView {
        let sidebar = NSView()

        navigation.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Navigation")))
        navigation.headerView = nil
        navigation.style = .sourceList
        navigation.dataSource = self
        navigation.delegate = self
        navigation.setAccessibilityLabel("Sections")
        let navigationScroll = NSScrollView()
        navigationScroll.documentView = navigation
        navigationScroll.drawsBackground = false

        let footerLine = NSBox()
        footerLine.boxType = .separator
        settingsButton.title = "Settings"
        settingsButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settingsButton.imagePosition = .imageLeading
        settingsButton.bezelStyle = .recessed
        settingsButton.setButtonType(.pushOnPushOff)
        settingsButton.showsBorderOnlyWhileMouseInside = true
        settingsButton.target = self
        settingsButton.action = #selector(settingsClicked)
        settingsButton.toolTip = "Settings (⌘,)"

        for view in [navigationScroll, footerLine, settingsButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(view)
        }
        NSLayoutConstraint.activate([
            navigationScroll.topAnchor.constraint(equalTo: sidebar.topAnchor),
            navigationScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            navigationScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            navigationScroll.bottomAnchor.constraint(equalTo: footerLine.topAnchor),

            footerLine.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            footerLine.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            footerLine.bottomAnchor.constraint(equalTo: settingsButton.topAnchor, constant: -6),

            settingsButton.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            settingsButton.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -8)
        ])
        return sidebar
    }

    private func buildContent() -> NSView {
        let content = NSView()
        buildHistoryPage()
        for view in [historyPage, settings.view] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                view.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
                view.bottomAnchor.constraint(equalTo: content.bottomAnchor)
            ])
        }
        return content
    }

    private func buildHistoryPage() {
        pasteBox.isEditable = true
        pasteBox.isRichText = false
        pasteBox.font = .systemFont(ofSize: 13)
        pasteBox.textContainerInset = NSSize(width: 4, height: 4)
        pasteBox.autoresizingMask = [.width]
        pasteBox.isVerticallyResizable = true
        pasteBox.isHorizontallyResizable = false
        pasteBox.textContainer?.widthTracksTextView = true
        pasteBox.setAccessibilityLabel("Paste text to listen to")
        let pasteScroll = NSScrollView()
        pasteScroll.documentView = pasteBox
        pasteScroll.hasVerticalScroller = true
        pasteScroll.borderType = .bezelBorder
        pasteScroll.heightAnchor.constraint(equalToConstant: 80).isActive = true

        let pasteLabel = NSTextField(labelWithString: "Paste text to listen to")
        pasteLabel.textColor = .secondaryLabelColor
        rewriteCheckbox.target = self
        rewriteCheckbox.action = #selector(rewriteCheckboxChanged)
        showSavedPasteRewrite()
        configObserver = NotificationCenter.default.addObserver(forName: .configRead, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showSavedPasteRewrite() }
        }
        rewriteCheckbox.toolTip = "Rewrite the text into speakable prose with Claude Haiku before it is read. Off reads it with formatting removed."
        let addButton = NSButton(title: "Add", target: self, action: #selector(addPasted))
        addButton.bezelStyle = .rounded
        addButton.keyEquivalent = "\r"
        addButton.keyEquivalentModifierMask = .command
        addButton.toolTip = "Add (⌘↩)"
        let pasteRow = NSStackView(views: [rewriteCheckbox, NSView(), addButton])
        pasteRow.orientation = .horizontal
        pasteRow.spacing = 12

        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor

        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Item")))
        table.headerView = nil
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.onDeleteKey = { [weak self] in self?.removeSelected() }
        table.onReturnKey = { [weak self] in self?.playSelected() }
        table.setAccessibilityLabel("History")
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        let tableScroll = NSScrollView()
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.drawsBackground = false

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center

        let line = NSBox()
        line.boxType = .separator

        for view in [pasteLabel, pasteScroll, pasteRow, line, countLabel, tableScroll, emptyLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            historyPage.addSubview(view)
        }
        NSLayoutConstraint.activate([
            pasteLabel.topAnchor.constraint(equalTo: historyPage.topAnchor, constant: 14),
            pasteLabel.leadingAnchor.constraint(equalTo: pasteScroll.leadingAnchor),

            pasteScroll.topAnchor.constraint(equalTo: pasteLabel.bottomAnchor, constant: 6),
            pasteScroll.leadingAnchor.constraint(equalTo: historyPage.leadingAnchor, constant: 20),
            pasteScroll.trailingAnchor.constraint(equalTo: historyPage.trailingAnchor, constant: -20),

            pasteRow.topAnchor.constraint(equalTo: pasteScroll.bottomAnchor, constant: 8),
            pasteRow.leadingAnchor.constraint(equalTo: pasteScroll.leadingAnchor),
            pasteRow.trailingAnchor.constraint(equalTo: pasteScroll.trailingAnchor),

            line.topAnchor.constraint(equalTo: pasteRow.bottomAnchor, constant: 16),
            line.leadingAnchor.constraint(equalTo: historyPage.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: historyPage.trailingAnchor),

            countLabel.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 10),
            countLabel.leadingAnchor.constraint(equalTo: pasteScroll.leadingAnchor),

            tableScroll.topAnchor.constraint(equalTo: countLabel.bottomAnchor, constant: 2),
            tableScroll.leadingAnchor.constraint(equalTo: historyPage.leadingAnchor),
            tableScroll.trailingAnchor.constraint(equalTo: historyPage.trailingAnchor),
            tableScroll.bottomAnchor.constraint(equalTo: historyPage.bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: tableScroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableScroll.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380)
        ])
    }

    // MARK: Pages

    func show(_ newPage: HistoryPage) {
        page = newPage
        guard isViewLoaded else { return }
        showPage()
    }

    private func showPage() {
        // Hiding the settings view doesn't send it viewWillAppear/viewWillDisappear, so do their work here.
        switch page {
        case .history: coordinator.hotkeys.cancelRecording()
        case .settings: settings.pageWillShow()
        }
        historyPage.isHidden = page != .history
        settings.view.isHidden = page != .settings
        settingsButton.state = page == .settings ? .on : .off
        selectionHandling = .suppressed
        switch page {
        case .history: navigation.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        case .settings: navigation.deselectAll(nil)
        }
        selectionHandling = .active
        view.window?.title = page == .settings ? "Settings" : "History"
    }

    @objc private func settingsClicked() {
        show(page == .settings ? .history : .settings)
    }

    // MARK: Rows

    private func rebuildRows() {
        rows = store.newestFirst
        selectionHandling = .suppressed
        table.reloadData()
        if let selectedID, let index = rows.firstIndex(where: { $0.id == selectedID }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            selectedID = nil
            table.deselectAll(nil)
        }
        selectionHandling = .active
        let count = rows.count
        let unread = rows.filter { $0.readState == .unread }.count
        countLabel.stringValue = count == 0 ? "" : "\(count) \(count == 1 ? "item" : "items") · \(unread) unread"
        countLabel.isHidden = count == 0
        emptyLabel.isHidden = count != 0
        unreadBadge.stringValue = unread == 0 ? "" : "\(unread)"
    }

    private func select(itemID: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == itemID }) else { return }
        selectedID = itemID
        selectionHandling = .suppressed
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        selectionHandling = .active
        table.scrollRowToVisible(index)
    }

    private func storeChanged(_ change: QueueStore.Change) {
        guard isViewLoaded else { return }
        switch change {
        case .inserted, .updated:
            rebuildRows()
        case .removed(let id):
            let removedIndex = rows.firstIndex { $0.id == id }
            rebuildRows()
            // Keep a selection after Delete, so pressing it again removes the next row.
            if selectedID == nil, let removedIndex, !rows.isEmpty {
                select(itemID: rows[min(removedIndex, rows.count - 1)].id)
            }
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === navigation ? 1 : rows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        tableView === navigation ? 28 : 56
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        tableView === navigation ? navigationCell() : itemCell(rows[row])
    }

    private func navigationCell() -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .controlAccentColor
        let title = NSTextField(labelWithString: "History")
        unreadBadge.font = .systemFont(ofSize: 11)
        unreadBadge.textColor = .secondaryLabelColor
        unreadBadge.setAccessibilityLabel("unread")
        let stack = NSStackView(views: [icon, title, NSView(), unreadBadge])
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    private func itemCell(_ item: QueueItem) -> NSView {
        let read = item.readState == .read
        let glyph = NSImageView()
        glyph.contentTintColor = .controlAccentColor
        switch item.playState {
        case .unplayed:
            glyph.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Unread")
            glyph.symbolConfiguration = .init(pointSize: 7, weight: .regular)
        case .playing:
            glyph.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Playing")
        case .paused:
            glyph.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: "Paused partway")
            glyph.contentTintColor = .tertiaryLabelColor
        case .played:
            glyph.image = nil
        }
        glyph.widthAnchor.constraint(equalToConstant: 12).isActive = true

        let source = NSTextField(labelWithString: item.displayName)
        source.font = .systemFont(ofSize: 13, weight: .semibold)
        source.textColor = read ? .secondaryLabelColor : .labelColor
        source.lineBreakMode = .byTruncatingTail
        source.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let time = NSTextField(labelWithString: shortTime(item.createdAt))
        time.font = .systemFont(ofSize: 11)
        time.textColor = read ? .tertiaryLabelColor : .secondaryLabelColor
        time.setContentHuggingPriority(.required, for: .horizontal)
        var topViews: [NSView] = [glyph, source]
        if item.selectedMode == .summary { topViews.append(tag("summary", color: .secondaryLabelColor)) }
        if item.selectedVersion == .original { topViews.append(tag("original", color: .secondaryLabelColor)) }
        switch item.rewrites[item.selectedMode]?.state {
        case .pending where item.selectedVersion == .speakable: topViews.append(tag("rewriting…", color: .secondaryLabelColor))
        case .failed where item.selectedVersion == .speakable: topViews.append(tag("rewrite failed", color: .systemOrange))
        default: break
        }
        if item.fallbackMarker == .usedFallback { topViews.append(tag("fallback", color: .systemOrange)) }
        topViews.append(NSView())
        topViews.append(time)
        let top = NSStackView(views: topViews)
        top.spacing = 6

        let preview = NSTextField(wrappingLabelWithString: item.preview)
        preview.maximumNumberOfLines = 2
        preview.lineBreakMode = .byTruncatingTail
        preview.font = .systemFont(ofSize: 12)
        preview.textColor = read ? .tertiaryLabelColor : .secondaryLabelColor
        preview.cell?.truncatesLastVisibleLine = true

        let cell = NSTableCellView()
        let column = NSStackView(views: [top, preview])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 2
        column.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            column.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            column.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            top.widthAnchor.constraint(equalTo: column.widthAnchor),
            preview.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -18),
            preview.leadingAnchor.constraint(equalTo: column.leadingAnchor, constant: 18)
        ])
        cell.setAccessibilityLabel("\(item.displayName), \(shortTime(item.createdAt)), \(read ? "read" : "unread"). \(item.preview)")
        return cell
    }

    private func shortTime(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 24 * 60 * 60 {
            return relativeFormatter.localizedString(for: date, relativeTo: Date())
        }
        return shortFormatter.string(from: date)
    }

    private func tag(_ text: String, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.textColor = color
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard selectionHandling == .active else { return }
        if (notification.object as? NSTableView) === navigation {
            if navigation.selectedRow == 0 { show(.history) }
            return
        }
        // Moving the selection doesn't play; a click or Return does.
        let row = table.selectedRow
        selectedID = rows.indices.contains(row) ? rows[row].id : nil
    }

    /// A click on a row plays it in voices-in-my-head, from its place if it was paused partway. A click on the row
    /// that is already playing pauses it, and a second click resumes it. A click on the row that is still loading
    /// cancels it, so audio never starts after the user asked it to stop. The second click of a double-click is
    /// ignored, so a double-click acts like one click instead of pausing and resuming at once.
    @objc private func rowClicked() {
        guard (NSApp.currentEvent?.clickCount ?? 1) <= 1 else { return }
        let row = table.clickedRow
        guard rows.indices.contains(row) else { return }
        let id = rows[row].id
        select(itemID: id)
        guard playback.currentItemID == id else { playback.resume(id); return }
        if case .loading = playback.status { playback.stop(.keepAsPaused) } else { playback.togglePlayPause() }
    }

    private func playSelected() {
        guard let selectedID else { return }
        playback.resume(selectedID)
    }

    // MARK: Context menu

    private var menuItemID: UUID? {
        rows.indices.contains(table.clickedRow) ? rows[table.clickedRow].id : nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let id = menuItemID, let item = store.item(id) else { return }
        func add(_ title: String, _ action: Selector, state: NSControl.StateValue = .off, enabled: Bool = true) {
            let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
            menuItem.target = self
            menuItem.state = state
            menuItem.isEnabled = enabled
            menu.addItem(menuItem)
        }
        menu.autoenablesItems = false
        let isCurrent = playback.currentItemID == id
        add(isCurrent ? "Play / Pause" : "Play", #selector(playClicked))
        add("Play from Start", #selector(playFromStartClicked))
        menu.addItem(.separator())
        add("Full Rewrite", #selector(fullClicked), state: item.selectedMode == .full ? .on : .off)
        add("Summary", #selector(summaryClicked), state: item.selectedMode == .summary ? .on : .off)
        menu.addItem(.separator())
        add("Speakable Text", #selector(speakableClicked), state: item.selectedVersion == .speakable ? .on : .off)
        add("Original Text", #selector(originalClicked), state: item.selectedVersion == .original ? .on : .off)
        switch item.rewrites[item.selectedMode]?.state {
        case .failed: add("Retry Rewrite", #selector(rewriteClicked))
        case nil: add("Rewrite with Claude", #selector(rewriteClicked))
        case .pending, .ready: break
        }
        menu.addItem(.separator())
        add("Copy Text", #selector(copyClicked))
        add(item.readState == .read ? "Mark as Unread" : "Mark as Read", #selector(toggleReadClicked), enabled: item.playState != .playing)
        menu.addItem(.separator())
        add("Remove from History", #selector(removeClicked))
    }

    @objc private func playClicked() {
        guard let id = menuItemID else { return }
        if playback.currentItemID == id { playback.togglePlayPause() } else { playback.resume(id) }
    }

    @objc private func playFromStartClicked() {
        guard let id = menuItemID else { return }
        playback.play(id)
    }

    @objc private func fullClicked() { setMode(.full) }
    @objc private func summaryClicked() { setMode(.summary) }

    private func setMode(_ mode: RewriteMode) {
        guard let id = menuItemID else { return }
        store.update(id) { $0.selectedMode = mode }
        coordinator.rewrites.ensure(mode, for: id)
    }

    @objc private func speakableClicked() { setVersion(.speakable) }
    @objc private func originalClicked() { setVersion(.original) }

    private func setVersion(_ version: TextVersion) {
        guard let id = menuItemID else { return }
        store.update(id) { $0.selectedVersion = version }
    }

    @objc private func rewriteClicked() {
        guard let id = menuItemID, let item = store.item(id) else { return }
        coordinator.rewrites.ensure(item.selectedMode, for: id)
    }

    @objc private func copyClicked() {
        guard let id = menuItemID, let item = store.item(id) else { return }
        var text = item.original
        if item.selectedVersion == .speakable, let result = item.rewrites[item.selectedMode],
           result.state == .ready, let rewritten = result.text {
            text = rewritten
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func toggleReadClicked() {
        guard let id = menuItemID else { return }
        store.update(id) { item in
            switch item.readState {
            case .read:
                item.playState = .unplayed
                item.resumeOffset = nil
                item.resumeSpokenText = nil
            case .unread:
                if item.playState == .unplayed { item.playState = .played }
            }
        }
    }

    @objc private func removeClicked() {
        guard let id = menuItemID else { return }
        remove(id)
    }

    private func removeSelected() {
        if let selectedID { remove(selectedID) }
    }

    private func remove(_ id: UUID) {
        if playback.currentItemID == id { playback.stop() }
        store.remove(id)
    }

    // MARK: Paste

    private func showSavedPasteRewrite() {
        rewriteCheckbox.state = PasteRewrite.saved == .rewrite ? .on : .off
    }

    @objc private func rewriteCheckboxChanged() {
        PasteRewrite.save(rewriteCheckbox.state == .on ? .rewrite : .skip)
    }

    @objc private func addPasted() {
        let text = pasteBox.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let choice: RewriteChoice = rewriteCheckbox.state == .on ? .rewrite : .skip
        let item = store.enqueue(source: .paste, text: text, rewrite: choice)
        pasteBox.string = ""
        select(itemID: item.id)
    }
}
