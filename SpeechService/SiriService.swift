import AVFoundation
import Foundation

// MARK: - The private API
//
// Siri's voices are not offered by AVSpeechSynthesizer. Everything here talks to macOS's own speech daemon through
// private frameworks, and none of it is linked: each class and selector is looked up and its signature compared before
// the first call, so a macOS that changed them is reported as unavailable. Anything that slips through takes down this
// helper process and not the app, which then speaks with the Apple model.
// Checked on macOS 27.0 only.

@objc private protocol SiriSession {
    @objc(downloadedVoicesMatching:reply:) func downloadedVoices(matching: AnyObject?, reply: @escaping @Sendable (NSArray?) -> Void)
    @objc(getSynthesisVoiceMatching:reply:) func synthesisVoice(matching: AnyObject, reply: @escaping @Sendable (AnyObject?, NSError?) -> Void)
    @objc(queryWordTimingSupportWithVoice:reply:) func wordTimingSupport(voice: AnyObject, reply: @escaping @Sendable (Bool) -> Void)
    @objc(synthesizeWithRequest:didFinish:) func synthesize(_ request: AnyObject, didFinish: @escaping @Sendable (NSError?) -> Void)
    @objc(pingWithReply:) func ping(reply: @escaping @Sendable () -> Void)
}

@objc private protocol SiriVoiceObject {
    @objc var language: NSString? { get }
    @objc var name: NSString? { get }
    @objc var type: Int { get }
    @objc var footprint: Int { get }
    @objc var version: Int { get }
}

@objc private protocol SiriRequestObject {
    @objc(setDidGenerateAudio:) func setDidGenerateAudio(_ body: @escaping @Sendable (AnyObject?) -> Void)
    @objc(setDidGenerateWordTimings:) func setDidGenerateWordTimings(_ body: @escaping @Sendable (NSArray?) -> Void)
    @objc(setDisableCompactVoice:) func setDisableCompactVoice(_ value: Bool)
    @objc(setPrivacySensitive:) func setPrivacySensitive(_ value: Bool)
}

@objc private protocol SiriAudioObject {
    @objc var audioData: NSData? { get }
    @objc var packetDescriptions: NSData? { get }
    @objc var packetCount: Int { get }
    @objc var asbd: AudioStreamBasicDescription { get }
}

@objc private protocol SiriTimingObject {
    @objc var startTime: Double { get }
    @objc var textRange: NSRange { get }
}

/// The daemon's own interface, for the calls that name the client they act for.
@objc private protocol SiriDaemon {
    @objc(subscribedVoicesWithClientId:reply:) func subscribedVoices(client: NSString, reply: @escaping @Sendable (NSArray?) -> Void)
    @objc(subscribeWithVoices:clientId:accessoryId:reply:)
    func subscribe(voices: NSArray, client: NSString, accessory: NSString?, reply: @escaping @Sendable (NSError?) -> Void)
}

@objc private protocol SiriCatalog {
    @objc(allVoices:) func allVoices(_ refresh: Bool) -> NSArray?
}

@objc private protocol SiriCatalogEntry {
    @objc var voiceId: NSString? { get }
    @objc var name: NSString? { get }
    @objc var localizedName: NSString? { get }
    @objc var primaryLanguage: NSString? { get }
    @objc var assetSize: Int { get }
    @objc var canBeDownloaded: Bool { get }
    /// 1 male, 2 female, 0 neither (Apple's gender-neutral voice, Quinn). Seen on macOS 27; checked before use.
    @objc var gender: Int { get }
}

/// The statuses of the Siri ops (CueTip/SpeechHelper.swift has the sentences).
enum SiriStatus {
    static let unavailable = 520
    static let voiceMissing = 521
    static let noReply = 522
    static let failed = 523
}

/// A lock around state that the daemon's callbacks share.
final class Guarded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func access<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

