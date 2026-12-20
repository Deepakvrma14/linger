import CryptoKit
import Foundation
import Testing
@testable import LingerCore

/// Face ID on the phone, checked on the Mac: the phone signs a fresh challenge with a key that never leaves it.
@Suite struct PasskeyTests {
    let place = "linger.example.ts.net", origin = "https://linger.example.ts.net"

    /// Stands in for the phone: what Safari hands over after Face ID.
    struct Phone {
        let key = P256.Signing.PrivateKey()
        var flags: UInt8 = 0x05
        func authenticator(_ place: String) -> Data { Data(SHA256.hash(data: Data(place.utf8))) + [flags, 0, 0, 0, 0] }
        func client(_ type: String, _ challenge: String, _ origin: String) -> Data { Data(#"{"type":"\#(type)","challenge":"\#(challenge)","origin":"\#(origin)","crossOrigin":false}"#.utf8) }
        func sign(_ authenticator: Data, _ client: Data) -> Data { try! key.signature(for: authenticator + Data(SHA256.hash(data: client))).derRepresentation }
    }

    func made(_ phone: Phone, challenge: String = "abc") throws -> Passkey {
        try Passkey.made(credential: "cred-1", publicKey: phone.key.publicKey.derRepresentation, authenticator: phone.authenticator(place), client: phone.client("webauthn.create", challenge, origin), challenge: challenge, origin: origin, place: place)
    }

    @Test func aPasskeyMadeOnThePhoneIsKept() throws {
        let phone = Phone(), passkey = try made(phone)
        #expect(passkey.credential == "cred-1" && passkey.publicKey == phone.key.publicKey.derRepresentation)
    }

    @Test func onlyAPasskeyMadeForThisChallengeAndPlaceIsKept() {
        let phone = Phone()
        #expect(throws: Passkey.Failure.self) { try Passkey.made(credential: "c", publicKey: phone.key.publicKey.derRepresentation, authenticator: phone.authenticator(place), client: phone.client("webauthn.create", "old", origin), challenge: "abc", origin: origin, place: place) }
        #expect(throws: Passkey.Failure.self) { try Passkey.made(credential: "c", publicKey: phone.key.publicKey.derRepresentation, authenticator: phone.authenticator(place), client: phone.client("webauthn.create", "abc", "https://elsewhere.ts.net"), challenge: "abc", origin: origin, place: place) }
        #expect(throws: Passkey.Failure.self) { try Passkey.made(credential: "c", publicKey: phone.key.publicKey.derRepresentation, authenticator: phone.authenticator("elsewhere.ts.net"), client: phone.client("webauthn.create", "abc", origin), challenge: "abc", origin: origin, place: place) }
        #expect(throws: Passkey.Failure.self) { try Passkey.made(credential: "c", publicKey: phone.key.publicKey.derRepresentation, authenticator: phone.authenticator(place), client: phone.client("webauthn.get", "abc", origin), challenge: "abc", origin: origin, place: place) }
        #expect(throws: Passkey.Failure.self) { try Passkey.made(credential: "c", publicKey: Data([1, 2, 3]), authenticator: phone.authenticator(place), client: phone.client("webauthn.create", "abc", origin), challenge: "abc", origin: origin, place: place) }
    }

    @Test func aPasskeyMadeWithoutFaceIDIsNotKept() {
        var phone = Phone(); phone.flags = 0x01
        #expect(throws: Passkey.Failure.self) { try made(phone) }
    }

    @Test func faceIDOnThePhoneOpensTheMac() throws {
        let phone = Phone(), passkey = try made(phone)
        let a = phone.authenticator(place), c = phone.client("webauthn.get", "fresh", origin)
        try passkey.check(authenticator: a, client: c, signature: phone.sign(a, c), challenge: "fresh", origin: origin, place: place)
    }

    @Test func nothingElseOpensIt() throws {
        let phone = Phone(), passkey = try made(phone), other = Phone()
        let a = phone.authenticator(place), c = phone.client("webauthn.get", "fresh", origin)
        #expect(throws: Passkey.Failure.self, "another phone's key") { try passkey.check(authenticator: a, client: c, signature: other.sign(a, c), challenge: "fresh", origin: origin, place: place) }
        #expect(throws: Passkey.Failure.self, "an old challenge") { try passkey.check(authenticator: a, client: c, signature: phone.sign(a, c), challenge: "newer", origin: origin, place: place) }
        let elsewhere = phone.client("webauthn.get", "fresh", "https://evil.ts.net")
        #expect(throws: Passkey.Failure.self, "another page") { try passkey.check(authenticator: a, client: elsewhere, signature: phone.sign(a, elsewhere), challenge: "fresh", origin: origin, place: place) }
        var bare = phone; bare.flags = 0x01
        let b = bare.authenticator(place)
        #expect(throws: Passkey.Failure.self, "without Face ID") { try passkey.check(authenticator: b, client: c, signature: bare.sign(b, c), challenge: "fresh", origin: origin, place: place) }
        var changed = phone.sign(a, c); changed[changed.count - 1] ^= 1
        #expect(throws: Passkey.Failure.self, "a signature that was changed") { try passkey.check(authenticator: a, client: c, signature: changed, challenge: "fresh", origin: origin, place: place) }
        #expect(throws: Passkey.Failure.self, "too short") { try passkey.check(authenticator: Data([1, 2]), client: c, signature: phone.sign(a, c), challenge: "fresh", origin: origin, place: place) }
    }
}

/// Notifications for the phone go through Apple, who can't read them: RFC 8291 and RFC 8292.
@Suite struct WebPushTests {
    @Test func theMessageIsSealedExactlyAsTheStandardSays() throws {
        // RFC 8291, appendix A.
        let subscription = WebPush.Subscription(endpoint: "https://push.example.net/x", p256dh: "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4", auth: "BTBZMqHH6r4Tts7J_aSIgg")
        let raw = try #require(Data(base64URL: "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")), salt = try #require(Data(base64URL: "DGv6ra1nlYgDCS1FRnbzlw"))
        let server = try P256.KeyAgreement.PrivateKey(rawRepresentation: raw)
        let sealed = try WebPush.seal(Data("When I grow up, I want to be a watermelon".utf8), for: subscription, salt: salt, key: server)
        let header = try #require(Data(base64URL: "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"))
        let body = try #require(Data(base64URL: "8pfeW0KbunFT06SuDKoJH9Ql87S1QUrdirN6GcG7sFz1y1sqLgVi1VhjVkHsUoEsbI_0LpXMuGvnzQ"))
        #expect(sealed == header + body)
    }

