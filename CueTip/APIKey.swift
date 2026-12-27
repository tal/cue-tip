import SwiftUI

enum APIKey: String, CaseIterable {
    case inworld = "INWORLD_API_KEY"
    case cartesia = "CARTESIA_API_KEY"
    case elevenLabs = "ELEVENLABS_API_KEY"
    case gemini = "GEMINI_API_KEY"
    case anthropic = "ANTHROPIC_API_KEY"

    /// Where requests get the key from.
    enum Source { case saved, external, missing }

    var provider: String {
        switch self {
        case .inworld: return "Inworld"
        case .cartesia: return "Cartesia"
        case .elevenLabs: return "ElevenLabs"
        case .gemini: return "Gemini"
        case .anthropic: return "Anthropic"
        }
    }

    var label: String { "\(provider) API key" }

    private var defaultsKey: String { "apiKeys.\(rawValue)" }

    var savedValue: String? { UserDefaults.standard.string(forKey: defaultsKey) }

    /// Reads the `.env` files if no key is saved.
    var source: Source {
        if savedValue != nil { return .saved }
        return Credentials.external(named: rawValue, files: SpeechHelper.configFiles) == nil ? .missing : .external
    }

    func save(_ value: String) {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        } else {
            UserDefaults.standard.set(key, forKey: defaultsKey)
        }
    }
}

/// The keys as Settings shows them: where each one comes from, and what has been typed but not saved.
@MainActor
final class APIKeySettings: ObservableObject {
    @Published private(set) var sources: [APIKey: APIKey.Source] = [:]
    @Published var drafts: [APIKey: String] = [:]

    init() { reload() }

    /// Reads the keys again and drops unsaved edits.
    func reload() {
        for key in APIKey.allCases { read(key) }
    }

    func save(_ key: APIKey) {
        key.save(drafts[key] ?? "")
        read(key)
    }

    func source(of key: APIKey) -> APIKey.Source { sources[key] ?? .missing }

    private func read(_ key: APIKey) {
        sources[key] = key.source
        drafts[key] = key.savedValue ?? ""
    }
}

struct APIKeyRow: View {
    let key: APIKey
    /// Shown when there is no key.
    let missingText: String
    @ObservedObject var keys: APIKeySettings

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                SecureField(key.label, text: Binding(get: { draft }, set: { keys.drafts[key] = $0 }),
                            prompt: Text("Paste API key"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                    .onSubmit { keys.save(key) }
                // Emptying the field and saving removes the key, so the button says so.
                Button(draft.isEmpty && key.savedValue != nil ? "Remove" : "Save") { keys.save(key) }
                    .disabled(draft == key.savedValue ?? "")
            }
        } label: {
            Text("\(key.provider) API Key")
            Text(detail)
        }
    }

    private var draft: String { keys.drafts[key] ?? "" }

    private var detail: String {
        switch keys.source(of: key) {
        case .saved: return "Saved. Clear to remove."
        case .external: return "Found in your environment."
        case .missing: return missingText
        }
    }
}