/// Ends the helper when the daemon does not answer. The helper serves one request, so there is nothing else to save.
func withDeadline<Result>(_ seconds: TimeInterval, _ body: () async throws -> Result) async rethrows -> Result {
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
    timer.schedule(deadline: .now() + seconds)
    timer.setEventHandler { fail(SiriStatus.noReply, "the Siri speech service did not answer") }
    timer.resume()
    defer { timer.cancel() }
    return try await body()
}

struct SiriVoice {
    let language: String
    let name: String
    /// Apple's newest kind of voice, or an older one. Known only for voices that are on this Mac.
    let quality: VoiceOut.Quality
    /// The app's ID for the voice. The daemon knows voices by language and name, and the case of the name counts.
    var id: String { "\(language)/\(name)" }

    init(language: String, name: String, quality: VoiceOut.Quality = .standard) {
        self.language = language
        self.name = name
        self.quality = quality
    }

    init?(id: String) {
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        self.init(language: parts[0], name: parts[1])
    }

    func isSame(as other: SiriVoice) -> Bool { id.lowercased() == other.id.lowercased() }
}

/// What the daemon sent for one request, in order.
enum SiriPiece: Sendable {
    case audio(Data, packets: [AudioStreamPacketDescription], format: AudioStreamBasicDescription)
    case markers([(start: Double, range: NSRange)])
}

final class SiriService: @unchecked Sendable {
    static let clientID = "by.tal.cue-tip"
    private static let replyLimit: TimeInterval = 10
    /// The daemon takes one request at a time, whoever it is from, so a wait can be a queue. It is asked whether it is
    /// alive after this long, and again until `queueLimit`.
    private static let quietLimit: TimeInterval = 10
    private static let queueLimit: TimeInterval = 90

    private static let frameworks = "/System/Library/PrivateFrameworks/"
    private static let daemonName = "com.apple.sirittsd"
    private static let daemonProtocol = "SiriTTSService.DaemonProtocol"

    private let session: AnyObject
    private let voiceClass: NSObject.Type
    private let requestClass: NSObject.Type

    /// Every selector used, with its type encoding without the stack offsets.
    private static let expected: [(String, [(String, String)])] = [
        ("SiriTTSDaemonSession", [
            ("init", "@@:"),
            ("downloadedVoicesMatching:reply:", "v@:@@?"),
            ("getSynthesisVoiceMatching:reply:", "v@:@@?"),
            ("queryWordTimingSupportWithVoice:reply:", "v@:@@?"),
            ("synthesizeWithRequest:didFinish:", "v@:@@?"),
            ("pingWithReply:", "v@:@?"),
        ]),
        ("SiriTTSSynthesisVoice", [
            ("initWithLanguage:name:", "@@:@@"), ("language", "@@:"), ("name", "@@:"),
            ("type", "q@:"), ("footprint", "q@:"), ("version", "q@:"),
        ]),
        ("SiriTTSSynthesisRequest", [
            ("initWithText:voice:", "@@:@@"), ("setDidGenerateAudio:", "v@:@?"), ("setDidGenerateWordTimings:", "v@:@?"),
            ("setDisableCompactVoice:", "v@:B"), ("setPrivacySensitive:", "v@:B"),
        ]),
        ("SiriTTSAudioData", [
            ("audioData", "@@:"), ("packetDescriptions", "@@:"), ("packetCount", "q@:"),
            ("asbd", "{AudioStreamBasicDescription=dIIIIIIII}@:"),
        ]),
        ("SiriTTSWordTimingInfo", [("startTime", "d@:"), ("textRange", "{_NSRange=QQ}@:")]),
    ]

    private static let expectedCatalog: [(String, [(String, String)])] = [
        ("TTSAXResourceManager", [("allVoices:", "@@:B")]),
        ("TTSAXResource", [
            ("voiceId", "@@:"), ("name", "@@:"), ("localizedName", "@@:"), ("primaryLanguage", "@@:"),
            ("assetSize", "q@:"), ("canBeDownloaded", "B@:"),
        ]),
    ]

