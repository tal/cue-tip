import SwiftUI

/// The Kokoro model's download state and controls, in the Speech pane of Settings.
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
                TransferMeter(progress: progress, cancel: store.cancelDownload)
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
        case .downloading(let progress): return progress.text
        case .notDownloaded: return "One download of \(KokoroModelStore.downloadSize), for all voices."
        case .ready: return "All voices are on this Mac."
        }
    }
}