    @Test func aSubscriptionThatMakesNoSenseIsRefused() {
        #expect(throws: (any Error).self) { try WebPush.seal(Data("x".utf8), for: WebPush.Subscription(endpoint: "https://a", p256dh: "AAAA", auth: "BTBZMqHH6r4Tts7J_aSIgg")) }
        #expect(throws: (any Error).self) { try WebPush.seal(Data("x".utf8), for: WebPush.Subscription(endpoint: "https://a", p256dh: "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4", auth: "AA")) }
    }

    @Test func theMacSaysWhoSendsIt() throws {
        let key = P256.Signing.PrivateKey(), now = Date(timeIntervalSince1970: 1_800_000_000)
        let header = WebPush.authorization(for: "https://web.push.apple.com/abc/def", key: key, contact: "mailto:linger@example.com", now: now)
        #expect(header.hasPrefix("vapid t="))
        let parts = header.dropFirst("vapid ".count).components(separatedBy: ", ")
        let t = try #require(parts.first { $0.hasPrefix("t=") }), k = try #require(parts.first { $0.hasPrefix("k=") }).dropFirst(2)
        let token = t.dropFirst(2)
        #expect(Data(base64URL: String(k)) == key.publicKey.x963Representation)
        let pieces = token.split(separator: ".").map(String.init)
        try #require(pieces.count == 3)
        let headData = try #require(Data(base64URL: pieces[0])), claimsData = try #require(Data(base64URL: pieces[1])), signatureData = try #require(Data(base64URL: pieces[2]))
        let head = try #require(try JSONSerialization.jsonObject(with: headData) as? [String: Any])
        let claims = try #require(try JSONSerialization.jsonObject(with: claimsData) as? [String: Any])
        #expect(head["alg"] as? String == "ES256" && head["typ"] as? String == "JWT")
        #expect(claims["aud"] as? String == "https://web.push.apple.com", "only where it goes, without the path")
        #expect(claims["sub"] as? String == "mailto:linger@example.com")
        let expires = try #require(claims["exp"] as? Int)
        #expect(expires > 1_800_000_000 && expires <= 1_800_000_000 + 24 * 3600)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: signatureData)
        #expect(key.publicKey.isValidSignature(signature, for: Data((pieces[0] + "." + pieces[1]).utf8)))
    }

    @Test func base64URLBothWays() {
        #expect(Data([0xfb, 0xff, 0xfe]).base64URL == "-__-")
        #expect(Data(base64URL: "-__-") == Data([0xfb, 0xff, 0xfe]))
        #expect(Data(base64URL: "AQ") == Data([1]) && Data(base64URL: "AQI") == Data([1, 2]))
        #expect(Data(base64URL: "A") == nil && Data(base64URL: "a+b/") == nil)
    }
}
