import Foundation
import LingerCore
import Network

/// Stands in for the phone app: connects the way Safari does, with the address Tailscale gives the Mac, and keeps what it hears.
final class TestPhone: @unchecked Sendable {
    static let host = "linger.test.ts.net"
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "test-phone")
    private let lock = NSLock()
    private var buffer: [UInt8] = [], isUpgraded = false
    private(set) var status = 0
    private var heard: [[String: Any]] = [], said: [[String: Any]] = []
    private var screens: [UInt32: [UInt8]] = [:]
    private(set) var isClosed = false

    init(port: UInt16, host: String = TestPhone.host, origin: String? = nil, path: String = "/live") {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: queue)
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let request = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nOrigin: \(origin ?? "https://" + host)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
        connection.send(content: Data(request.utf8), completion: .idempotent)
        receive()
    }

    /// A plain request for a file.
    static func get(_ path: String, port: UInt16, host: String = TestPhone.host) async -> (Int, String) {
        await withCheckedContinuation { done in
            let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            c.start(queue: .global())
            c.send(content: Data("GET \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n".utf8), completion: .idempotent)
            final class Got: @unchecked Sendable { var data = Data() }
            let got = Got()
            func read() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isDone, error in
                    if let data { got.data += data }
                    if isDone || error != nil {
                        let text = String(decoding: got.data, as: UTF8.self)
                        let status = Int(text.split(separator: " ").dropFirst().first ?? "") ?? 0
                        done.resume(returning: (status, text.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")))
                        c.cancel()
                    } else { read() }
                }
            }
            read()
        }
    }

    func send(_ object: [String: Any]) {
        let text = Array(try! JSONSerialization.data(withJSONObject: object))
        var frame: [UInt8] = [0x81]
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        if text.count < 126 { frame.append(0x80 | UInt8(text.count)) } else if text.count < 65536 { frame += [UInt8(0x80 | 126), UInt8(text.count >> 8), UInt8(text.count & 0xff)] } else {
            frame.append(0x80 | 127); for i in (0..<8).reversed() { frame.append(UInt8((text.count >> (8 * i)) & 0xff)) }
        }
        frame += mask
        frame += text.enumerated().map { $1 ^ mask[$0 % 4] }
        connection.send(content: Data(frame), completion: .idempotent)
    }

    func end() { connection.cancel() }

    /// Waits for something the Mac says. Takes it out, so that the next wait finds the next one.
    func next(_ kind: String, seconds: Double = 8, where test: @Sendable ([String: Any]) -> Bool = { _ in true }) async -> [String: Any]? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let found = lock.withLock({ () -> [String: Any]? in
                guard let i = heard.firstIndex(where: { $0["t"] as? String == kind && test($0) }) else { return nil }
                return heard.remove(at: i)
            }) { return found }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    /// Everything said so far, of that kind, without taking it out.
    func all(_ kind: String) -> [[String: Any]] { lock.withLock { heard.filter { $0["t"] as? String == kind } } }
    /// Everything the Mac said, in order, also what was taken out.
    func everything() -> [[String: Any]] { lock.withLock { said } }
    var closed: Bool { lock.withLock { isClosed } }
    func screen(_ number: UInt32) -> [UInt8] { lock.withLock { screens[number] ?? [] } }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, isDone, error in
            if let data { lock.withLock { buffer += data; read() } }
            if isDone || error != nil { lock.withLock { isClosed = true }; return }
            receive()
        }
    }

    /// Under the lock.
    private func read() {
        if !isUpgraded {
            guard let end = buffer.firstRange(of: [13, 10, 13, 10]) else { return }
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            status = Int(head.split(separator: " ").dropFirst().first ?? "") ?? 0
            buffer.removeFirst(end.upperBound)
            isUpgraded = true
        }
        while buffer.count >= 2 {
            let opcode = buffer[0] & 0x0f
            var length = Int(buffer[1] & 0x7f), start = 2
            if length == 126 { guard buffer.count >= 4 else { return }; length = Int(buffer[2]) << 8 | Int(buffer[3]); start = 4 }
            else if length == 127 { guard buffer.count >= 10 else { return }; length = (2..<10).reduce(0) { $0 << 8 | Int(buffer[$1]) }; start = 10 }
            guard buffer.count >= start + length else { return }
            let payload = Array(buffer[start..<start + length])
            buffer.removeFirst(start + length)
            switch opcode {
            case 1: if let o = try? JSONSerialization.jsonObject(with: Data(payload)) as? [String: Any] { heard.append(o); said.append(o) }
            case 2: let n = UInt32(payload[0]) << 24 | UInt32(payload[1]) << 16 | UInt32(payload[2]) << 8 | UInt32(payload[3]); screens[n, default: []] += payload.dropFirst(4)
            case 8: isClosed = true
            default: break
            }
        }
    }
}

/// Someone who opens a connection and only says half a request.
final class HalfOpen: @unchecked Sendable {
    private let connection: NWConnection
    private let lock = NSLock()
    private var isClosed = false
    var closed: Bool { lock.withLock { isClosed } }

    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: .global())
        connection.send(content: Data("GET /live HTTP/1.1\r\nHost: \(TestPhone.host)\r\n".utf8), completion: .idempotent)
        receive()
    }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [self] _, _, isDone, error in
            if isDone || error != nil { lock.withLock { isClosed = true }; return }
            receive()
        }
    }
    func end() { connection.cancel() }
}
