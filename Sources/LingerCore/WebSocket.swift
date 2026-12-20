import CryptoKit
import Foundation

/// The phone and this Mac talk over one long-lived connection (RFC 6455). This Mac only ever answers: it never starts one.
public enum WebSocket {
    public enum Message: Equatable, Sendable { case text(String), binary([UInt8]), ping([UInt8]), pong([UInt8]), close(code: UInt16?) }
    public enum Failure: Error, Equatable { case unmasked, reserved, badControl, badContinuation, badText, badOpcode, tooLarge }

    /// What the answer to the phone's key must say, so that both know they speak the same language.
    public static func accept(key: String) -> String {
        Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
    }

    /// One message, in one frame. Frames from this end are never masked.
    public static func frame(_ message: Message) -> [UInt8] {
        let (opcode, payload): (UInt8, [UInt8]) = switch message {
        case .text(let s): (0x1, Array(s.utf8))
        case .binary(let b): (0x2, b)
        case .close(let code): (0x8, code.map { [UInt8($0 >> 8), UInt8($0 & 0xff)] } ?? [])
        case .ping(let b): (0x9, b)
        case .pong(let b): (0xA, b)
        }
        var out: [UInt8] = [0x80 | opcode]
        out.reserveCapacity(payload.count + 10)
        switch payload.count {
        case ..<126: out.append(UInt8(payload.count))
        case ..<65536: out += [126, UInt8(payload.count >> 8), UInt8(payload.count & 0xff)]
        default: out.append(127); out += (0..<8).reversed().map { UInt8(truncatingIfNeeded: payload.count >> ($0 * 8)) }
        }
        return out + payload
    }
}

/// Reads frames from a phone as they come in, in whatever pieces. Anything the standard forbids ends the conversation.
public struct WebSocketReader: Sendable {
    /// The most a single message may hold, all its pieces together.
    public let limit: Int
    private var buffer: [UInt8] = []
    /// A message in several frames: its kind and what came so far.
    private var started: (opcode: UInt8, bytes: [UInt8])?

    public init(limit: Int = 1 << 20) { self.limit = limit }

    public mutating func take(_ bytes: [UInt8]) throws -> [WebSocket.Message] {
        buffer += bytes
        var out: [WebSocket.Message] = []
        var at = 0
        defer { buffer.removeFirst(at) }
        while let next = try frame(from: at) {
            at += next.1
            if let message = next.0 { out.append(message) }
        }
        return out
    }

    /// One whole frame from `start` on, and how many bytes it took. Nil while it is incomplete; a nil message for a piece of a longer one.
    private mutating func frame(from start: Int) throws -> (WebSocket.Message?, Int)? {
        let available = buffer.count - start
        guard available >= 2 else { return nil }
        let first = buffer[start], second = buffer[start + 1]
        let isFinal = first & 0x80 != 0, opcode = first & 0x0f
        guard first & 0x70 == 0 else { throw WebSocket.Failure.reserved }
        guard second & 0x80 != 0 else { throw WebSocket.Failure.unmasked }
        let isControl = opcode & 0x8 != 0
        guard [0x0, 0x1, 0x2, 0x8, 0x9, 0xA].contains(opcode) else { throw WebSocket.Failure.badOpcode }
        var length = Int(second & 0x7f), header = 2
        if length == 126 {
            guard available >= 4 else { return nil }
            length = Int(buffer[start + 2]) << 8 | Int(buffer[start + 3]); header = 4
        } else if length == 127 {
            guard available >= 10 else { return nil }
            var n: UInt64 = 0
            for i in 2..<10 { n = n << 8 | UInt64(buffer[start + i]) }
            guard n <= UInt64(limit) else { throw WebSocket.Failure.tooLarge }
            length = Int(n); header = 10
        }
        if isControl { guard isFinal, length <= 125 else { throw WebSocket.Failure.badControl } }
        guard length <= limit, (started?.bytes.count ?? 0) + length <= limit || isControl else { throw WebSocket.Failure.tooLarge }
        guard available >= header + 4 + length else { return nil }
        let key = Array(buffer[(start + header)..<(start + header + 4)])
        var payload = Array(buffer[(start + header + 4)..<(start + header + 4 + length)])
        for i in payload.indices { payload[i] ^= key[i & 3] }
        let used = header + 4 + length

        switch opcode {
        case 0x8:
            guard payload.count != 1 else { throw WebSocket.Failure.badControl }
            return (.close(code: payload.count >= 2 ? UInt16(payload[0]) << 8 | UInt16(payload[1]) : nil), used)
        case 0x9: return (.ping(payload), used)
        case 0xA: return (.pong(payload), used)
        case 0x0:
            guard var part = started else { throw WebSocket.Failure.badContinuation }
            part.bytes += payload
            guard isFinal else { started = part; return (nil, used) }
            started = nil
            return (try message(part.opcode, part.bytes), used)
        default:
            guard started == nil else { throw WebSocket.Failure.badContinuation }
            guard isFinal else { started = (opcode, payload); return (nil, used) }
            return (try message(opcode, payload), used)
        }
    }

    private func message(_ opcode: UInt8, _ bytes: [UInt8]) throws -> WebSocket.Message {
        guard opcode == 0x1 else { return .binary(bytes) }
        guard !transcode(bytes.makeIterator(), from: UTF8.self, to: UTF32.self, stoppingOnError: true, into: { _ in }) else { throw WebSocket.Failure.badText }
        return .text(String(decoding: bytes, as: UTF8.self))
    }
}
