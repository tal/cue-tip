import SwiftUI

/// The Kokoro model's download state and controls, in the Playback pane of Settings.
struct KokoroSettingsRow: View {
    @ObservedObject var store: KokoroModelStore

    var body: some View {
        LabeledContent {
            switch store.state {
            case .unsupported:
                Text("Unavailable").foregroundStyle(.secondary)
            case .notDownloaded:
                Button("Download") { store.download() }
            case .downloading(let progress):
                HStack(spacing: 8) {
                    ProgressView(value: progress).frame(width: 100)
                    Button("Cancel") { store.cancelDownload() }
                }
            case .ready:
                Text("Downloaded").foregroundStyle(.secondary)
            case .failed:
                Button("Try Again") { store.download() }
            }
        } label: {
            Text("Kokoro Model")
            Text(detail)
        }
    }

    private var detail: String {
        switch store.state {
        case .unsupported(let reason), .failed(let reason): return reason
        case .notDownloaded, .downloading: return "Speaks on this Mac without a key. \(KokoroModelStore.downloadSize) download."
        case .ready: return "Speaks on this Mac, without a key or a connection."
        }
    }
}
