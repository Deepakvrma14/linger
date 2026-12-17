import Foundation

/// How a word out of a short list is coloured. Never amber: that always means that someone needs you.
public enum TagTone: Hashable, Sendable { case good, bad, quiet, hue(Int) }
public let tagHues = 6

private let good: Set<String> = ["active", "enabled", "success", "successful", "succeeded", "ok", "done", "complete", "completed", "paid", "passed", "pass", "approved", "delivered", "online", "healthy", "up", "verified", "connected", "live", "resolved", "published", "compliant", "granted", "confirmed", "valid", "fixed", "allowed", "synced", "ready", "won"]
private let bad: Set<String> = ["failed", "fail", "failure", "error", "errored", "rejected", "denied", "cancelled", "canceled", "blocked", "critical", "down", "offline", "overdue", "expired", "revoked", "invalid", "banned", "suspended", "unhealthy", "noncompliant", "infected", "lost", "declined", "disconnected", "fatal", "unpaid", "unverified", "malicious"]
private let quiet: Set<String> = ["", "inactive", "archived", "disabled", "closed", "deleted", "draft", "none", "unknown", "skipped", "paused", "ignored", "unused", "hidden", "n/a", "removed"]

/// By what it means, where that is clear, otherwise by its place in the list.
public func tagTone(_ value: String, among values: [String]) -> TagTone {
    if let t = meaning(value) { return t }
    if let i = values.filter({ meaning($0) == nil }).firstIndex(of: value) { return .hue(i % tagHues) }
    return .hue(Int(value.utf8.reduce(UInt32(5381)) { $0 &* 33 &+ UInt32($1) } % UInt32(tagHues)))
}

private func meaning(_ value: String) -> TagTone? {
    let words = value.lowercased().split { !$0.isLetter && $0 != "/" }.map(String.init)
    if words.isEmpty { return value.allSatisfy { $0.isWhitespace } ? .quiet : nil }
    guard words.count < 4 else { return nil }
    if words.contains(where: bad.contains) { return .bad }
    if words.contains(where: good.contains) { return words.contains { ["not", "non", "un"].contains($0) } ? .bad : .good }
    return words.contains(where: quiet.contains) ? .quiet : nil
}

/// Whether the values of a column are words out of a short list.
public func isTag(_ c: Column) -> Bool { c.kind == .choice || c.kind == .text && (2...16).contains(c.values.count) && c.values.allSatisfy { $0.count <= 24 && !$0.contains("\n") } }
