import Foundation

/// The shells Linger can add its hooks to. Any other shell still works, only without folder, command and typing information.
public enum Shell: String, Sendable {
    case zsh, bash

    public init?(path: String) { self.init(rawValue: path.split(separator: "/").last.map(String.init) ?? "") }

    public func arguments(hooks: String) -> [String] {
        switch self { case .zsh: ["-l"]; case .bash: ["--rcfile", hooks + "/hooks.bash", "-i"] }
    }

    public func environment(hooks: URL, token: String, zdotdir: String?) -> [String: String] {
        var e = ["LINGER_TOKEN": token, "LINGER_HOOKS": hooks.path]
        if self == .zsh {
            e["ZDOTDIR"] = hooks.appendingPathComponent("zsh").path
            e["LINGER_ZDOTDIR"] = zdotdir ?? ""
        }
        return e
    }
}

/// What a machine says when a terminal there is opened.
public struct Arrival: Equatable, Sendable {
    /// The terminal was just started. Otherwise it has been running all along.
    public var isNew: Bool
    public var helper, home, shell, folder: String
    public init(isNew: Bool, helper: String, home: String, shell: String, folder: String) { self.isNew = isNew; self.helper = helper; self.home = home; self.shell = shell; self.folder = folder }
}

/// What the hooks in a shell report.
public enum ShellEvent: Equatable, Sendable {
    /// A prompt is shown in this folder. `jobs`: how many things go on behind it, running or stopped.
    case at(folder: String, branch: String?, jobs: Int = 0)
    case started(String)
    /// The same, but the shell isn't sure: it left the line out of its history, and the one before it may be another.
    case startedMaybe(String)
    case ended(Int)
    /// Someone typed `ssh name`.
    case ssh([String])
    /// A terminal on a machine is up. `isNew`: nothing was running there yet.
    case connected(Arrival)
    /// A machine without the helper.
    case noHelper(system: String, home: String)
    /// The helper is there but can't do its work, and says why.
    case helperFails(String)
    /// A connection to a database is there. `true`: it can only read, as the database itself says.
    case readOnly(Bool)

    public static let code = 6973
    public static let codes: Set<Int> = [code]

    /// Nil unless it carries the secret of this terminal, so printed text can't pretend to be a message.
    public init?(code: Int, payload: String, token: String) {
        var parts = payload.split(separator: ";", omittingEmptySubsequences: false).map { $0.removingPercentEncoding ?? String($0) }
        guard code == Self.code, !token.isEmpty, parts.count >= 2, parts.removeFirst() == token else { return nil }
        let kind = parts.removeFirst()
        func part(_ i: Int) -> String? { parts.indices.contains(i) && !parts[i].isEmpty ? parts[i] : nil }
        switch kind {
        case "at": guard let folder = part(0) else { return nil }; self = .at(folder: folder, branch: part(1), jobs: part(2).flatMap { Int($0) } ?? 0)
        case "run" where part(1) == "?": self = .startedMaybe(part(0) ?? "")
        case "run": guard let text = part(0) else { return nil }; self = .started(text)
        case "end": guard let code = part(0).flatMap({ Int($0) }) else { return nil }; self = .ended(code)
        case "ssh": guard part(0) != nil else { return nil }; self = .ssh(parts)
        case "link": guard let state = part(0) else { return nil }; self = .connected(Arrival(isNew: state != "back", helper: part(1) ?? "", home: part(2) ?? "", shell: part(3) ?? "", folder: part(4) ?? ""))
        case "readonly": self = .readOnly(part(0) == "on")
        case "trouble": self = .helperFails(part(0) ?? "")
        case "nohelper": self = .noHelper(system: part(0) ?? "", home: part(1) ?? "")
        default: return nil
        }
    }

    /// Whether a terminal there may say this. What follows `ssh` can name a program to run on this Mac, and everybody who works on a machine can find out the secret of a terminal there.
    public func isAllowed(from place: Place) -> Bool { if case .ssh = self { place == .mac } else { true } }
}
