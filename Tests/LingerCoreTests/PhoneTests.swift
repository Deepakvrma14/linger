import Foundation
import Testing
@testable import LingerCore

/// What a phone and this Mac say to each other, down to the bytes. The examples are those of the standard (RFC 6455).
@Suite struct WebSocketTests {
    private func masked(_ bytes: [UInt8], fin: Bool = true, opcode: UInt8, key: [UInt8] = [0x37, 0xfa, 0x21, 0x3d]) -> [UInt8] {
        var out: [UInt8] = [(fin ? 0x80 : 0) | opcode]
        switch bytes.count {
        case ..<126: out.append(0x80 | UInt8(bytes.count))
        case ..<65536: out += [UInt8(0x80 | 126), UInt8(truncatingIfNeeded: bytes.count >> 8), UInt8(truncatingIfNeeded: bytes.count)]
        default: out.append(0x80 | 127); out += (0..<8).reversed().map { UInt8(truncatingIfNeeded: bytes.count >> ($0 * 8)) }
        }
        return out + key + bytes.enumerated().map { $0.element ^ key[$0.offset % 4] }
    }

    @Test func theAnswerToAKeyIsTheOneInTheStandard() {
        #expect(WebSocket.accept(key: "dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    @Test func framesFromThisMacAreThoseOfTheStandard() {
        #expect(WebSocket.frame(.text("Hello")) == [0x81, 0x05, 0x48, 0x65, 0x6c, 0x6c, 0x6f])
        #expect(WebSocket.frame(.ping(Array("Hello".utf8))) == [0x89, 0x05, 0x48, 0x65, 0x6c, 0x6c, 0x6f])
        let middle = WebSocket.frame(.binary([UInt8](repeating: 7, count: 256)))
        #expect(Array(middle.prefix(4)) == [0x82, 0x7e, 0x01, 0x00] && middle.count == 260)
        let big = WebSocket.frame(.binary([UInt8](repeating: 7, count: 65536)))
        #expect(Array(big.prefix(10)) == [0x82, 0x7f, 0, 0, 0, 0, 0, 1, 0, 0] && big.count == 65546)
        #expect(WebSocket.frame(.close(code: 1000)) == [0x88, 0x02, 0x03, 0xe8])
    }

