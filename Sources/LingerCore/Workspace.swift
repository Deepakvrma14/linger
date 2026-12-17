import Foundation

/// All terminals, in the order they are listed, plus the ones closed lately.
public struct Workspace: Codable, Equatable, Sendable {
    public struct Closed: Codable, Equatable, Sendable { public var record: TerminalRecord; public var at: Date }
    public struct Group: Equatable, Sendable { public let place: Place; public let terminals: [TerminalRecord] }

    public private(set) var terminals: [TerminalRecord] = []
    public private(set) var closed: [Closed] = []
    public var selected: String?
    /// Shown next to the selected one.
    public var beside: [String] = []
    /// The quick terminal. Known like any other, but not in the list until it is kept.
    public var quick: TerminalRecord?
    /// Closed while their machine was out of reach. They are ended there at the next connection.
    public var leftovers: [String: [String]] = [:]
    public static let closedLimit = 30

    public init() {}

    public subscript(id: String) -> TerminalRecord? { terminals.first { $0.id == id } ?? (quick?.id == id ? quick : nil) }

    public mutating func add(_ record: TerminalRecord) { terminals.removeAll { $0.id == record.id }; terminals.append(record) }

    public mutating func change(_ id: String, _ body: (inout TerminalRecord) -> Void) {
        if let i = terminals.firstIndex(where: { $0.id == id }) { body(&terminals[i]) } else if quick?.id == id { body(&quick!) }
    }

    public mutating func keepQuick() { if let quick { self.quick = nil; add(quick) } }

    /// This Mac first, then machines in the order they were first used, then databases.
    public var groups: [Group] {
        var places: [Place] = []
        for t in terminals where !places.contains(t.place) { places.append(t.place) }
        func rank(_ p: Place) -> Int { switch p { case .mac: 0; case .machine: 1; case .databases: 2 } }
        let sorted = places.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        return sorted.map { place in Group(place: place, terminals: terminals.filter { $0.place == place }) }
    }

    /// What each terminal is called. Two in one place never have the same name, unless you gave it to both.
    public func names(home: String) -> [String: String] {
        var names: [String: String] = [:]
        for group in groups {
            var taken = Set(group.terminals.compactMap(\.ownName).filter { !$0.isEmpty })
            for t in group.terminals {
                let name = t.name(home: home)
                if let own = t.ownName, !own.isEmpty { names[t.id] = own; continue }
                var free = name, n = 2
                while taken.contains(free) { free = "\(name) \(n)"; n += 1 }
                taken.insert(free); names[t.id] = free
            }
        }
        return names
    }

    /// As listed from top to bottom.
    public var inOrder: [TerminalRecord] { groups.flatMap(\.terminals) }

    /// Puts a terminal before another one of the same place, or last.
    public mutating func move(_ id: String, before other: String?) {
        guard let record = self[id], id != other else { return }
        if let other { guard self[other]?.place == record.place else { return } }
        terminals.removeAll { $0.id == id }
        terminals.insert(record, at: other.flatMap { o in terminals.firstIndex { $0.id == o } } ?? terminals.count)
    }

    /// Removes a terminal and says which one to show instead.
    public mutating func close(_ id: String, at now: Date) -> String? {
        if quick?.id == id { quick = nil; return selected }
        let order = inOrder
        guard let i = order.firstIndex(where: { $0.id == id }) else { return selected }
        let sameGroup = { (j: Int) in order.indices.contains(j) && order[j].place == order[i].place }
        let next = sameGroup(i + 1) ? i + 1 : sameGroup(i - 1) ? i - 1 : order.indices.contains(i + 1) ? i + 1 : i - 1
        terminals.removeAll { $0.id == id }
        beside.removeAll { $0 == id }
        closed.insert(Closed(record: order[i], at: now), at: 0)
        closed = Array(closed.prefix(Self.closedLimit))
        return order.indices.contains(next) ? order[next].id : nil
    }

    public mutating func takeLastClosed() -> TerminalRecord? { closed.isEmpty ? nil : closed.removeFirst().record }
    public mutating func takeClosed(_ id: String) -> TerminalRecord? { closed.firstIndex { $0.record.id == id }.map { closed.remove(at: $0).record } }
}

// MARK: Reading old or half-broken files

