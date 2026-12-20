import Foundation
import LingerCore
import Network

/// Serves the phone app and its live connection, on this Mac only: Tailscale brings the phone here, over its own secure address.
/// Everything here happens on `queue`. What a phone says goes to the main thread, to `onMessage`.
final class PhoneServer: @unchecked Sendable {
    /// Where Tailscale sends the phone.
    static let port: UInt16 = 47319

    let queue = DispatchQueue(label: "linger.phone")
    private let files: URL
    /// The files of the phone app, by the path they are asked for. Nothing else is ever read from disk.
    private let served: [String: URL]
    private var listener: NWListener?
    private let lock = NSLock()
    private var allowedHost: String?
    /// Every connection that is open, so that none outlasts the server.
    private var exchanges: [ObjectIdentifier: Exchange] = [:]
    private var isStopped = false
    /// More at once are turned away: the phone needs two or three.
    static let mostConnections = 16
    /// A connection that hasn't become a live one is closed after this long without a word.
    nonisolated(unsafe) static var quietest: TimeInterval = 15

    let onLink: @MainActor @Sendable (PhoneLink) -> Void
    let onMessage: @MainActor @Sendable (PhoneLink, FromPhone) -> Void
    let onClose: @MainActor @Sendable (PhoneLink) -> Void

