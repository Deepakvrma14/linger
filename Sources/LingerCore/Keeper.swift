import Foundation

/// Where Linger keeps its things. `LINGER_HOME` moves all of them, for tests.
public struct Folders: Sendable {
    /// `~/.linger`: running terminals, connections, hooks and the keeper.
    public let dot: URL
    /// The list of terminals, settings, learned commands, saved output.
    public let support: URL
    /// Pictures that were pasted into a terminal, and needed to be files for that.
    public var pictures: URL { support.appendingPathComponent("pictures") }
    /// The one file meant to be edited by hand: the databases.
    public let config: URL

    public init(dot: URL, support: URL, config: URL) { self.dot = dot; self.support = support; self.config = config }

    /// Everything below one folder.
    public init(home: URL) { self.init(dot: home.appendingPathComponent("dot"), support: home.appendingPathComponent("support"), config: home.appendingPathComponent("config")) }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let moved = environment["LINGER_HOME"], !moved.isEmpty { self.init(home: URL(fileURLWithPath: moved)); return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.init(dot: home.appendingPathComponent(".linger"), support: home.appendingPathComponent("Library/Application Support/Linger"), config: home.appendingPathComponent(".config/linger"))
    }
}

/// A terminal that runs, whether anyone is looking at it or not.
public struct Running: Equatable, Sendable {
    public var id: String
    public var pid: Int32
    public var viewers = 0
    public var created: Date?
    public var folder: String?
    public init(id: String, pid: Int32, viewers: Int = 0, created: Date? = nil, folder: String? = nil) { self.id = id; self.pid = pid; self.viewers = viewers; self.created = created; self.folder = folder }

    /// Reads the keeper's list: one per line, `key=value` separated by tabs.
    static func list(_ text: String) -> [Running] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            var values: [String: String] = [:]
            for part in line.split(separator: "\t") {
                let pair = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1).map(String.init)
                if pair.count == 2 { values[pair[0]] = pair[1] }
            }
            guard let id = values["name"], let pid = values["pid"].flatMap({ Int32($0) }) else { return nil }
            return Running(id: id, pid: pid, viewers: values["clients"].flatMap { Int($0) } ?? 0, created: values["created"].flatMap { Double($0) }.map(Date.init(timeIntervalSince1970:)),
                           folder: values["cwd"].flatMap { URL(string: $0)?.path(percentEncoded: false) })
        }
    }
}

/// Keeps shells running when the window, the app or the connection goes away. The work is done by the bundled `zmx`.
public struct Keeper: Sendable {
    public let program: String
    public let folder: String
    public init(program: String, folder: String) { self.program = program; self.folder = folder }

    public static let version = "1.0.2"

    /// No shortcut may take a key away from the programs inside.
    public var environment: [String: String] { ["ZMX_DIR": folder, "ZMX_NO_DETACH_KEY": "1"] }

    /// Opens a terminal, or goes back to it when it is already running.
    public func attach(_ id: String, _ command: [String]) -> [String] { ["attach", id] + command }

    @discardableResult
    private func ask(_ arguments: [String]) -> Command.Result {
        Command.run(program, arguments, environment: ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ZMX_") }.merging(environment) { $1 })
    }

    public func running() -> [Running] { Running.list(ask(["list"]).output) }
    /// `seconds`: how long it may take until it's there at all. One that has only just been opened would stay behind otherwise, with nobody to see it.
    public func end(_ id: String, within seconds: Double = 0) {
        let last = Date().addingTimeInterval(seconds); var pause = 0.04
        while !ask(["kill", id]).worked, Date() < last { Thread.sleep(forTimeInterval: pause); pause *= 1.5 }
        try? FileManager.default.removeItem(atPath: log(id))
    }
    private func log(_ id: String) -> String { folder + "/logs/\(id).log" }
    /// Throws away what was noted about terminals that are gone.
    public func tidyUp(keeping ids: Set<String>) {
        let manager = FileManager.default
        for file in (try? manager.contentsOfDirectory(atPath: folder + "/logs")) ?? [] where file.hasSuffix(".log") {
            let id = String(file.dropLast(4)), size = (try? manager.attributesOfItem(atPath: log(id))[.size] as? Int) ?? 0
            if id == "zmx" ? size > 1_000_000 : !ids.contains(id) { try? manager.removeItem(atPath: log(id)) }
        }
    }

    /// Puts the keeper and the hooks in a place that doesn't move when the app does.
    public static func install(from resources: URL, into folders: Folders, version: String = version) throws -> Keeper {
        let manager = FileManager.default, bin = folders.dot.appendingPathComponent("bin"), shell = folders.dot.appendingPathComponent("shell")
        for folder in [folders.dot, bin, shell.appendingPathComponent("zsh"), folders.dot.appendingPathComponent("sessions"), folders.dot.appendingPathComponent("ssh")] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let program = bin.appendingPathComponent("zmx-\(version)"), new = resources.appendingPathComponent("zmx")
        if !manager.contentsEqual(atPath: program.path, andPath: new.path) {
            let part = bin.appendingPathComponent(".new-\(getpid())")
            try? manager.removeItem(at: part)
            try manager.copyItem(at: new, to: part)
            chmod(part.path, 0o755)
            guard rename(part.path, program.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        for name in ["hooks.zsh", "hooks.bash", "zsh/.zshenv", "psqlrc"] {
            guard let data = try? Data(contentsOf: resources.appendingPathComponent("shell/\(name)")) else { continue }
            let target = shell.appendingPathComponent(name)
            if (try? Data(contentsOf: target)) != data { try writePrivately(data, to: target) }
        }
        return Keeper(program: program.path, folder: folders.dot.appendingPathComponent("sessions").path)
    }
}

extension Workspace {
    /// Matches the list with what really runs. Returns the terminals that are no longer running, for example after a restart of the Mac.
    public mutating func bringTogether(with running: [Running], now: Date) -> [String] {
        let ours = running.filter { r in r.id.count == 8 && r.id.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) } && r.id != quick?.id }
        for r in ours where self[r.id] == nil {
            var record = TerminalRecord(id: r.id, place: .mac, created: r.created ?? now)
            record.folder = r.folder
            add(record)
        }
        return terminals.filter { t in if case .machine = t.place { false } else { !running.contains { $0.id == t.id } } }.map(\.id)
    }
}
