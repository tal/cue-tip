import SwiftUI

/// What the Software Update window shows, following the update's state.
struct UpdatePromptView: View {
    @ObservedObject var updates: UpdateController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                content
            }
        }
        .padding(20)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch updates.state {
            case .idle, .checking:
                Text("Checking for Updates…").font(.headline)
                ProgressView().controlSize(.small)
                buttons { Button("Cancel") { updates.remindLater() }.keyboardShortcut(.cancelAction) }

            case .upToDate:
                Text("You're up to date").font(.headline)
                Text(verbatim: "cue-tip \(updates.currentVersion?.display ?? "") is the latest version.")
                    .foregroundStyle(.secondary)
                buttons { Button("OK") { updates.remindLater() }.keyboardShortcut(.defaultAction) }

            case .available(let offer):
                available(release: offer.release, version: offer.version)

            case .downloading(_, let progress):
                Text("Downloading Update…").font(.headline)
                TransferMeter(progress: progress) { updates.cancelInstall() }
                Text(verbatim: progress.text).font(.callout).foregroundStyle(.secondary).monospacedDigit()

            case .verifying:
                Text("Verifying…").font(.headline)
                ProgressView().controlSize(.small)
                Text("Checking the download's checksum and Apple signature.").font(.callout).foregroundStyle(.secondary)

            case .installing:
                Text("Installing…").font(.headline)
                ProgressView().controlSize(.small)
                Text("cue-tip will quit and reopen.").font(.callout).foregroundStyle(.secondary)

            case .failed(let error, _):
                Text("The update didn't work").font(.headline)
                Text(verbatim: error.localizedDescription)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                buttons {
                    Button("Close") { updates.remindLater() }.keyboardShortcut(.cancelAction)
                    Button("Open Release Page") { updates.openReleasePage() }.keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    @ViewBuilder
    private func available(release: GitHubRelease, version: ReleaseVersion) -> some View {
        Text("A new version of cue-tip is available").font(.headline)
        Text(verbatim: "cue-tip \(version.display) is available. You have \(updates.currentVersion?.display ?? "an unknown version").")
            .fixedSize(horizontal: false, vertical: true)
        if let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            // Plain text on purpose: release notes are not rendered as Markdown or HTML, and links are not clickable.
            ScrollView {
                Text(verbatim: notes)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(height: 140)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
        }
        if case .manualOnly(let reason) = updates.eligibility {
            Text(reason.message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        buttons {
            Button("Skip This Version") { updates.skip() }
            Spacer()
            Button("Later") { updates.remindLater() }.keyboardShortcut(.cancelAction)
            switch updates.eligibility {
            case .selfInstall:
                Button("Install and Relaunch") { updates.install() }.keyboardShortcut(.defaultAction)
            case .manualOnly:
                Button("Download from GitHub") { updates.install() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            Spacer()
            content()
        }
        .padding(.top, 4)
    }
}
