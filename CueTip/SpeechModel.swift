import Foundation

/// The speech models offered in the model selector, in menu order. Raw values are saved in UserDefaults.
enum SpeechModel: String, CaseIterable, Sendable {
    case inworld
    case inworldFlash
    case cartesia
    case elevenLabs
    case gemini
    case geminiFlashLite
    case kokoro
    case siri
    case apple

    static let defaultsKey = "speechModel"
    static let defaultModel: SpeechModel = .inworld
    /// Speaks when the selected model cannot. It needs no key, network or download.
    static let fallback: SpeechModel = .apple

    var displayName: String {
        switch self {
        case .inworld: return "Inworld"
        case .inworldFlash: return "Inworld Flash"
        case .cartesia: return "Cartesia"
        case .elevenLabs: return "ElevenLabs"
        case .gemini: return "Gemini"
        case .geminiFlashLite: return "Gemini Flash-Lite"
        case .kokoro: return "Kokoro"
        case .siri: return "Siri"
        case .apple: return "System Voice"
        }
    }

    /// Where speech is made.
    enum Location: CaseIterable {
        case thisMac, cloud

        var title: String {
            switch self {
            case .thisMac: return "On This Mac"
            case .cloud: return "Cloud"
            }
        }
    }

    var location: Location {
        switch self {
        case .inworld, .inworldFlash, .cartesia, .elevenLabs, .gemini, .geminiFlashLite: return .cloud
        case .kokoro, .siri, .apple: return .thisMac
        }
    }

    /// The key the model's service needs.
    var apiKey: APIKey? {
        switch self {
        case .inworld, .inworldFlash: return .inworld
        case .cartesia: return .cartesia
        case .elevenLabs: return .elevenLabs
        case .gemini, .geminiFlashLite: return .gemini
        case .kokoro, .siri, .apple: return nil
        }
    }

    /// What sets the model apart, for Settings.
    var summary: String {
        switch self {
        case .inworld: return "Expressive voices that follow delivery cues."
        case .inworldFlash: return "Faster and cheaper. Doesn’t follow delivery cues."
        case .cartesia: return "Low-latency Sonic voices."
        case .elevenLabs: return "The voices in your ElevenLabs account."
        case .gemini: return "Google’s expressive voices."
        case .geminiFlashLite: return "Cheaper, with fewer languages."
        case .kokoro: return "Open-source voices. English only."
        case .siri: return "The voices Siri uses. More lifelike than the System Voice."
        case .apple: return "The standard macOS voices, such as Samantha."
        }
    }

    /// How the model's output can be influenced. Decides what rewrites and requests contain.
    /// ElevenLabs is `.none` because the helper uses eleven_multilingual_v2; audio tags need v3 or v4.
    var outputControl: OutputControl {
        switch self {
        case .inworld: return .steeringTags
        case .inworldFlash: return .soundTags
        case .cartesia: return .emotionPresets
        case .elevenLabs, .gemini, .geminiFlashLite, .kokoro, .siri, .apple: return .none
        }
    }

    @MainActor
    var engine: SpeechEngine {
        switch self {
        case .inworld: return InworldSpeech.shared
        case .inworldFlash: return InworldSpeech.flash
        case .cartesia: return CartesiaSpeech.shared
        case .elevenLabs: return ElevenLabsSpeech.shared
        case .gemini: return GeminiSpeech.shared
        case .geminiFlashLite: return GeminiSpeech.flashLite
        case .kokoro: return KokoroSpeech.shared
        case .siri: return SiriSpeech.shared
        case .apple: return AppleSpeech.shared
        }
    }

    static func saved() -> SpeechModel {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(SpeechModel.init(rawValue:)) ?? defaultModel
    }

