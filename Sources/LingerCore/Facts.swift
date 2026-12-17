import Foundation

/// What is in a folder, for suggestions.
public struct FolderFacts: Sendable {
    public var items: [Surroundings.Item] = []
    /// The latest first. Nil outside of a git project.
    public var branches: [String]?
    /// Nil when no package.json is near.
    public var scripts: [(name: String, text: String)]?

    /// Reads what `MachineScript.look` printed.
    public init(_ output: String) {
        for (name, lines) in parts(output) {
            switch name {
            case "items": items = lines.map { Surroundings.Item(name: $0.hasSuffix("/") ? String($0.dropLast()) : $0, isFolder: $0.hasSuffix("/")) }
            case "branches":
                var found: [String] = []
                for line in lines {
                    if line.hasPrefix("refs/heads/") { found.append(String(line.dropFirst(11))) }
                    // `git checkout name` finds a branch that is only on the server by itself.
                    else if line.hasPrefix("refs/remotes/"), let slash = line.dropFirst(13).firstIndex(of: "/"), case let name = String(line[line.index(after: slash)...]), name != "HEAD", !lines.contains("refs/heads/" + name) { found.append(name) }
                }
                if !found.isEmpty { var seen: Set<String> = []; branches = found.filter { seen.insert($0).inserted } }
            case "package":
                let json = try? JSONSerialization.jsonObject(with: Data(lines.joined(separator: "\n").utf8)) as? [String: Any]
                if let all = json?["scripts"] as? [String: String], !all.isEmpty { scripts = all.sorted { $0.key < $1.key }.map { (plain($0.key, limit: 80), plain($0.value, limit: 80)) } }
            default: break
            }
        }
    }
}

/// What a machine can do, for suggestions.
public struct MachineFacts: Sendable {
    public var commands: Set<String> = []
    /// Your own first.
    public var services: [String] = []
    public var history: [(command: String, at: Date?)] = []

    /// Reads what `MachineScript.learn` printed.
    public init(_ output: String) {
        for (name, lines) in parts(output) {
            switch name {
            case "commands": commands = Set(lines)
            case "services": services = lines
            case "history": history = shellHistory(Data(lines.joined(separator: "\n").utf8)).filter { !$0.command.contains("\u{fffd}") }
            default: break
            }
        }
    }
}

/// The output of the scripts below comes in parts, each with its name on a line after a mark nothing else prints.
func parts(_ output: String) -> [(String, [String])] {
    output.components(separatedBy: "\u{1e}").dropFirst().map { part in
        let lines = part.split(whereSeparator: \.isNewline).map(String.init)
        return (lines.first ?? "", Array(lines.dropFirst()))
    }
}

extension MachineScript {
    static let part = "p() { printf '\\036%s\\n' \"$1\"; }; "

    /// Only reads: what is in a folder, its branches and its scripts.
    public static func look(_ folder: String) -> String {
        wrap(part + """
        cd -- "$1" 2>/dev/null || exit 0; p items; ls -1ApL 2>/dev/null | head -n 3000; \
        p branches; git for-each-ref --sort=-committerdate --count=400 "--format=%(refname)" refs/heads refs/remotes 2>/dev/null; \
        p package; d=$PWD; while [ -n "$d" ] && [ ! -r "$d/package.json" ]; do d=${d%/*}; done; [ -n "$d" ] && head -c 300000 "$d/package.json"; true
        """, [folder])
    }

    /// Only reads: which commands and services there are, and what you ran there before.
    public static let learn = wrap(part + """
    PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin:$HOME/.local/bin:$HOME/bin"; \
    p commands; { bash -c "compgen -c" 2>/dev/null || { IFS=:; for d in $PATH; do ls -1 "$d" 2>/dev/null; done; }; } | sort -u | head -n 12000; \
    p services; { ls -1 /etc/systemd/system 2>/dev/null; systemctl list-unit-files --type=service --no-legend --no-pager 2>/dev/null; } | sed -n "s/^\\([^ @]*\\)\\.service.*/\\1/p" | awk "!seen[\\$0]++" | head -n 600; \
    p history; for f in "$HOME/.bash_history" "$HOME/.zsh_history"; do [ -r "$f" ] && tail -n 3000 "$f"; done; true
    """)
}