    init() throws {
        try Self.load("SiriTTSService", checking: Self.expected)
        guard let sessionClass = NSClassFromString("SiriTTSDaemonSession") as? NSObject.Type,
              let voiceClass = NSClassFromString("SiriTTSSynthesisVoice") as? NSObject.Type,
              let requestClass = NSClassFromString("SiriTTSSynthesisRequest") as? NSObject.Type else {
            throw HelperFailure(SiriStatus.unavailable, "classes")
        }
        session = sessionClass.init()
        self.voiceClass = voiceClass
        self.requestClass = requestClass
    }

    private static func load(_ framework: String, checking classes: [(String, [(String, String)])]) throws {
        guard dlopen("\(frameworks)\(framework).framework/\(framework)", RTLD_NOW) != nil else {
            throw HelperFailure(SiriStatus.unavailable, "no \(framework)")
        }
        for (className, methods) in classes {
            guard let type = NSClassFromString(className), type is NSObject.Type else {
                throw HelperFailure(SiriStatus.unavailable, "no \(className)")
            }
            for (selector, encoding) in methods {
                guard let method = class_getInstanceMethod(type, NSSelectorFromString(selector)),
                      let found = method_getTypeEncoding(method), plain(String(cString: found)) == encoding else {
                    throw HelperFailure(SiriStatus.unavailable, "\(className) \(selector)")
                }
            }
        }
    }

    /// A type encoding without stack offsets. Intel encodes BOOL as a char.
    private static func plain(_ encoding: String) -> String {
        let types = encoding.filter { !$0.isNumber }
        #if arch(x86_64)
        return types.hasPrefix("{") ? types : types.replacingOccurrences(of: "c", with: "B")
        #else
        return types
        #endif
    }

    private func daemonSession() -> SiriSession { unsafeBitCast(session, to: SiriSession.self) }

    /// The voice object for a name. Its plain `init` is not implemented and traps, so it is allocated by hand.
    private func object(for voice: SiriVoice) throws -> AnyObject {
        guard let made = Self.make(voiceClass, NSSelectorFromString("initWithLanguage:name:"),
                                   voice.language as NSString, voice.name as NSString) else {
            throw HelperFailure(SiriStatus.unavailable, "voice")
        }
        return made
    }

    /// `[[type alloc] selector: first : second]`.
    private static func make(_ type: NSObject.Type, _ selector: Selector, _ first: AnyObject, _ second: AnyObject) -> AnyObject? {
        guard let raw = class_createInstance(type, 0) as AnyObject?,
              let method = class_getInstanceMethod(type, selector) else { return nil }
        typealias Initialiser = @convention(c) (Unmanaged<AnyObject>, Selector, AnyObject, AnyObject) -> Unmanaged<AnyObject>?
        let call = unsafeBitCast(method_getImplementation(method), to: Initialiser.self)
        // An initialiser consumes the object it is sent to and returns one that the caller owns.
        return call(Unmanaged.passRetained(raw), selector, first, second)?.takeRetainedValue()
    }

    // MARK: Voices

    /// Entries that name a voice without its data being here, such as the predefined ones, have no version, and only
    /// the full-size voices are worth offering next to the Apple model, which has the compact ones.
    private static let premiumFootprint = 2
    /// The `type` that the daemon describes as "natural". Older voices are "neural" (4).
    private static let naturalType = 6

    func installedVoices() async throws -> [SiriVoice] {
        let listed: [SiriVoice] = await withDeadline(Self.replyLimit) {
            await withCheckedContinuation { continuation in
                daemonSession().downloadedVoices(matching: nil) { reply in
                    let voices = (reply as? [AnyObject] ?? []).compactMap { Self.voice(from: $0, .premium) }
                    continuation.resume(returning: voices)
                }
            }
        }
        var usable: [SiriVoice] = []
        for voice in listed {
            // A voice can be here in two kinds under one name. The daemon's pick is the one that will be heard.
            guard let used = try await resolved(voice), used.isSame(as: voice),
                  !usable.contains(where: voice.isSame) else { continue }
            usable.append(SiriVoice(language: voice.language, name: voice.name, quality: used.quality))
        }
        return usable
    }

