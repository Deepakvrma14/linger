import Foundation

/// Where a terminal runs.
public enum Place: Hashable, Codable, Sendable {
    case mac
    /// The name used in `ssh <name>`.
    case machine(String)
    case databases

    public var title: String {
        switch self { case .mac: "This Mac"; case .machine(let name): name; case .databases: "Databases" }
    }
}

/// What a terminal is doing.
public enum Activity: Codable, Hashable, Sendable {
    case atPrompt
    /// An ordinary command.
    case running
    /// A chat is open and has nothing new.
    case chatReady
    case working(String?)
    case needsYou(Question)
    /// Finished since it was last looked at.
    case done(String?)
    case failed(String?)
    case ended

    public var isWaiting: Bool { question != nil }
    public var question: Question? { if case .needsYou(let q) = self { q } else { nil } }
    /// News nobody has seen yet.
    public var isNews: Bool { switch self { case .done, .failed: true; default: false } }
    /// Something would be interrupted by closing the terminal.
    public var isBusy: Bool { switch self { case .running, .working, .needsYou: true; default: false } }
}

/// Something that waits until its terminal can take it.
public struct LinedUp: Codable, Hashable, Sendable {
    public var text: String
    /// Words for Claude never go to a shell, whatever happens in between.
    public var isForClaude: Bool
    public init(_ text: String, isForClaude: Bool) { self.text = text; self.isForClaude = isForClaude }
}

/// Everything known about one terminal, kept across restarts.
public struct TerminalRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var place: Place
    /// Extra parts of a typed ssh command, such as `-p 2222`.
    public var sshArguments: [String] = []
    public var ownName: String?
    public var folder: String?
    /// Home folder on a machine, to know when a terminal isn't anywhere in particular.
    public var remoteHome: String?
    public var branch: String?
    /// Its machine has been reached at least once.
    public var wasConnected = false
    /// A program there keeps it running, also without a connection.
    public var isKept = false
    /// The command that is running, as it was typed.
    public var command: String?
    /// It can be run again as it is. Not when it held a secret or was too long to be kept.
    public var isCommandWhole = true
    /// The last one worth mentioning, to recognise an idle terminal by.
    public var lastCommand: String?
    /// Nil when it ended while nobody was listening.
    public var lastCommandEnded: Date?
    /// What a chat is about, in its own words.
    public var topic: String?
    /// Claude is open in it.
    public var inChat = false
    /// Claude reports by itself here. If not, its title and screen have to do.
    public var hasStatus = false
    /// The conversation that can be resumed.
    public var chat: String?
    public var database: String?
    /// For a database that is read-only at first.
    public var allowsChanges: Bool?
    /// This connection began read-only, whatever the file says by now.
    public var startedCareful = false
    /// The port on this Mac that leads to the database, when it is behind a machine. psql keeps using the same one.
    public var port: Int?
    /// Messages or commands that wait until the terminal can take them.
    public var linedUp: [LinedUp] = []
    /// A message that was begun in the composer. Whom it is for is settled with the first letter.
    public var draft: LinedUp?
    /// How many things went on behind the last prompt, running or stopped.
    public var jobs = 0
    public var activity = Activity.atPrompt
    /// When the activity began.
    public var since: Date
    /// Something happened here that hasn't been looked at.
    public var isUnseen = false
    public var created: Date

    public init(id: String = TerminalRecord.newID(), place: Place, created: Date = Date()) { self.id = id; self.place = place; self.created = created; since = created }

    public static func newID() -> String { String((0..<8).map { _ in "abcdefghijkmnpqrstuvwxyz23456789".randomElement()! }) }

    public var hasFailed: Bool { if case .failed = activity { true } else { false } }
    public mutating func write(_ text: String) { draft = text.isEmpty ? nil : LinedUp(text, isForClaude: draft?.isForClaude ?? isChat) }
    /// The first of them that may go to what is open here now.
    public var nextLinedUp: Int? { linedUp.firstIndex { $0.isForClaude == isChat } }
    public var isChat: Bool { inChat || (activity != .atPrompt && activity != .ended && command.map { CommandName($0).isClaude } ?? false) }
}