    init(files: URL, onLink: @escaping @MainActor @Sendable (PhoneLink) -> Void, onMessage: @escaping @MainActor @Sendable (PhoneLink, FromPhone) -> Void, onClose: @escaping @MainActor @Sendable (PhoneLink) -> Void) {
        self.files = files; self.onLink = onLink; self.onMessage = onMessage; self.onClose = onClose
        var served: [String: URL] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: files.path)) ?? [] where !name.hasPrefix(".") && Self.type(of: name) != nil {
            served["/" + name] = files.appendingPathComponent(name)
        }
        served["/"] = served["/index.html"]
        self.served = served
    }

    /// The name the phone uses for this Mac, such as linger.tail1234.ts.net. Until it is known, nobody gets in.
    var host: String? {
        get { lock.withLock { allowedHost } }
        set { lock.withLock { allowedHost = newValue?.lowercased() } }
    }

    /// Listens on this Mac only. Port 0 takes any free one. Gives the port it got.
    func start(port: UInt16) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            let exchange = Exchange(connection, server: self)
            let isWelcome = lock.withLock { () -> Bool in
                guard !isStopped, exchanges.count < Self.mostConnections else { return false }
                exchanges[ObjectIdentifier(exchange)] = exchange
                return true
            }
            guard isWelcome else { connection.cancel(); return }
            exchange.start()
        }
        self.listener = listener
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<UInt16, any Error>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { done.resume(returning: listener.port?.rawValue ?? port) }
                case .failed(let error): once.run { done.resume(throwing: error) }
                case .cancelled: once.run { done.resume(throwing: CocoaError(.userCancelled)) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Nothing that came through this server goes on: connections that aren't live yet end now, live ones are closed.
    func stop() {
        listener?.cancel(); listener = nil
        let all = lock.withLock { () -> [Exchange] in isStopped = true; defer { exchanges = [:] }; return Array(exchanges.values) }
        for exchange in all { exchange.end() }
    }

    fileprivate func ended(_ exchange: Exchange) { lock.withLock { exchanges[ObjectIdentifier(exchange)] = nil } }

    /// Numbers for links, never the same twice in this process, whichever server gives them.
    private static let ids = NSLock()
    nonisolated(unsafe) private static var lastID = 0
    fileprivate static func newID() -> Int { ids.withLock { lastID += 1; return lastID } }

    fileprivate func isAllowed(host: String) -> Bool {
        let name = String(host.lowercased().split(separator: ":").first ?? "")
        guard let allowed = self.host else { return false }
        return name == allowed
    }

    fileprivate func file(_ path: String) -> (data: Data, type: String)? {
        guard let url = served[path], let data = try? Data(contentsOf: url), let type = Self.type(of: url.lastPathComponent) else { return nil }
        return (data, type)
    }

    static func type(of name: String) -> String? {
        switch (name as NSString).pathExtension {
        case "html": "text/html; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "webmanifest": "application/manifest+json"
        case "png": "image/png"
        case "svg": "image/svg+xml"
        default: nil
        }
    }

    /// The page may only use what comes from here, and only show itself. Its live connection is named outright, since not every Safari counts it as "self".
    static func rules(host: String) -> [String: String] {
        let name = String(host.lowercased().split(separator: ":").first ?? "")
        let live = name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" } && !name.isEmpty ? " wss://\(name)" : ""
        return [
            "Content-Security-Policy": "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'\(live); font-src 'self'; manifest-src 'self'; worker-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
            "X-Content-Type-Options": "nosniff",
            "Referrer-Policy": "no-referrer",
            "Cache-Control": "no-cache",
        ]
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var done = false
    func run(_ body: () -> Void) { let first = lock.withLock { defer { done = true }; return !done }; if first { body() } }
}

/// One connection from the phone, by way of Tailscale: requests for the app's files, or the live connection.
private final class Exchange: @unchecked Sendable {
    let connection: NWConnection
    let server: PhoneServer
    private var buffer: [UInt8] = []
    /// Only touched on the server's queue.
    private var link: PhoneLink?
    private var lastHeard = Date()
    private var quiet: DispatchSourceTimer?

    init(_ connection: NWConnection, server: PhoneServer) { self.connection = connection; self.server = server }

    func start() {
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .failed, .cancelled: link?.ended(); quiet?.cancel(); server.ended(self)
            default: break
            }
        }
        connection.start(queue: server.queue)
        // Someone who only holds a connection open, or sends half a request, is shown the door.
        let timer = DispatchSource.makeTimerSource(queue: server.queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self, link == nil, Date().timeIntervalSince(lastHeard) > PhoneServer.quietest else { return }
            connection.cancel()
        }
        timer.resume(); quiet = timer
        receive()
    }

    /// The server stops: a live connection is closed properly, any other one ends now.
    func end() { server.queue.async { [self] in if let link { link.close() } else { connection.cancel() } } }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            if let data, !data.isEmpty {
                lastHeard = Date()
                if let link { link.heard(Array(data)) } else { buffer += data; answer() }
            }
            if isComplete || error != nil { if let link { link.ended() } else { connection.cancel() }; return }
            if link?.isOver != true { receive() }
        }
    }

    /// Answers every whole request that has come, one after another on the same connection.
    private func answer() {
        while link == nil {
            let head: HTTPHead, used: Int
            do {
                guard let read = try HTTPHead.read(buffer) else { return }
                (head, used) = read
            } catch { refuse(400); return }
            buffer.removeFirst(used)
            guard head["content-length"].map({ $0 == "0" }) ?? true, head["transfer-encoding"] == nil else { refuse(413); return }
            guard let host = head["host"], server.isAllowed(host: host) else { refuse(403); return }
            guard head.method == "GET" || head.method == "HEAD" else { refuse(405); return }
            if head.path == "/live" { upgrade(head, host: host); return }
            let rules = PhoneServer.rules(host: host)
            guard let (data, type) = server.file(head.path) else { send(HTTPHead.answer(404, rules.merging(["Content-Type": "text/plain"]) { $1 }, body: Array("Not here.".utf8)), close: head["connection"]?.lowercased() == "close"); continue }
            var answer = HTTPHead.answer(200, rules.merging(["Content-Type": type]) { $1 }, body: Array(data))
            if head.method == "HEAD" { answer.removeLast(data.count) }
            send(answer, close: head["connection"]?.lowercased() == "close")
        }
    }

    /// Only the phone app itself, from the address the phone uses, may open a live connection.
    private func upgrade(_ head: HTTPHead, host: String) {
        guard head["upgrade"]?.lowercased() == "websocket", head["connection"]?.lowercased().contains("upgrade") == true,
              head["sec-websocket-version"] == "13", let key = head["sec-websocket-key"], Data(base64Encoded: key)?.count == 16 else { refuse(400); return }
        guard head["origin"]?.lowercased() == "https://" + host.lowercased() else { refuse(403); return }
        let link = PhoneLink(id: PhoneServer.newID(), host: String(host.lowercased().split(separator: ":").first ?? ""), connection: connection, server: server)
        quiet?.cancel(); quiet = nil
        self.link = link
        send(HTTPHead.answer(101, ["Upgrade": "websocket", "Connection": "Upgrade", "Sec-WebSocket-Accept": LingerCore.WebSocket.accept(key: key)]), close: false)
        let leftover = buffer; buffer = []
        link.begin()
        if !leftover.isEmpty { link.heard(leftover) }
    }

    private func refuse(_ status: Int) {
        send(HTTPHead.answer(status, PhoneServer.rules(host: "").merging(["Content-Type": "text/plain", "Connection": "close"]) { $1 }, body: Array(HTTPHead.reason(status).utf8)), close: true)
    }

    private func send(_ bytes: [UInt8], close: Bool) {
        connection.send(content: Data(bytes), completion: .contentProcessed { [connection] _ in if close { connection.cancel() } })
    }
}