extension Workspace {
    enum CodingKeys: String, CodingKey { case terminals, closed, selected, beside, quick, leftovers }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        terminals = try c.decode([Lossy<TerminalRecord>].self, forKey: .terminals).compactMap(\.value)
        closed = (try? c.decode([Lossy<Closed>].self, forKey: .closed).compactMap(\.value)) ?? []
        selected = try? c.decode(String.self, forKey: .selected)
        beside = (try? c.decode([String].self, forKey: .beside)) ?? []
        quick = try? c.decode(TerminalRecord.self, forKey: .quick)
        leftovers = (try? c.decode([String: [String]].self, forKey: .leftovers)) ?? [:]
    }
}

extension TerminalRecord {
    enum CodingKeys: String, CodingKey {
        case id, place, sshArguments, ownName, folder, remoteHome, branch, command, isCommandWhole, lastCommand, lastCommandEnded, wasConnected, isKept, topic, inChat, chat, database, allowsChanges, startedCareful, port, linedUp, draft, jobs, activity, since, isUnseen, created
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), place: try c.decode(Place.self, forKey: .place), created: (try? c.decode(Date.self, forKey: .created)) ?? Date())
        sshArguments = (try? c.decode([String].self, forKey: .sshArguments)) ?? []
        ownName = try? c.decode(String.self, forKey: .ownName)
        folder = try? c.decode(String.self, forKey: .folder)
        remoteHome = try? c.decode(String.self, forKey: .remoteHome)
        branch = try? c.decode(String.self, forKey: .branch)
        wasConnected = (try? c.decode(Bool.self, forKey: .wasConnected)) ?? false
        isKept = (try? c.decode(Bool.self, forKey: .isKept)) ?? false
        command = try? c.decode(String.self, forKey: .command)
        isCommandWhole = (try? c.decode(Bool.self, forKey: .isCommandWhole)) ?? true
        lastCommand = try? c.decode(String.self, forKey: .lastCommand)
        lastCommandEnded = try? c.decode(Date.self, forKey: .lastCommandEnded)
        topic = try? c.decode(String.self, forKey: .topic)
        inChat = (try? c.decode(Bool.self, forKey: .inChat)) ?? false
        chat = try? c.decode(String.self, forKey: .chat)
        database = try? c.decode(String.self, forKey: .database)
        allowsChanges = try? c.decode(Bool.self, forKey: .allowsChanges)
        startedCareful = (try? c.decode(Bool.self, forKey: .startedCareful)) ?? false
        port = try? c.decode(Int.self, forKey: .port)
        linedUp = (try? c.decode([LinedUp].self, forKey: .linedUp)) ?? []
        draft = try? c.decode(LinedUp.self, forKey: .draft)
        jobs = (try? c.decode(Int.self, forKey: .jobs)) ?? 0
        activity = (try? c.decode(Activity.self, forKey: .activity)) ?? .atPrompt
        since = (try? c.decode(Date.self, forKey: .since)) ?? created
        isUnseen = (try? c.decode(Bool.self, forKey: .isUnseen)) ?? false
    }
}

/// An item of a list that may be unreadable without spoiling the others.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

/// A value kept in one private file. A file that can't be read is set aside, never overwritten.
public struct JSONFile<Value: Codable>: Sendable where Value: Sendable {
    public let file: URL
    let empty: Value
    public init(_ file: URL, empty: Value) { self.file = file; self.empty = empty }

    private struct Envelope: Codable { var format = "linger"; var content: Value }

    public func load() -> Value {
        guard let data = try? Data(contentsOf: file) else { return empty }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.format == "linger" { return envelope.content }
        let name = file.deletingPathExtension().lastPathComponent
        var aside = file.deletingLastPathComponent().appendingPathComponent("\(name)-damaged.json"), n = 2
        while FileManager.default.fileExists(atPath: aside.path) { aside = file.deletingLastPathComponent().appendingPathComponent("\(name)-damaged \(n).json"); n += 1 }
        try? FileManager.default.moveItem(at: file, to: aside)
        return empty
    }

    public func save(_ value: Value) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try writePrivately(try encoder.encode(Envelope(content: value)), to: file)
    }
}

/// Writes a file only its owner can read, all at once. Makes the folder when needed.
public func writePrivately(_ data: Data, to file: URL) throws {
    let manager = FileManager.default, folder = file.deletingLastPathComponent()
    if !manager.fileExists(atPath: folder.path) { try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
    let new = folder.appendingPathComponent(".\(file.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).new")
    guard manager.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
    if rename(new.path, file.path) != 0 { try? manager.removeItem(at: new); throw CocoaError(.fileWriteUnknown) }
}
