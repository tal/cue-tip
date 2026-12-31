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

    /// The name in secrets.toml, under `[api_keys]`.
    var configName: String {
        switch self {
        case .inworld: return "inworld"
        case .cartesia: return "cartesia"
        case .elevenLabs: return "eleven_labs"
        case .gemini: return "gemini"
        case .anthropic: return "anthropic"
        }
    }

    var savedValue: String? { APIKeyStore.value(of: self) }

    /// Reads the `.env` files if no key is saved.
    var source: Source {
        if savedValue != nil { return .saved }
        return Credentials.external(named: rawValue, files: SpeechHelper.configFiles) == nil ? .missing : .external
    }

    /// Saves the key to secrets.toml. An empty one removes it.
    func save(_ value: String) throws {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        try APIKeyStore.save(key.isEmpty ? nil : key, for: self)
    }
}

/// The keys as Settings shows them: where each one comes from, and what has been typed but not saved.
@MainActor
final class APIKeySettings: ObservableObject {
    @Published private(set) var sources: [APIKey: APIKey.Source] = [:]
    @Published var drafts: [APIKey: String] = [:]
    /// Why a key could not be saved.
    @Published private(set) var failures: [APIKey: String] = [:]

    init() { reload() }

    /// Reads the keys again and drops unsaved edits.
    func reload() {
        for key in APIKey.allCases { read(key) }
    }

    func save(_ key: APIKey) {
        do {
            try key.save(drafts[key] ?? "")
            read(key)
        } catch {
            failures[key] = error.localizedDescription
        }
    }

    func source(of key: APIKey) -> APIKey.Source { sources[key] ?? .missing }

    private func read(_ key: APIKey) {
        sources[key] = key.source
        drafts[key] = key.savedValue ?? ""
        failures[key] = nil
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
            if let failure = keys.failures[key] {
                Text(verbatim: failure).foregroundStyle(.orange)
            } else {
                Text(detail)
            }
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
