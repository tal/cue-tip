import SwiftUI

/// The Siri voices on this Mac, and a menu of the ones in other languages, in the Speech pane of Settings. Voices in the
/// user's own language download from the voice table, where every download shows its progress.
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
                Menu("Other Languages") {
                    ForEach(otherLanguages) { offer in
                        // Apple offers only natural voices for download here.
                        Button("\(offer.name), \(offer.language) – Natural, \(offer.sizeText)") { siri.download(offer) }
                            .disabled(isDownloading(offer))
                    }
                }
                .fixedSize()
                .disabled(otherLanguages.isEmpty)
            }
        } label: {
            Text("Siri Voices")
            Text(detail)
        }
        .onAppear { siri.refresh() }
    }

    private var otherLanguages: [SiriSpeech.Offer] {
        let own = Locale.preferredLanguages.first?.prefix(2) ?? "en"
        return siri.offers.filter { !$0.id.hasPrefix(own) }
    }

    private func isDownloading(_ offer: SiriSpeech.Offer) -> Bool {
        if case .downloading = siri.downloads[offer.id] { return true }
        return false
    }

    private var detail: String {
        if case .unavailable(let reason) = siri.availability { return reason }
        let names = siri.installedNames
        let kinds = [("Natural", names.natural), ("Other", names.other)].filter { !$0.1.isEmpty }
        guard !kinds.isEmpty else { return "None on this Mac yet. Download one below." }
        return kinds.map { "\($0.0): \($0.1.formatted(.list(type: .and)))." }.joined(separator: " ")
    }
}
