import SwiftUI

/// Settings → Updates: the running version, how often to check, and the state of any update.
struct UpdateSettingsView: View {
    @ObservedObject var updates: UpdateController

    var body: some View {
        Form {
            Section {
                LabeledContent("Version") {
                    Text(verbatim: updates.currentVersion?.display ?? "Unknown").textSelection(.enabled)
                }
                Picker(selection: $updates.schedule) {
                    ForEach(UpdateCheckSchedule.allCases, id: \.self) { schedule in
                        Text(schedule.displayName).tag(schedule)
                    }
                } label: {
                    Text("Check for Updates")
                    Text("Automatically checks GitHub shortly after launch and about once a day.")
                }
                LabeledContent {
                    HStack(spacing: 8) {
                        if case .checking = updates.state {
                            ProgressView().controlSize(.small)
                        }
                        Button("Check Now") { updates.check(kind: .manual) }
                            .disabled(updates.activity == .busy)
                    }
                } label: {
                    Text("Last Checked")
                    Text(verbatim: lastChecked)
                }
            } footer: {
                if let note = updates.installNote {
                    Text(verbatim: note).settingsFooter()
                }
            }

            Section {
                status
            } header: {
                Text("Status")
            } footer: {
                footer
            }
        }
        .formStyle(.grouped)
    }

    private var lastChecked: String {
        guard let date = updates.lastCheckDate else { return "Never" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder
    private var status: some View {
        switch updates.state {
        case .idle:
            Text("Not checked since cue-tip opened.").foregroundStyle(.secondary)
        case .checking:
            Text("Checking…").foregroundStyle(.secondary)
        case .upToDate:
            Text(verbatim: "cue-tip \(updates.currentVersion?.display ?? "") is the latest version.")
        case .available(let offer):
            LabeledContent {
                Button(updates.eligibility == .selfInstall ? "Install…" : "Details…") { updates.presentPrompt() }
            } label: {
                Text(verbatim: "cue-tip \(offer.version.display) is available")
            }
        case .downloading(_, let progress):
            LabeledContent {
                TransferMeter(progress: progress) { updates.cancelInstall() }
            } label: {
                Text("Downloading Update")
                Text(verbatim: progress.text)
            }
        case .verifying:
            Text("Verifying the download…")
        case .installing:
            Text("Installing… cue-tip will quit and reopen.")
        case .failed(let error, _):
            LabeledContent {
                Button("Open Release Page") { updates.openReleasePage() }
            } label: {
                Text(verbatim: error.localizedDescription).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch updates.eligibility {
        case .selfInstall:
            Text("Updates come from cue-tip's GitHub releases. Each is checked against cue-tip's Apple signature before it replaces this copy.")
                .settingsFooter()
        case .manualOnly(let reason):
            HStack {
                Text(reason.message).settingsFooter()
                Spacer()
                Button("Open Release Page") { updates.openReleasePage() }
            }
        }
    }
}
