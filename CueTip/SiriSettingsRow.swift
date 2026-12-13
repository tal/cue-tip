import SwiftUI

/// The Siri voices that can be downloaded, with their sizes, in the Speech pane of Settings.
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
                if case .downloading(_, let progress?) = siri.download {
                    TransferMeter(progress: progress, cancel: siri.cancelDownload)
                } else if case .downloading = siri.download {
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
        // Apple offers only natural voices for download here.
        Button("\(offer.name), \(offer.language) – Natural, \(offer.sizeText)") { siri.download(offer) }
    }

    private var detail: String {
        if case .unavailable(let reason) = siri.availability { return reason }
        switch siri.download {
        case .downloading(let offer, let progress?): return "\(offer.name): \(progress.text)"
        case .downloading(let offer, nil): return "macOS is downloading \(offer.name), \(offer.sizeText)."
        case .failed(let reason): return reason
        case .idle:
            let names = siri.installedNames
            let kinds = [("Natural", names.natural), ("Other", names.other)].filter { !$0.1.isEmpty }
            guard !kinds.isEmpty else { return "None on this Mac yet." }
            return kinds.map { "\($0.0): \($0.1.formatted(.list(type: .and)))." }.joined(separator: " ")
        }
    }
}