    func save() { UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey) }

    // MARK: Voice

    /// Where this model's voice ID is saved. Inworld keeps the key it had when it was the only model.
    /// No dots: `@AppStorage` does not observe keys that contain them.
    var voiceDefaultsKey: String {
        switch self {
        case .inworld: return "voice"
        case .inworldFlash, .cartesia, .elevenLabs, .gemini, .geminiFlashLite, .kokoro, .siri, .apple:
            return "\(rawValue)Voice"
        }
    }

    /// Whether the saved voice was picked from the list or typed in Settings. Kept apart from the ID, so a listed
    /// voice that a later version stops offering falls back to the default instead of passing as a typed one.
    var voiceOriginDefaultsKey: String { "\(voiceDefaultsKey)Origin" }

    /// The saved voice, or the engine's default if none is saved or the saved one is no longer offered.
    /// A typed (custom) ID is kept for engines that take them.
    @MainActor
    var savedVoice: SpeechVoice {
        let defaults = UserDefaults.standard
        guard let id = defaults.string(forKey: voiceDefaultsKey) else { return engine.defaultVoice }
        if let listed = engine.voices.first(where: { $0.id == id }) { return listed }
        let origin = defaults.string(forKey: voiceOriginDefaultsKey).flatMap(VoiceOrigin.init(rawValue:))
        guard origin == .typed else { return engine.defaultVoice }
        return engine.customVoice(id: id) ?? engine.defaultVoice
    }

    @MainActor
    func saveVoice(id: String, in defaults: UserDefaults) {
        let origin: VoiceOrigin = engine.voices.contains { $0.id == id } ? .listed : .typed
        defaults.set(id, forKey: voiceDefaultsKey)
        defaults.set(origin.rawValue, forKey: voiceOriginDefaultsKey)
    }
}

/// A voice of one model. `id` is whatever the model's API calls the voice.
struct SpeechVoice: Hashable, Sendable {
    /// Where the voice pickers list it: directly, or one level down under "Other Voices".
    enum Placement: String, Sendable { case top, submenu }

    let model: SpeechModel
    let id: String
    /// The name in menus, such as on the floating bar. Can carry the variant and other notes.
    let displayName: String
    var placement = Placement.top
    /// The voice's own name, for the Name column of the Settings voice table.
    let name: String
    /// The accent or language it speaks, such as "Australian" or "French (Canada)". Empty when not known.
    let variant: String
    /// Nil when not known.
    let gender: VoiceGender?

    init(model: SpeechModel, id: String, displayName: String, placement: Placement = .top,
         name: String? = nil, variant: String = "", gender: VoiceGender? = nil) {
        self.model = model
        self.id = id
        self.displayName = displayName
        self.placement = placement
        self.name = name ?? displayName
        self.variant = variant
        self.gender = gender
    }

    /// The name without the description that can follow it, as in "Heart (American)", "Daniel, United Kingdom" or
    /// "George - Storyteller".
    private var spokenName: String {
        let end = ["(", ",", " - "].compactMap { displayName.range(of: $0)?.lowerBound }.min() ?? displayName.endIndex
        let name = displayName[..<end].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? displayName : name
    }

    var previewText: String { "Hi, I'm \(spokenName). This is how I sound." }

    /// The model's voices for a picker, plus this one if it was typed: a picker needs an item for its selection.
    @MainActor var pickerVoices: [SpeechVoice] {
        let voices = model.engine.voices
        return voices.contains(self) ? voices : voices + [self]
    }

    @MainActor func save() { model.saveVoice(id: id, in: .standard) }
}

/// Whether a saved voice was picked from the engine's list or typed in Settings (`SpeechEngine.customVoice(id:)`).
private enum VoiceOrigin: String { case listed, typed }

/// How a voice sounds, as its maker labels it. Neutral is a voice made to sound like neither, such as Siri's Quinn.
enum VoiceGender: String, Codable, Sendable {
    case female, male, neutral

    var title: String {
        switch self {
        case .female: return "Female"
        case .male: return "Male"
        case .neutral: return "Neutral"
        }
    }
}

/// How the Settings voice table names the accent or language of a voice, from its language code.
enum VoiceVariant {
    /// English voices by accent; other languages by name, with the region when there is one.
    static func describe(language code: String?) -> String {
        guard let code, !code.isEmpty else { return "" }
        let locale = Locale(identifier: code)
        let language = locale.language.languageCode?.identifier
        let region = locale.region?.identifier
        if language == "en" {
            if code.lowercased().contains("gbsct") { return "Scottish" }
            if let region, let accent = englishAccents[region] { return accent }
        }
        if language == "en" || language == nil, let region {
            return Locale.current.localizedString(forRegionCode: region) ?? region
        }
        return Locale.current.localizedString(forIdentifier: code) ?? code
    }

    /// Accent names for ElevenLabs' lower-case labels such as "american" or "british-essex".
    static func describe(label: String?) -> String {
        guard let label, !label.isEmpty else { return "" }
        return label.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
    }

    private static let englishAccents = [
        "US": "American", "GB": "British", "AU": "Australian", "ZA": "South African", "IE": "Irish", "IN": "Indian",
        "NZ": "New Zealand", "CA": "Canadian", "SG": "Singaporean", "NG": "Nigerian", "KE": "Kenyan", "PH": "Filipino",
        "JM": "Jamaican", "HK": "Hong Kong", "SC": "Scottish",
    ]
}
