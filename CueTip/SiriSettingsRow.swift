import SwiftUI

/// The Siri voices that can be downloaded, with their sizes, in the Playback pane of Settings.
struct SiriSettingsRow: View {
    @ObservedObject var siri: SiriSpeech

    var body: some View {
        LabeledContent {
            switch siri.availability {
            case .checking:
                ProgressView().controlSize(.small)
            case .unavailable:
                Button("Try Again") { siri.refresh() }
            case .available:
                if case .downloading = siri.download {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { siri.cancelDownload() }
                    }
                } else {
                    Menu("Download") { offers }.fixedSize().disabled(siri.offers.isEmpty)
                }
            }
        } label: {
            Text("Siri Voices")
            Text(detail)
        }
        .onAppear { siri.refresh() }
    }

    /// The user's own language first, the others one level down.
    @ViewBuilder private var offers: some View {
        let own = Locale.preferredLanguages.first?.prefix(2) ?? "en"
        ForEach(siri.offers.filter { $0.id.hasPrefix(own) }, content: button)
        Menu("Other Languages") {
            ForEach(siri.offers.filter { !$0.id.hasPrefix(own) }, content: button)
        }
    }

    private func button(_ offer: SiriSpeech.Offer) -> some View {
        Button("\(offer.name), \(offer.language) – \(offer.sizeText)") { siri.download(offer) }
    }

    private var detail: String {
        if case .unavailable(let reason) = siri.availability { return reason }
        switch siri.download {
        case .downloading(let offer): return "macOS is downloading \(offer.name), \(offer.sizeText)."
        case .failed(let reason): return reason
        case .idle:
            let count = siri.voices.filter { !$0.id.isEmpty }.count
            return count == 0 ? "None on this Mac yet." : "\(count) on this Mac, shared with Siri."
        }
    }
}