    @Test func aPhonesFramesAreRead() throws {
        var r = WebSocketReader()
        do { let got = try r.take([0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58]); #expect(got == [.text("Hello")], "the standard's own example") }
        do { let got = try r.take(masked(Array("Hel".utf8), fin: false, opcode: 1) + masked(Array("lo".utf8), opcode: 0)); #expect(got == [.text("Hello")], "in two pieces") }
        do { let got = try r.take(masked(Array("Hel".utf8), fin: false, opcode: 1) + masked([1], opcode: 9) + masked(Array("lo".utf8), opcode: 0)); #expect(got == [.ping([1]), .text("Hello")], "a ping can come in between") }
        let picture = (0..<70000).map { UInt8($0 % 251) }
        do { let got = try r.take(masked(picture, opcode: 2)); #expect(got == [.binary(picture)]) }
        do { let got = try r.take(masked([0x03, 0xe8], opcode: 8)); #expect(got == [.close(code: 1000)]) }
        do { let got = try r.take(masked([], opcode: 8)); #expect(got == [.close(code: nil)]) }
    }

    @Test func framesCanArriveInAnyPieces() throws {
        var r = WebSocketReader()
        let all = masked(Array("one".utf8), opcode: 1) + masked(Array("two ✓".utf8), opcode: 1) + masked([9, 9], opcode: 2)
        var got: [WebSocket.Message] = []
        for byte in all { got += try r.take([byte]) }
        #expect(got == [.text("one"), .text("two ✓"), .binary([9, 9])])
    }

    @Test func whatTheStandardForbidsEndsTheConversation() {
        func fails(_ bytes: [UInt8], _ why: WebSocket.Failure, limit: Int = 1 << 20, sourceLocation: SourceLocation = #_sourceLocation) {
            var r = WebSocketReader(limit: limit)
            do { let got = try r.take(bytes); Issue.record("read as \(got.count) messages", sourceLocation: sourceLocation) } catch { #expect(error as? WebSocket.Failure == why, sourceLocation: sourceLocation) }
        }
        fails([0x81, 0x05, 0x48, 0x65, 0x6c, 0x6c, 0x6f], .unmasked)
        fails([0xc1, 0x80, 1, 2, 3, 4], .reserved)
        fails(masked([UInt8](repeating: 1, count: 200), opcode: 9), .badControl)
        fails(masked([1], fin: false, opcode: 9), .badControl)
        fails(masked([1], opcode: 0), .badContinuation)
        fails(masked([1], fin: false, opcode: 1) + masked([1], opcode: 1), .badContinuation)
        fails(masked([0xff, 0xfe], opcode: 1), .badText)
        fails(masked([1], opcode: 3), .badOpcode)
        fails(masked([UInt8](repeating: 1, count: 2000), opcode: 2), .tooLarge, limit: 1000)
        fails(masked([UInt8](repeating: 1, count: 600), fin: false, opcode: 2) + masked([UInt8](repeating: 1, count: 600), opcode: 0), .tooLarge, limit: 1000)
        // A length it announces is enough to refuse it, before anything of it has come.
        fails([0x82, 0xff, 0x7f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff], .tooLarge)
    }
}

@Suite struct HTTPHeadTests {
    @Test func aRequestIsReadOnceItsHeadIsComplete() throws {
        let text = "GET /live?x=1 HTTP/1.1\r\nHost: mac.example.ts.net\r\nUpgrade: websocket\r\nSec-WebSocket-Key: abc\r\n\r\nrest"
        let bytes = Array(text.utf8)
        #expect(try HTTPHead.read(Array(bytes.prefix(30))) == nil, "not complete yet")
        let (head, used) = try #require(try HTTPHead.read(bytes))
        #expect(head.method == "GET" && head.path == "/live" && head.query == "x=1")
        #expect(head["host"] == "mac.example.ts.net" && head["UPGRADE"] == "websocket" && head["sec-websocket-key"] == "abc")
        #expect(used == bytes.count - 4)
    }

    @Test func nonsenseIsRefused() {
        #expect(throws: HTTPHead.Failure.self) { _ = try HTTPHead.read(Array("NONSENSE\r\n\r\n".utf8)) }
        #expect(throws: HTTPHead.Failure.self) { _ = try HTTPHead.read(Array("GET relative HTTP/1.1\r\n\r\n".utf8)) }
        #expect(throws: HTTPHead.Failure.self) { _ = try HTTPHead.read([UInt8](repeating: 65, count: 20000)) }
    }

    @Test func anAnswerHasEverythingItNeeds() {
        let text = String(decoding: HTTPHead.answer(200, ["Content-Type": "text/plain"], body: Array("hi".utf8)), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n") && text.contains("Content-Length: 2\r\n") && text.contains("Content-Type: text/plain\r\n") && text.hasSuffix("\r\n\r\nhi"))
    }
}

@Suite struct PairingTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aCodeHasSixDigitsAndIsGoodForTenMinutes() {
        var code = PairingCode(now: start)
        #expect(code.digits.count == 6 && code.digits.allSatisfy(\.isNumber))
        let wrong = code.check("000000x", now: start), right = code.check(code.digits, now: start.addingTimeInterval(599))
        #expect(!wrong && right)
        var late = PairingCode(now: start)
        let tooLate = late.check(late.digits, now: start.addingTimeInterval(601))
        #expect(!tooLate)
    }

    @Test func spacesInATypedCodeDontMatter() {
        var code = PairingCode(now: start)
        let typed = String(code.digits.prefix(3)) + " " + String(code.digits.suffix(3)), isRight = code.check(typed, now: start)
        #expect(isRight)
    }

    @Test func aCodeWorksOnceAndFiveWrongTriesUseItUp() {
        var code = PairingCode(now: start)
        let first = code.check(code.digits, now: start), second = code.check(code.digits, now: start)
        #expect(first && !second, "only once")
        var guessed = PairingCode(now: start)
        let wrong = guessed.digits == "111111" ? "222222" : "111111"
        for _ in 0..<5 { let isRight = guessed.check(wrong, now: start); #expect(!isRight) }
        let afterwards = guessed.check(guessed.digits, now: start)
        #expect(!afterwards, "after five wrong tries even the right one is refused")
    }

    @Test func codesDiffer() {
        let all = Set((0..<50).map { _ in PairingCode(now: start).digits })
        #expect(all.count > 45)
    }

    @Test func aPhoneIsKnownByItsKeyAndNothingElse() {
        var phones = PairedPhones()
        let (phone, key) = phones.add(name: "iPhone", now: start)
        #expect(key.count >= 40 && !key.contains("="), "long, and safe in a web address")
        #expect(phones.phone(phone.id, key: key)?.name == "iPhone")
        #expect(phones.phone(phone.id, key: key + "x") == nil)
        #expect(phones.phone("someone", key: key) == nil)
        let data = try! JSONEncoder().encode(phones)
        #expect(!String(decoding: data, as: UTF8.self).contains(key), "only a hash of the key is kept")
        let (other, otherKey) = phones.add(name: "iPhone", now: start)
        #expect(other.id != phone.id && otherKey != key)
        phones.remove(phone.id)
        #expect(phones.phone(phone.id, key: key) == nil && phones.phone(other.id, key: otherKey) != nil)
    }
}