    /// The voice the daemon would really use. It replaces one that is missing with another, without saying so.
    private func resolved(_ voice: SiriVoice) async throws -> SiriVoice? {
        let wanted = try object(for: voice)
        return await withDeadline(Self.replyLimit) {
            await withCheckedContinuation { continuation in
                daemonSession().synthesisVoice(matching: wanted) { found, _ in
                    continuation.resume(returning: found.flatMap { Self.voice(from: $0, .premium) })
                }
            }
        }
    }

    private enum VoiceFilter { case any, premium }

    private static func voice(from object: AnyObject, _ filter: VoiceFilter) -> SiriVoice? {
        guard let type = NSClassFromString("SiriTTSSynthesisVoice"), object.isKind(of: type) else { return nil }
        let voice = unsafeBitCast(object, to: SiriVoiceObject.self)
        if filter == .premium, voice.version <= 0 || voice.footprint != premiumFootprint { return nil }
        guard let language = voice.language as String?, let name = voice.name as String?, !name.isEmpty else { return nil }
        return SiriVoice(language: language, name: name, quality: voice.type == naturalType ? .natural : .standard)
    }

    func timesWords(_ voice: SiriVoice) async throws -> Bool {
        let object = try object(for: voice)
        return await withDeadline(Self.replyLimit) {
            await withCheckedContinuation { continuation in
                daemonSession().wordTimingSupport(voice: object) { continuation.resume(returning: $0) }
            }
        }
    }

    // MARK: Catalogue

    struct CatalogVoice {
        let voice: SiriVoice
        /// Apple's public name for it, such as "Voice 2".
        let label: String
        let size: Int
        let gender: VoiceOut.Gender?
    }

    /// The Siri voices Apple offers for download. Empty when the catalogue cannot be read; installed voices still work.
    func catalog() -> [CatalogVoice] {
        guard (try? Self.load("TextToSpeech", checking: Self.expectedCatalog)) != nil,
              let type = NSClassFromString("TTSAXResourceManager") as? NSObject.Type,
              let entryType = NSClassFromString("TTSAXResource"),
              type.responds(to: NSSelectorFromString("sharedInstance")),
              let manager = type.perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue() else { return [] }
        let all = unsafeBitCast(manager, to: SiriCatalog.self).allVoices(false) as? [AnyObject] ?? []
        return all.compactMap { object in
            guard object.isKind(of: entryType) else { return nil }
            let entry = unsafeBitCast(object, to: SiriCatalogEntry.self)
            guard (entry.voiceId as String?)?.hasPrefix("com.apple.siri.natural.") == true, entry.canBeDownloaded,
                  let name = entry.name as String?, let language = entry.primaryLanguage as String? else { return nil }
            return CatalogVoice(voice: SiriVoice(language: language, name: name),
                                label: entry.localizedName as String? ?? name, size: entry.assetSize,
                                gender: Self.gender(of: object, entry))
        }
    }

    /// Optional, so that a macOS without it still lists voices. The getter must return an integer.
    private static func gender(of object: AnyObject, _ entry: SiriCatalogEntry) -> VoiceOut.Gender? {
        let selector = NSSelectorFromString("gender")
        guard object.responds(to: selector), let type = object_getClass(object),
              let method = class_getInstanceMethod(type, selector), let encoding = method_getTypeEncoding(method),
              String(cString: encoding).hasPrefix("q") else { return nil }
        switch entry.gender {
        case 1: return .male
        case 2: return .female
        case 0: return .neutral
        default: return nil
        }
    }

