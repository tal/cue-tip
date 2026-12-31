import Foundation

/// Every setting in config.toml, in the order a new file lists them. Window positions, caches, the project palette and
/// what the updater remembers belong to this Mac and stay in `UserDefaults` only.
@MainActor
enum AppConfig {
    static func sync(defaults: UserDefaults = .standard) -> ConfigSync {
        ConfigSync(settings: settings, file: .settings, defaults: defaults, crossCheck: HotkeyConfig.crossCheck)
    }

    static let settings: [ConfigSetting] = {
        var all: [ConfigSetting] = [
            .choice(["speech", "model"], key: SpeechModel.defaultsKey, SpeechModel.allCases, default: SpeechModel.defaultModel),
        ]
        all += SpeechModel.allCases.map(voice)
        all += [
            .number(["playback", "speed"], key: PlaybackController.rateDefaultsKey,
                    in: PlaybackController.minRate...PlaybackController.maxRate, default: 1, snap: PlaybackController.normalize(rate:)),
            .choice(["playback", "auto_advance"], key: AutoAdvance.defaultsKey, AutoAdvance.allCases, default: AutoAdvance.defaultValue),
            .choice(["reading_pane", "collapse_after"], key: PaneCollapse.defaultsKey, PaneCollapse.allCases, default: PaneCollapse.defaultValue),
            .choice(["cards", "linger"], key: CardLinger.defaultsKey, CardLinger.allCases, default: CardLinger.defaultValue),
            .choice(["media", "keys"], key: MediaKeyControl.defaultsKey, MediaKeyControl.allCases, default: MediaKeyControl.defaultValue),
            .choice(["media", "pause_other"], key: PauseOtherMedia.defaultsKey, PauseOtherMedia.allCases, default: PauseOtherMedia.defaultValue),
            .choice(["media", "resume_delay"], key: ResumeOtherMediaDelay.defaultsKey, ResumeOtherMediaDelay.allCases,
                    default: ResumeOtherMediaDelay.defaultValue),
            .choice(["history", "paste"], key: PasteRewrite.defaultsKey, [RewriteChoice.rewrite, .skip], default: PasteRewrite.defaultValue),
            .choice(["updates", "check"], key: UpdateCheckSchedule.defaultsKey, UpdateCheckSchedule.allCases,
                    default: UpdateCheckSchedule.defaultValue),
        ]
        all += HotkeyAction.allCases.map(HotkeyConfig.setting)
        all += [
            color(["glass", "highlight"], key: GlassSettings.highlightDefaultsKey, default: GlassSettings.defaults.highlight),
            .choice(["glass", "line_wiper"], key: GlassSettings.lineWiperDefaultsKey, [GlassFeature.on, .off],
                    default: GlassSettings.defaults.lineWiper),
        ]
        all += GlassParameter.allCases.map {
            .number(["glass", ConfigSetting.snakeCase($0.propertyName)], key: $0.defaultsKey, in: $0.range, default: $0.defaultValue)
        }
        all += CardKind.allCases.map {
            color(["glass", "drop_colors", $0.configName], key: GlassSettings.dropColorDefaultsKey($0), default: $0.defaultColor)
        }
        return all
    }()

    /// Left out of the file until a voice is picked, so the model's default can change.
    private static func voice(of model: SpeechModel) -> ConfigSetting {
        ConfigSetting(
            path: ["speech", "voices", ConfigSetting.snakeCase(model.rawValue)],
            decode: { value in
                guard case .string(let id) = value, !id.isEmpty else { throw ConfigValueError(message: "must be a voice ID in quotes") }
                return value
            },
            load: { $0.string(forKey: model.voiceDefaultsKey).map(TOMLValue.string) },
            store: { value, defaults in
                guard value != defaults.string(forKey: model.voiceDefaultsKey).map(TOMLValue.string) else { return }
                guard case .string(let id) = value else {
                    defaults.removeObject(forKey: model.voiceDefaultsKey)
                    defaults.removeObject(forKey: model.voiceOriginDefaultsKey)
                    return
                }
                model.saveVoice(id: id, in: defaults)
            })
    }

    private static func color(_ path: [String], key: String, default fallback: HighlightColor) -> ConfigSetting {
        let presets = HighlightColor.Preset.allCases.map(\.rawValue)
        return ConfigSetting(
            path: path, note: (presets + ["#rrggbb"]).joined(separator: ", "),
            decode: { value in
                guard case .string(let text) = value, let color = HighlightColor(savedValue: text) else {
                    throw ConfigValueError(message: "must be \"#rrggbb\" or one of \(presets.map { "\"\($0)\"" }.joined(separator: ", "))")
                }
                return .string(color.savedValue)
            },
            load: { .string(($0.string(forKey: key).flatMap(HighlightColor.init(savedValue:)) ?? fallback).savedValue) },
            store: { value, defaults in
                ConfigSetting.set(value?.string, key, defaults)
            })
    }
}

private extension CardKind {
    /// Not the raw value, which keeps an older name.
    var configName: String {
        switch self {
        case .agentResponse: return "response"
        case .agentPermission: return "permission"
        case .agentQuestion: return "question"
        case .selection: return "selection"
        case .clipboard: return "clipboard"
        case .paste: return "paste"
        case .script: return "script"
        }
    }
}
