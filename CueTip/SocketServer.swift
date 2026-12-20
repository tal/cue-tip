import Foundation
import Darwin

struct InboundMessage: Decodable, Sendable {
    let version: Int
    let source: String
    /// "stop", "permission" or "question". Absent from older plugins, which only sent Stop.
    let hook: String?
    let sessionID: String?
    let projectDir: String?
    let transcriptPath: String?
    let text: String
    let createdAt: String?

    private enum CodingKeys: String, CodingKey {
        case version, source, hook
        case sessionID = "session_id"
        case projectDir = "project_dir"
        case transcriptPath = "transcript_path"
        case text
        case createdAt = "created_at"
    }
}

enum SocketReply: Sendable, Equatable { case queued, rejected(reason: String) }

@MainActor
protocol SocketServerDelegate: AnyObject {
    /// Called on main only for messages that passed size/version/source/text validation.
    func socketServer(_ server: SocketServer, didReceive message: InboundMessage) -> SocketReply
}

enum SocketServerStartResult: Equatable { case listening(URL), alreadyOwned(URL) }

private enum SocketServerError: LocalizedError {
    case pathTooLong
    case directory(Int32)
    case socket(Int32)
    case bind(Int32)
    case listen(Int32)

    var errorDescription: String? {
        switch self {
        case .pathTooLong: return "Socket path is too long"
        case .directory(let e): return "Could not create socket directory (errno \(e))"
        case .socket(let e): return "Could not create socket (errno \(e))"
        case .bind(let e): return "Could not bind socket (errno \(e))"
        case .listen(let e): return "Could not listen on socket (errno \(e))"
        }
    }
}

@MainActor
final class SocketServer {
    nonisolated static let maxMessageBytes = 1_048_576
    nonisolated private static let maxPathBytes = 104

    nonisolated static func defaultSocketURL() -> URL {
        let fm = FileManager.default
        if let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let url = base.appendingPathComponent("CueTip", isDirectory: true)
                .appendingPathComponent("cuetip.sock", isDirectory: false)
            if url.path.utf8.count < maxPathBytes { return url }
        }
        return URL(fileURLWithPath: "/tmp/cuetip-\(getuid())/cuetip.sock")
    }

    weak var delegate: SocketServerDelegate?
    let socketURL: URL

    private var listener: SocketListener?

    init(socketURL: URL = SocketServer.defaultSocketURL()) {
        self.socketURL = socketURL
    }

    @discardableResult
    func start() throws -> SocketServerStartResult {
        if listener != nil { return .listening(socketURL) }
        let path = socketURL.path
        guard path.utf8.count < Self.maxPathBytes else { throw SocketServerError.pathTooLong }

        let dir = socketURL.deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(
                atPath: dir, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            throw SocketServerError.directory(Int32(truncatingIfNeeded: (error as NSError).code))
        }

        var st = stat()
        if lstat(path, &st) == 0 {
            if SocketListener.canConnect(path: path) {
                return .alreadyOwned(socketURL)
            }
            unlink(path)
        }

        let created = try SocketListener.makeListening(path: path)
        let box = DelegateBox(server: self)
        created.onMessage = { message in box.deliver(message) }
        created.resume()
        listener = created
        return .listening(socketURL)
    }

    func stop() {
        guard let current = listener else { return }
        listener = nil
        current.shutdown()
    }

    fileprivate func deliver(_ message: InboundMessage) -> SocketReply {
        guard let delegate else { return .rejected(reason: "busy") }
        return delegate.socketServer(self, didReceive: message)
    }
}

/// Bridges a background connection thread to the main-actor server with a bounded wait.
private final class DelegateBox: @unchecked Sendable {
    private weak var server: SocketServer?
    init(server: SocketServer) { self.server = server }

    func deliver(_ message: InboundMessage) -> SocketReply {
        final class Slot: @unchecked Sendable {
            let lock = NSLock()
            var reply: SocketReply?
            var abandoned = false
        }
        let slot = Slot()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { [weak server] in
            slot.lock.lock()
            let skip = slot.abandoned
            slot.lock.unlock()
            // If the waiter gave up, do not enqueue: the client was told "busy".
            guard !skip, let server else { done.signal(); return }
            let reply = MainActor.assumeIsolated { server.deliver(message) }
            slot.lock.lock()
            slot.reply = reply
            slot.lock.unlock()
            done.signal()
        }
        if done.wait(timeout: .now() + 2) == .timedOut {
            slot.lock.lock()
            let got = slot.reply
            if got == nil { slot.abandoned = true }
            slot.lock.unlock()
            return got ?? .rejected(reason: "busy")
        }
        slot.lock.lock(); defer { slot.lock.unlock() }
        return slot.reply ?? .rejected(reason: "busy")
    }
}

/// All POSIX socket work. Not main-actor isolated; runs on private queues.
private final class SocketListener: @unchecked Sendable {
    private let path: String
    private let fd: Int32
    private let acceptQueue = DispatchQueue(label: "cuetip.socket.accept")
    private let connectionQueue = DispatchQueue(label: "cuetip.socket.connections", attributes: .concurrent)
    private var source: DispatchSourceRead?
    private let lock = NSLock()
    private var stopped = false
    private var activeConnections = 0
    private static let maxConnections = 32