/// The program a command line starts, without `sudo`, variables and paths.
struct CommandName {
    let name: String
    /// With its folder, as it was typed.
    let word: String
    init(_ line: String) {
        var words = line.split(separator: " ").map(String.init)[...], wrapper: String?
        while let first = words.first {
            if ["sudo", "command", "exec", "env", "nohup", "time"].contains(first) { wrapper = wrapper ?? first }
            else if wrapper != nil, first.hasPrefix("-") { if ["-u", "-g", "-h", "-p"].contains(first) { words.removeFirst() } }
            else if !first.contains("=") || first.hasPrefix("-") { break }
            words = words.dropFirst()
        }
        word = words.first ?? wrapper ?? ""
        name = word.split(separator: "/").last.map(String.init) ?? word
    }
    var isClaude: Bool { name == "claude" }
    var isLookingAround: Bool { ["", "ls", "ll", "la", "cd", "pwd", "clear", "cat", "exit", "history", "echo", "which", "man", "lcear", "open"].contains(name) }
}

extension TerminalRecord: CustomStringConvertible {
    public var description: String { "\(id) \(place.title) \(activity)" }

    /// The folder in one word, or nil when the terminal is at home or nowhere in particular.
    func folderName(home: String) -> String? {
        guard let folder, folder != "/", folder != (place == .mac ? home : remoteHome ?? ""), let last = folder.split(separator: "/").last else { return nil }
        return plain(String(last), limit: 60)
    }

    /// What people call this terminal. It stays the same whatever runs, so that eyes can learn it.
    public func name(home: String) -> String {
        if let ownName, !ownName.isEmpty { return ownName }
        if let database { return database }
        if isChat, let topic, !topic.isEmpty { return topic }
        return folderName(home: home) ?? (place == .mac ? "Home" : place.title)
    }

    /// The second line: what is going on, in a few words.
    public func sentence(now: Date, home: String) -> String {
        let ago = shortTime(now.timeIntervalSince(since)), when = ago == "now" ? "just now" : "\(ago) ago"
        let runs = isChat ? nil : command.map { plain($0, limit: 80) }
        let said: String
        switch activity {
        case .atPrompt:
            if let lastCommand {
                guard let lastCommandEnded else { return plain(lastCommand, limit: 80) }
                let passed = shortTime(now.timeIntervalSince(lastCommandEnded))
                return "\(plain(lastCommand, limit: 80)), \(passed == "now" ? "just now" : "\(passed) ago")"
            }
            return folder.map { shortPath($0, home: place == .mac ? home : remoteHome ?? "") } ?? (place == .mac ? "~" : wasConnected ? "connected" : "connecting…")
        case .needsYou(let question): return question.phrase
        case .running: return (runs ?? "running") + (ago == "now" ? "" : ", \(ago)")
        case .working(let what): said = what.flatMap { $0.isEmpty ? nil : $0 } ?? (ago == "now" ? "working" : "working for \(ago)")
        case .chatReady: said = "ready"
        case .done(let took): if let runs { return (took == nil ? "done meanwhile: " : "done \(when): ") + runs }; said = "done \(when)"
        case .failed: if let runs { return "failed \(when): \(runs)" }; said = "failed \(when)"
        case .ended: said = "ended"
        }
        guard let folderName = folderName(home: home), folderName != name(home: home) else { return said == "ready" ? "Claude is ready" : said }
        return "\(folderName): \(said)"
    }

    /// For the moment it ends: who, and what about it.
    public func news(name: String) -> (who: String, what: String) {
        let detail: String?, verb: String
        switch activity { case .failed(let code): verb = "failed"; detail = code; case .done(let time): verb = "is done"; detail = time.map { "took \($0)" }; default: verb = "is done"; detail = nil }
        guard !isChat, let command else { return (name, verb) }
        return (plain(command, limit: 60), "\(verb) in \(name)" + (detail.map { ", \($0)" } ?? ""))
    }
}
