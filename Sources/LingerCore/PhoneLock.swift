import CryptoKit
import Foundation

/// Face ID on the phone, as a passkey: a key made by the phone that never leaves it. The Mac keeps only its public half,
/// and lets the phone in when it signs a challenge the Mac has just made up. Safari asks for Face ID before it signs.
public struct Passkey: Codable, Equatable, Sendable {
    public enum Failure: Error, Equatable { case unreadable, wrongKind, wrongChallenge, wrongPage, wrongPlace, notYou, wrongKey, wrongSignature }
    /// What the phone calls it, in base64url.
    public var credential: String
    /// The public half, as the phone gives it (DER, P-256).
    public var publicKey: Data

    public init(credential: String, publicKey: Data) { self.credential = credential; self.publicKey = publicKey }

    /// After the phone has made one. `place`: the name the page was opened at, without https://.
    public static func made(credential: String, publicKey: Data, authenticator: Data, client: Data, challenge: String, origin: String, place: String) throws -> Passkey {
        try checkClient(client, kind: "webauthn.create", challenge: challenge, origin: origin)
        try checkAuthenticator(authenticator, place: place)
        guard !credential.isEmpty, credential.count <= 1024, (try? P256.Signing.PublicKey(derRepresentation: publicKey)) != nil else { throw Failure.wrongKey }
        return Passkey(credential: credential, publicKey: publicKey)
    }

    /// After Face ID on the phone: only this phone's key, over this challenge, for this page, with Face ID used.
    public func check(authenticator: Data, client: Data, signature: Data, challenge: String, origin: String, place: String) throws {
        try Self.checkClient(client, kind: "webauthn.get", challenge: challenge, origin: origin)
        try Self.checkAuthenticator(authenticator, place: place)
        guard let key = try? P256.Signing.PublicKey(derRepresentation: publicKey) else { throw Failure.wrongKey }
        guard let s = try? P256.Signing.ECDSASignature(derRepresentation: signature),
              key.isValidSignature(s, for: authenticator + Data(SHA256.hash(data: client))) else { throw Failure.wrongSignature }
    }

    private static func checkClient(_ client: Data, kind: String, challenge: String, origin: String) throws {
        guard client.count < 4096, let said = try? JSONSerialization.jsonObject(with: client) as? [String: Any] else { throw Failure.unreadable }
        guard said["type"] as? String == kind else { throw Failure.wrongKind }
        guard let c = said["challenge"] as? String, !challenge.isEmpty, same(Array(c.utf8), Array(challenge.utf8)) else { throw Failure.wrongChallenge }
        guard said["origin"] as? String == origin, said["crossOrigin"] as? Bool != true else { throw Failure.wrongPage }
    }

    /// The first 37 bytes: whose page it was made for, and what the phone did.
    private static func checkAuthenticator(_ data: Data, place: String) throws {
        guard data.count >= 37 else { throw Failure.unreadable }
        let bytes = [UInt8](data)
        guard Array(bytes[0..<32]) == Array(SHA256.hash(data: Data(place.utf8))) else { throw Failure.wrongPlace }
        // Someone was there, and Face ID (or the phone's code) said who.
        guard bytes[32] & 0x01 != 0, bytes[32] & 0x04 != 0 else { throw Failure.notYou }
    }
}

/// Notifications for the phone, sent by way of Apple's push service, which can't read them.
public enum WebPush {
    /// What the phone hands over when it may be notified.
    public struct Subscription: Codable, Equatable, Sendable {
        public var endpoint, p256dh, auth: String
        public init(endpoint: String, p256dh: String, auth: String) { self.endpoint = endpoint; self.p256dh = p256dh; self.auth = auth }
    }

    public enum Failure: Error { case badSubscription }

    /// RFC 8291: sealed for that phone alone. `salt` and `key` are new each time, except in tests.
    public static func seal(_ message: Data, for s: Subscription, salt: Data? = nil, key: P256.KeyAgreement.PrivateKey? = nil) throws -> Data {
        guard let phoneKey = Data(base64URL: s.p256dh), phoneKey.count == 65, let secret = Data(base64URL: s.auth), secret.count == 16,
              let phone = try? P256.KeyAgreement.PublicKey(x963Representation: phoneKey) else { throw Failure.badSubscription }
        let mine = key ?? P256.KeyAgreement.PrivateKey(), myKey = mine.publicKey.x963Representation
        let salt = salt ?? Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let shared = try mine.sharedSecretFromKeyAgreement(with: phone).withUnsafeBytes { Data($0) }
        func hmac(_ key: Data, _ data: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))) }
        let ikm = hmac(hmac(secret, shared), Data("WebPush: info".utf8) + [0] + phoneKey + myKey + [1])
        let prk = hmac(salt, ikm)
        let cek = hmac(prk, Data("Content-Encoding: aes128gcm".utf8) + [0, 1]).prefix(16)
        let nonce = hmac(prk, Data("Content-Encoding: nonce".utf8) + [0, 1]).prefix(12)
        let box = try AES.GCM.seal(message + [2], using: SymmetricKey(data: cek), nonce: AES.GCM.Nonce(data: nonce))
        // One record, as large as it needs to be.
        return salt + [0, 0, 0x10, 0] + [UInt8(myKey.count)] + myKey + box.ciphertext + box.tag
    }

    /// RFC 8292: the Authorization header, signed with the Mac's own key, valid for twelve hours.
    public static func authorization(for endpoint: String, key: P256.Signing.PrivateKey, contact: String, now: Date = Date()) -> String {
        let audience = URL(string: endpoint).flatMap { u in u.scheme.flatMap { s in u.host.map { "\(s)://\($0)" + (u.port.map { ":\($0)" } ?? "") } } } ?? endpoint
        func part(_ object: [String: Any]) -> String { ((try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()).base64URL }
        let input = part(["typ": "JWT", "alg": "ES256"]) + "." + part(["aud": audience, "exp": Int(now.timeIntervalSince1970) + 12 * 3600, "sub": contact])
        let signature = (try? key.signature(for: Data(input.utf8)).rawRepresentation) ?? Data()
        return "vapid t=\(input).\(signature.base64URL), k=\(key.publicKey.x963Representation.base64URL)"
    }
}

extension Data {
    /// Base64 with - and _ and without padding, as the web uses it.
    public init?(base64URL text: String) {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }), text.count % 4 != 1 else { return nil }
        var plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        plain += String(repeating: "=", count: (4 - plain.count % 4) % 4)
        self.init(base64Encoded: plain)
    }

    public var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
