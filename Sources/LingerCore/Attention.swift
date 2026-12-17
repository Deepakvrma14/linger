import Foundation

/// Decides what the top line says about terminals you aren't looking at.
public struct Attention: Sendable {
    public enum Line: Equatable, Sendable {
        case calm
        /// `place` of `of` waiting, oldest first.
        case needsYou(TerminalRecord, Question, place: Int, of: Int)
        case finished(TerminalRecord)
    }
    static let finishedFor = 12.0

    /// Terminals on machines that can't be reached right now. They ask again once they are back.
    public var away: Set<String> = []
    /// When those began to wait that were put aside. The same question an hour later is a new one.
    private var later: [String: Date] = [:]
    private var seen: [String: Date] = [:]
    private var origin: String?
    private var visited: Set<String> = []

    public init() {}

    /// Everyone who waits, the longest waiting first.
    public func waiting(_ w: Workspace) -> [TerminalRecord] { all(w).filter { $0.activity.isWaiting && !away.contains($0.id) }.sorted { $0.since < $1.since } }
    /// The quick terminal can be out of sight while something goes on in it.
    private func all(_ w: Workspace) -> [TerminalRecord] { w.terminals + [w.quick].compactMap(\.self) }

    private func news(_ w: Workspace) -> [TerminalRecord] { all(w).filter { $0.activity.isNews && $0.isUnseen }.sorted { $0.since < $1.since } }

    public func line(_ w: Workspace, visible: Set<String>, now: Date) -> Line {
        let open = waiting(w).filter { !visible.contains($0.id) && later[$0.id] != $0.since }
        if let first = open.first, let question = first.activity.question { return .needsYou(first, question, place: 1, of: open.count) }
        if let t = fresh(w, visible, now).last { return .finished(t) }
        return .calm
    }

    private func fresh(_ w: Workspace, _ visible: Set<String>, _ now: Date) -> [TerminalRecord] {
        news(w).filter { !visible.contains($0.id) && seen[$0.id] != $0.since && now.timeIntervalSince($0.since) < Self.finishedFor }
    }

    /// When the line changes without anything happening.
    public func nextChange(_ w: Workspace, visible: Set<String>, now: Date) -> Date? { fresh(w, visible, now).map { $0.since.addingTimeInterval(Self.finishedFor) }.min() }

    /// Puts one question aside. It stays marked in the list.
    public mutating func later(_ t: TerminalRecord) { later[t.id] = t.since }
    public mutating func seen(_ t: TerminalRecord) { seen[t.id] = t.since }

    /// The next terminal that wants something, then what finished, then back to where the round began.
    public mutating func jump(_ w: Workspace, from current: String?) -> String? {
        if let current { visited.insert(current) }
        if let next = (waiting(w) + news(w)).first(where: { !visited.contains($0.id) }) {
            if origin == nil { origin = current }
            return next.id
        }
        defer { endRound() }
        return origin.flatMap { $0 != current && w[$0] != nil ? $0 : nil }
    }

    /// Going somewhere by hand ends the round.
    public mutating func endRound() { origin = nil; visited = [] }
}
