import CryptoKit
import Foundation

/// Six digits shown on the Mac that let one phone in: good for ten minutes, once, and not after five wrong tries.
public struct PairingCode: Sendable {
    public static let lifetime: TimeInterval = 600, tries = 5
    public let digits: String
    public let made: Date
    private var wrong = 0, isUsed = false

    public init(now: Date) {
        var random = SystemRandomNumberGenerator()
        digits = String(format: "%06d", Int.random(in: 0..<1_000_000, using: &random))
        made = now
    }

    /// Used, or tried wrongly too often: only a new one helps.
    public var isSpent: Bool { isUsed || wrong >= Self.tries }
    public var wasUsed: Bool { isUsed }

    public func isGood(now: Date) -> Bool { !isUsed && wrong < Self.tries && now.timeIntervalSince(made) < Self.lifetime && now >= made.addingTimeInterval(-5) }

    /// Spaces and dashes in what was typed don't count. A right code is used up by being right.
    public mutating func check(_ typed: String, now: Date) -> Bool {
        guard isGood(now: now) else { return false }
        let typed = typed.filter { !$0.isWhitespace && $0 != "-" }
        guard same(Array(typed.utf8), Array(digits.utf8)) else { wrong += 1; return false }
        isUsed = true
        return true
    }
}

/// A phone that was let in. It is known by its key, of which only a hash is kept.
public struct PairedPhone: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public let added: Date
    public var lastSeen: Date?
    var keyHash: String
}

public struct PairedPhones: Codable, Sendable, Equatable {
    public private(set) var phones: [PairedPhone] = []
    public init() {}

    /// A new phone and the key it must show from now on. The key is never stored here.
    public mutating func add(name: String, now: Date) -> (PairedPhone, String) {
        let phone = PairedPhone(id: randomText(12), name: name, added: now, lastSeen: now, keyHash: "")
        let key = randomText(32)
        var kept = phone; kept.keyHash = Self.hash(key)
        phones.append(kept)
        return (kept, key)
    }

    public func phone(_ id: String, key: String) -> PairedPhone? {
        guard let p = phones.first(where: { $0.id == id }), same(Array(Self.hash(key).utf8), Array(p.keyHash.utf8)) else { return nil }
        return p
    }

    public mutating func remove(_ id: String) { phones.removeAll { $0.id == id } }
    public mutating func seen(_ id: String, at now: Date) { if let i = phones.firstIndex(where: { $0.id == id }) { phones[i].lastSeen = now } }
    public mutating func rename(_ id: String, to name: String) { if let i = phones.firstIndex(where: { $0.id == id }) { phones[i].name = name } }

    static func hash(_ key: String) -> String { SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() }
}

/// Random bytes as text that is safe in a web address.
public func randomText(_ bytes: Int) -> String {
    var random = SystemRandomNumberGenerator()
    let data = Data((0..<bytes).map { _ in UInt8.random(in: 0...255, using: &random) })
    return data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

/// Equal or not, in the same time either way.
public func same(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var difference: UInt8 = 0
    for i in a.indices { difference |= a[i] ^ b[i] }
    return difference == 0
}