    var onMessage: (@Sendable (InboundMessage) -> SocketReply)?

    private init(path: String, fd: Int32) {
        self.path = path
        self.fd = fd
    }

    // MARK: Setup

    static func makeAddress(_ path: String) -> (sockaddr_un, socklen_t)? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: capacity) { dst in
                for (i, b) in bytes.enumerated() { dst[i] = b }
                dst[bytes.count] = 0
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }

    static func canConnect(path: String) -> Bool {
        guard let made = makeAddress(path) else { return false }
        var addr = made.0
        let len = made.1
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, len) }
        }
        return rc == 0
    }

    static func makeListening(path: String) throws -> SocketListener {
        guard let made = makeAddress(path) else { throw SocketServerError.pathTooLong }
        var addr = made.0
        let len = made.1
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw SocketServerError.socket(errno) }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        let oldMask = umask(0o177)
        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, len) }
        }
        let bindErr = errno
        umask(oldMask)
        guard bindRC == 0 else {
            close(s)
            throw SocketServerError.bind(bindErr)
        }
        chmod(path, 0o600)
        guard listen(s, 8) == 0 else {
            let e = errno
            close(s)
            unlink(path)
            throw SocketServerError.listen(e)
        }
        _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
        return SocketListener(path: path, fd: s)
    }

    func resume() {
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        src.setEventHandler { [weak self] in self?.acceptPending() }
        let listenFD = fd
        src.setCancelHandler { close(listenFD) }
        source = src
        src.resume()
    }

    func shutdown() {
        lock.lock()
        if stopped { lock.unlock(); return }
        stopped = true
        lock.unlock()
        unlink(path)
        source?.cancel()
        source = nil
    }

    // MARK: Accepting

    private func acceptPending() {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { return }  // EAGAIN or closed
            lock.lock()
            let refuse = stopped || activeConnections >= Self.maxConnections
            if !refuse { activeConnections += 1 }
            lock.unlock()
            if refuse { close(client); continue }
            connectionQueue.async { [weak self] in
                guard let self else { close(client); return }
                self.handle(client)
                self.lock.lock()
                self.activeConnections -= 1
                self.lock.unlock()
            }
        }
    }

    // MARK: Connection

    private enum ReadOutcome { case line(Data), tooLarge }

    private func handle(_ client: Int32) {
        defer { close(client) }
        // Accepted sockets may inherit O_NONBLOCK; reads rely on SO_RCVTIMEO.
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
        var one: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let reply: SocketReply
        switch readLine(client) {
        case .tooLarge:
            reply = .rejected(reason: "payload too large")
        case .line(let data):
            reply = process(data)
        }
        write(reply, to: client)
    }

    private func readLine(_ client: Int32) -> ReadOutcome {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let cap = SocketServer.maxMessageBytes
        let deadline = DispatchTime.now() + 2
        while true {
            if DispatchTime.now() > deadline { break }
            let n = buffer.withUnsafeMutableBytes { recv(client, $0.baseAddress, $0.count, 0) }
            if n < 0 {
                if errno == EINTR { continue }
                break  // timeout or error: process what we have
            }
            if n == 0 { break }  // EOF
            if let nl = buffer[0..<n].firstIndex(of: 0x0A) {
                data.append(contentsOf: buffer[0..<nl])
                return data.count > cap ? .tooLarge : .line(data)
            }
            data.append(contentsOf: buffer[0..<n])
            if data.count > cap { return .tooLarge }
        }
        return data.count > cap ? .tooLarge : .line(data)
    }

    private func process(_ data: Data) -> SocketReply {
        guard let message = try? JSONDecoder().decode(InboundMessage.self, from: data) else {
            return .rejected(reason: "invalid json")
        }
        guard message.version == 1 else { return .rejected(reason: "unsupported version") }
        guard ItemSource(socketName: message.source) != nil else { return .rejected(reason: "unsupported source") }
        guard message.hook.map({ AgentHook(rawValue: $0) != nil }) ?? true else {
            return .rejected(reason: "unsupported hook")
        }
        guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .rejected(reason: "empty text")
        }
        guard let onMessage else { return .rejected(reason: "busy") }
        return onMessage(message)
    }

    private func write(_ reply: SocketReply, to client: Int32) {
        let object: [String: String]
        switch reply {
        case .queued: object = ["status": "queued"]
        case .rejected(let reason): object = ["status": "rejected", "reason": reason]
        }
        guard var out = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        out.append(0x0A)
        out.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = send(client, raw.baseAddress! + sent, raw.count - sent, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return  // EPIPE, timeout: tolerated
                }
                sent += n
            }
        }
    }
}

extension QueueStore: SocketServerDelegate {
    func socketServer(_ server: SocketServer, didReceive message: InboundMessage) -> SocketReply {
        guard let source = ItemSource(socketName: message.source) else { return .rejected(reason: "unsupported source") }
        enqueue(source: source,
                hook: message.hook.flatMap(AgentHook.init(rawValue:)) ?? .stop,
                text: message.text,
                sessionID: message.sessionID,
                projectDir: message.projectDir,
                createdAt: Self.parseCreatedAt(message.createdAt))
        return .queued
    }

    private static func parseCreatedAt(_ string: String?) -> Date {
        guard let string, !string.isEmpty else { return Date() }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: string) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string) ?? Date()
    }
}
