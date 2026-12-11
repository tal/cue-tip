import AppKit

@MainActor final class GlassTuningPanel: NSObject, NSWindowDelegate {
    private enum Visibility { case hidden, shown }

    private struct Row {
        let parameter: GlassParameter
        let slider: NSSlider
        let valueLabel: NSTextField
    }

    private let store: GlassSettingsStore
    private let panel: NSPanel
    private var rows: [Row] = []
    /// Segment order matches `Self.lineWiperSegments`.
    private let lineWiperControl = NSSegmentedControl()
    private static let lineWiperSegments: [GlassFeature] = [.on, .off]
    private var visibility: Visibility = .hidden
    private var token: ObservationToken?

    init(store: GlassSettingsStore) {
        self.store = store
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 360),
                        styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        super.init()
        panel.title = "Glass tuning"
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        buildContent()
        // setFrameUsingName reports whether a saved frame was restored;
        // setFrameAutosaveName only reports whether the name was accepted.
        if !panel.setFrameUsingName("GlassTuningPanel") { centerOnMainScreen() }
        _ = panel.setFrameAutosaveName("GlassTuningPanel")
        refresh(store.settings)
        token = store.addObserver { [weak self] settings in self?.refresh(settings) }
    }

    func toggle() {
        switch visibility {
        case .shown: close()
        case .hidden: show()
        }
    }

    func show() {
        panel.orderFrontRegardless()
        visibility = .shown
    }

    func close() {
        panel.orderOut(nil)
        visibility = .hidden
    }

    func windowWillClose(_ notification: Notification) {
        visibility = .hidden
    }

    private func centerOnMainScreen() {
        guard let frame = NSScreen.main?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
    }

    private func buildContent() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false

        for parameter in GlassParameter.allCases {
            if parameter == GlassParameter.allCases.first(where: { $0.group == parameter.group }) {
                let header = NSTextField(labelWithString: parameter.group.title.uppercased())
                header.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
                header.textColor = .secondaryLabelColor
                stack.addArrangedSubview(header)
            }
            let title = NSTextField(labelWithString: parameter.title)
            title.widthAnchor.constraint(equalToConstant: 120).isActive = true
            let slider = NSSlider(value: Double(parameter.defaultValue),
                                  minValue: Double(parameter.range.lowerBound),
                                  maxValue: Double(parameter.range.upperBound),
                                  target: self, action: #selector(sliderChanged(_:)))
            slider.isContinuous = true
            slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
            let value = NSTextField(labelWithString: "")
            value.alignment = .right
            value.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            value.widthAnchor.constraint(equalToConstant: 44).isActive = true
            let row = NSStackView(views: [title, slider, value])
            row.orientation = .horizontal
            row.spacing = 8
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
            rows.append(Row(parameter: parameter, slider: slider, valueLabel: value))
        }

        let wiperTitle = NSTextField(labelWithString: "Line wiper")
        wiperTitle.widthAnchor.constraint(equalToConstant: 120).isActive = true
        lineWiperControl.segmentCount = Self.lineWiperSegments.count
        for (i, feature) in Self.lineWiperSegments.enumerated() {
            let label: String
            switch feature {
            case .on: label = "On"
            case .off: label = "Off"
            }
            lineWiperControl.setLabel(label, forSegment: i)
        }
        lineWiperControl.trackingMode = .selectOne
        lineWiperControl.target = self
        lineWiperControl.action = #selector(lineWiperChanged(_:))
        let wiperRow = NSStackView(views: [wiperTitle, lineWiperControl])
        wiperRow.orientation = .horizontal
        wiperRow.spacing = 8
        stack.addArrangedSubview(wiperRow)

        let reset = NSButton(title: "Reset", target: self, action: #selector(resetPressed))
        let copy = NSButton(title: "Copy values", target: self, action: #selector(copyPressed))
        let buttons = NSStackView(views: [reset, copy])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        stack.addArrangedSubview(buttons)

        let document = GlassTuningDocumentView()
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.widthAnchor.constraint(equalToConstant: 380),
        ])
        document.setFrameSize(document.fittingSize)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = document
        panel.contentView = scroll
        let maxHeight = min(600, (NSScreen.main?.visibleFrame.height ?? 660) - 60)
        panel.setContentSize(NSSize(width: document.frame.width, height: min(maxHeight, document.frame.height)))
    }

    private func refresh(_ settings: GlassSettings) {
        for row in rows {
            let value = settings[row.parameter]
            if Float(row.slider.doubleValue) != value { row.slider.doubleValue = Double(value) }
            row.valueLabel.stringValue = row.parameter.format(value)
        }
        if let index = Self.lineWiperSegments.firstIndex(of: settings.lineWiper),
           lineWiperControl.selectedSegment != index {
            lineWiperControl.selectedSegment = index
        }
    }

    @objc private func lineWiperChanged(_ sender: NSSegmentedControl) {
        guard Self.lineWiperSegments.indices.contains(sender.selectedSegment) else { return }
        store.update(lineWiper: Self.lineWiperSegments[sender.selectedSegment])
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        guard let row = rows.first(where: { $0.slider === sender }) else { return }
        store.update(row.parameter, to: Float(sender.doubleValue))
    }

    @objc private func resetPressed() {
        store.resetToDefaults()
    }

    @objc private func copyPressed() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(store.settings.swiftConstantsString(), forType: .string)
    }
}

private final class GlassTuningDocumentView: NSView {
    override var isFlipped: Bool { true }
}