/// A live connection to one phone. Can be told things from any thread, also from where a terminal's output is read: it only ever queues.
final class PhoneLink: @unchecked Sendable {
    let id: Int
    /// The name the phone used for this Mac.
    let host: String
    private let connection: NWConnection
    private let server: PhoneServer
    private let lock = NSLock()
    private var reader = WebSocketReader(limit: FromPhone.mostKeys + 4096)
    /// Frames on their way, in order. Pieces of screen with the same number are joined while they wait.
    private var waiting: [UInt8] = []
    private var screen: (number: UInt32, bytes: [UInt8])?
    private var isFlushing = false, inFlight = 0
    private var over = false, isClosing = false
    var isOver: Bool { lock.withLock { over } }
    private var lastHeard = Date()
    private var pinger: DispatchSourceTimer?

    /// More than this waiting means the phone can't keep up. It is sent away, and comes back to a fresh copy.
    static let most = 8 << 20

    fileprivate init(id: Int, host: String, connection: NWConnection, server: PhoneServer) { self.id = id; self.host = host; self.connection = connection; self.server = server }

    fileprivate func begin() {
        let server = server
        DispatchQueue.main.async { MainActor.assumeIsolated { server.onLink(self) } }
        let timer = DispatchSource.makeTimerSource(queue: server.queue)
        timer.schedule(deadline: .now() + 15, repeating: 15)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(lock.withLock { lastHeard }) > 45 { close(); return }
            queue(LingerCore.WebSocket.frame(.ping([])))
        }
        timer.resume(); pinger = timer
    }

    func send(_ message: ToPhone) { queue(LingerCore.WebSocket.frame(.text(message.text))) }

    /// A piece of the screen of the terminal being watched.
    func sendScreen(_ number: UInt32, _ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        let isFull = lock.withLock { () -> Bool in
            guard !over else { return false }
            if let s = screen, s.number == number { screen!.bytes += bytes } else {
                if let s = screen { waiting += LingerCore.WebSocket.frame(.binary(PhoneFrame.encode(number: s.number, s.bytes))) }
                screen = (number, bytes)
            }
            return waiting.count + (screen?.bytes.count ?? 0) + inFlight > Self.most
        }
        if isFull { connection.cancel(); ended(); return }
        flushSoon()
    }

    /// Whether this link came through that server.
    func isFrom(_ other: PhoneServer?) -> Bool { other === server }

    func close(_ bye: ToPhone.Bye? = nil) {
        let first = lock.withLock { () -> Bool in defer { isClosing = true }; return !isClosing && !over }
        guard first else { return }
        if let bye { send(.bye(bye)) }
        queue(LingerCore.WebSocket.frame(.close(code: 1000)))
        server.queue.asyncAfter(deadline: .now() + 0.3) { [self] in connection.cancel(); ended() }
    }

    private func queue(_ frame: [UInt8]) {
        let isFull = lock.withLock { () -> Bool in
            guard !over else { return false }
            if let s = screen { waiting += LingerCore.WebSocket.frame(.binary(PhoneFrame.encode(number: s.number, s.bytes))); screen = nil }
            waiting += frame
            return waiting.count + inFlight > Self.most
        }
        if isFull { connection.cancel(); ended(); return }
        flushSoon()
    }

    /// A few milliseconds, so that output that comes in many small batches goes in a few frames.
    private func flushSoon() {
        let start = lock.withLock { () -> Bool in defer { isFlushing = true }; return !isFlushing }
        if start { server.queue.asyncAfter(deadline: .now() + .milliseconds(4)) { [self] in flush() } }
    }

    private func flush() {
        let out = lock.withLock { () -> [UInt8] in
            isFlushing = false
            if let s = screen { waiting += LingerCore.WebSocket.frame(.binary(PhoneFrame.encode(number: s.number, s.bytes))); screen = nil }
            defer { waiting = [] }
            inFlight += waiting.count
            return waiting
        }
        guard !out.isEmpty else { return }
        if lock.withLock({ inFlight }) > Self.most { connection.cancel(); ended(); return }
        connection.send(content: Data(out), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            lock.withLock { inFlight -= out.count }
            if error != nil { ended() }
        })
    }

    /// Bytes from the phone.
    fileprivate func heard(_ bytes: [UInt8]) {
        lock.withLock { lastHeard = Date() }
        let messages: [LingerCore.WebSocket.Message]
        do { messages = try lock.withLock { try reader.take(bytes) } } catch { close(); return }
        for message in messages {
            switch message {
            case .text(let text):
                guard let said = FromPhone.read(text) else { continue }
                let server = server
                DispatchQueue.main.async { MainActor.assumeIsolated { server.onMessage(self, said) } }
            case .ping(let payload): queue(LingerCore.WebSocket.frame(.pong(payload)))
            case .pong, .binary: break
            case .close: close()
            }
        }
    }

    /// Once, whichever way the connection ends.
    fileprivate func ended() {
        let first = lock.withLock { () -> Bool in defer { over = true }; return !over }
        guard first else { return }
        pinger?.cancel()
        connection.cancel()
        let server = server
        DispatchQueue.main.async { MainActor.assumeIsolated { server.onClose(self) } }
    }
}