    // MARK: Subscriptions
    //
    // A voice is downloaded, and kept, for as long as some client subscribes to it. Only cue-tip's own list is read or
    // written; a list replaces that client's previous one, so it is always read first.

    private func withDaemon<Result: Sendable>(
        _ body: (SiriDaemon, CheckedContinuation<Result, Error>) -> Void
    ) async throws -> Result {
        guard let proto = objc_getProtocol(Self.daemonProtocol),
              Self.matches(proto, "subscribedVoicesWithClientId:reply:", "v@:@@?"),
              Self.matches(proto, "subscribeWithVoices:clientId:accessoryId:reply:", "v@:@@@@?"),
              let voiceType = NSClassFromString("SiriTTSSynthesisVoice") else {
            throw HelperFailure(SiriStatus.unavailable, "daemon protocol")
        }
        let interface = NSXPCInterface(with: proto)
        let classes = NSMutableSet(array: [NSArray.self, NSString.self, NSNumber.self, voiceType])
        if let subscription = NSClassFromString("SiriTTSVoiceSubscription") { classes.add(subscription) }
        guard let allowed = classes as? Set<AnyHashable> else { throw HelperFailure(SiriStatus.unavailable, "types") }
        interface.setClasses(allowed, for: NSSelectorFromString("subscribedVoicesWithClientId:reply:"), argumentIndex: 0, ofReply: true)
        interface.setClasses(allowed, for: NSSelectorFromString("subscribeWithVoices:clientId:accessoryId:reply:"), argumentIndex: 0, ofReply: false)
        let connection = NSXPCConnection(machServiceName: Self.daemonName)
        connection.remoteObjectInterface = interface
        connection.resume()
        defer { connection.invalidate() }
        return try await withDeadline(Self.replyLimit) {
            try await withCheckedThrowingContinuation { continuation in
                let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                    continuation.resume(throwing: HelperFailure(SiriStatus.failed, "daemon connection"))
                }
                body(unsafeBitCast(proxy as AnyObject, to: SiriDaemon.self), continuation)
            }
        }
    }

    private static func matches(_ proto: Protocol, _ selector: String, _ encoding: String) -> Bool {
        let description = protocol_getMethodDescription(proto, NSSelectorFromString(selector), true, true)
        return description.types.map { plain(String(cString: $0)) } == encoding
    }

    func requestedVoices() async throws -> [SiriVoice] {
        try await withDaemon { daemon, continuation in
            daemon.subscribedVoices(client: Self.clientID as NSString) { reply in
                guard let reply = reply as? [AnyObject] else {
                    return continuation.resume(throwing: HelperFailure(SiriStatus.failed, "no subscription list"))
                }
                let voices = reply.compactMap(Self.subscribedVoice)
                // Writing back a list that was not fully understood would drop voices.
                guard voices.count == reply.count else {
                    return continuation.resume(throwing: HelperFailure(SiriStatus.unavailable, "subscription list"))
                }
                continuation.resume(returning: voices)
            }
        }
    }

    /// The list holds voices, or subscriptions that hold a voice.
    private static func subscribedVoice(_ object: AnyObject) -> SiriVoice? {
        if let voice = voice(from: object, .any) { return voice }
        let getter = NSSelectorFromString("voice")
        guard object.responds(to: getter), let inner = object.perform(getter)?.takeUnretainedValue() else { return nil }
        return voice(from: inner, .any)
    }

    private func setRequested(_ voices: [SiriVoice]) async throws {
        let objects = try voices.map(object(for:)) as NSArray
        let _: Bool = try await withDaemon { daemon, continuation in
            daemon.subscribe(voices: objects, client: Self.clientID as NSString, accessory: nil) { error in
                if let error {
                    continuation.resume(throwing: HelperFailure(SiriStatus.failed, "\(error.domain) \(error.code)"))
                } else {
                    continuation.resume(returning: true)
                }
            }
        }
    }

    func request(_ voice: SiriVoice) async throws {
        let current = try await requestedVoices()
        guard !current.contains(where: voice.isSame) else { return }
        try await setRequested(current + [voice])
    }

    /// Takes back a request for a voice that has not arrived. One that is installed stays, whoever asked for it.
    func withdraw(_ voice: SiriVoice) async throws {
        if try await installedVoices().contains(where: voice.isSame) { return }
        let current = try await requestedVoices()
        let remaining = current.filter { !voice.isSame(as: $0) }
        if remaining.count < current.count { try await setRequested(remaining) }
    }

    // MARK: Speaking

    /// The audio and word times of one sentence, as they arrive. The daemon drops the request when this process ends.
    func synthesize(_ text: String, voice: SiriVoice) throws -> AsyncThrowingStream<SiriPiece, Error> {
        guard let request = Self.make(requestClass, NSSelectorFromString("initWithText:voice:"),
                                      text as NSString, try object(for: voice)) else {
            throw HelperFailure(SiriStatus.unavailable, "request")
        }
        let body = unsafeBitCast(request, to: SiriRequestObject.self)
        // Without this a voice that is missing is replaced by a low-quality one.
        body.setDisableCompactVoice(true)
        body.setPrivacySensitive(true)

        return AsyncThrowingStream { continuation in
            let lastSign = Guarded(Date())
            let progress = Guarded(Date())
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [self] in
                let quiet = -progress.access { $0.timeIntervalSinceNow }
                guard quiet > Self.quietLimit else { return }
                let unanswered = -lastSign.access { $0.timeIntervalSinceNow }
                if quiet > Self.queueLimit || unanswered > Self.quietLimit + 5 {
                    fail(SiriStatus.noReply, "the Siri speech service stopped answering")
                }
                daemonSession().ping { lastSign.access { $0 = Date() } }
            }
            timer.resume()
            let noteProgress: @Sendable () -> Void = {
                progress.access { $0 = Date() }
                lastSign.access { $0 = Date() }
            }
            body.setDidGenerateAudio { object in
                noteProgress()
                guard let object, let type = NSClassFromString("SiriTTSAudioData"), object.isKind(of: type) else { return }
                let audio = unsafeBitCast(object, to: SiriAudioObject.self)
                guard let data = audio.audioData as Data?, !data.isEmpty else { return }
                continuation.yield(.audio(data, packets: Self.packets(audio), format: audio.asbd))
            }
            body.setDidGenerateWordTimings { reply in
                noteProgress()
                guard let type = NSClassFromString("SiriTTSWordTimingInfo") else { return }
                let markers = (reply as? [AnyObject] ?? []).filter { $0.isKind(of: type) }.map { object in
                    let timing = unsafeBitCast(object, to: SiriTimingObject.self)
                    return (start: timing.startTime, range: timing.textRange)
                }
                continuation.yield(.markers(markers))
            }
            daemonSession().synthesize(request) { error in
                timer.cancel()
                if let error {
                    // 100: no suitable voice.
                    let status = error.domain == "TTSError" && error.code == 100 ? SiriStatus.voiceMissing : SiriStatus.failed
                    continuation.finish(throwing: HelperFailure(status, "\(error.domain) \(error.code)"))
                } else {
                    continuation.finish()
                }
            }
        }
    }

    private static func packets(_ audio: SiriAudioObject) -> [AudioStreamPacketDescription] {
        guard let data = audio.packetDescriptions as Data?, audio.packetCount > 0 else { return [] }
        let stride = MemoryLayout<AudioStreamPacketDescription>.stride
        return data.withUnsafeBytes { raw in
            (0..<min(audio.packetCount, raw.count / stride)).map {
                raw.loadUnaligned(fromByteOffset: $0 * stride, as: AudioStreamPacketDescription.self)
            }
        }
    }
}
