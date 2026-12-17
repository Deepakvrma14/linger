import CryptoKit
import Foundation

/// What runs on a machine. Each script is one argument for `ssh` and works in any login shell.
public enum MachineScript {
    /// Everything on a machine lives in this one folder. Tests use another name.
    public static let folder = ProcessInfo.processInfo.environment["LINGER_REMOTE"] ?? ".linger"
    static let start = "L=\"$HOME/\(folder)\"; Z=\"$L/bin/zmx-\(Keeper.version)\"; export ZMX_DIR=\"$L/sessions\" ZMX_NO_DETACH_KEY=1; "

    static func wrap(_ script: String, _ arguments: [String] = []) -> String { "exec sh -c " + (["'" + script.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'", "linger"] + arguments.map(shellQuoted)).joined(separator: " ") }

    /// Opens a terminal that stays when the connection goes, or goes back to it. Without the helper it is an ordinary login.
    /// `isKept`: the helper there has it. Should the helper be in trouble, nothing else may take its place.
    ///
    /// After a silent loss, the old view still hangs there and is in charge: the helper would leave out Control-C, Escape and the arrow keys of the new one.
    /// So whoever still watches is sent away. That sends away everyone who has connected by then, so it has to be over before the new view connects.
    public static func open(id: String, token: String, folder: String?, machine: String, isKept: Bool) -> String {
        wrap(start + """
        S="${SHELL:-/bin/sh}"; \
        q() { printf %s "$1" | sed "s/%/%25/g; s/;/%3B/g"; }; \
        say() { printf "\\033]6973;%s;%s\\007" "\(token)" "$1"; }; \
        [ -n "$1" ] && cd "$1" 2>/dev/null || cd; \
        export COLORTERM=truecolor TERM_PROGRAM=Linger LINGER=1 LINGER_MACHINE="$2" LINGER_TOKEN=\(token) LINGER_HOOKS="$L/shell"; \
        if [ -x "$Z" ] && ! R=$("$Z" list 2>&1); then \
        say "trouble;$(q "$(printf %s "$R" | head -n 1 | cut -c 1-200)")"; \
        [ -n "$3" ] && exit 1; \
        elif [ -x "$Z" ]; then \
        D=; while :; do \
        case "$R" in *"name=\(id)"*) A=back;; *) A=new; break;; esac; \
        printf "%s\\n" "$R" | grep -q "name=\(id).pid=[0-9]*.clients=0" && break; \
        N=$(date +%s); \
        if [ -z "$D" ]; then D=$((N+20)); ZMX_SESSION=\(id) "$Z" detach >/dev/null 2>&1; \
        elif [ "$N" -ge "$D" ]; then exit 255; \
        else sleep 0.05 2>/dev/null || sleep 1; fi; \
        X=$("$Z" list 2>/dev/null) && R=$X; \
        done; \
        say "link;$A;$(cat "$L/version" 2>/dev/null);$(q "$HOME");$(q "$S");$(q "$PWD")"; \
        printf "\\033c\\033[3J"; \
        case "$S" in \
        */bash) [ -r "$L/shell/hooks.bash" ] && exec "$Z" attach \(id) "$S" --rcfile "$L/shell/hooks.bash" -i;; \
        */zsh) [ -r "$L/shell/zsh/.zshenv" ] && export LINGER_ZDOTDIR="$ZDOTDIR" ZDOTDIR="$L/shell/zsh";; \
        esac; \
        exec "$Z" attach \(id) "$S" -l; \
        fi; \
        say "nohelper;$(uname -sm);$(q "$HOME");$(q "$S")"; \
        exec "$S" -l
        """, [folder ?? "", machine, isKept ? "kept" : ""])
    }

    /// One running terminal per line.
    public static let running = wrap(start + "[ -x \"$Z\" ] && \"$Z\" list")
    public static func end(_ ids: [String]) -> String { wrap(start + "for i in \"$@\"; do \"$Z\" kill \"$i\" >/dev/null 2>&1; rm -f \"$ZMX_DIR/logs/$i.log\"; done; true", ids) }
    /// Ends every terminal there and takes the helper away again. Files that were dropped there stay.
    public static let remove = wrap(start + "if [ -x \"$Z\" ]; then \"$Z\" list --short 2>/dev/null | while read -r i; do \"$Z\" kill \"$i\" >/dev/null 2>&1; done; fi; rm -rf \"$L/bin\" \"$L/shell\" \"$L/sessions\" \"$L/version\" \"$L\"/new.*; rmdir \"$L/files\" \"$L\" 2>/dev/null; true")
}

/// The helper for machines: the program that keeps terminals running, and the shell hooks.
public struct HelperPayload: Sendable {
    /// Changes whenever any part of it does.
    public let version: String
    public let script: String
    /// The program, compressed, for the script's input.
    public let input: Data

    /// `program`: as it is, or already compressed.
    public init(resources: URL, program: Data) throws {
        let files = try ["hooks.bash", "hooks.zsh", "zsh/.zshenv"].map { try String(contentsOf: resources.appendingPathComponent("shell/\($0)"), encoding: .utf8) }
        input = program
        version = Keeper.version + "-" + SHA256.hash(data: Data(files.joined().utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        let isPacked = program.starts(with: [0x1f, 0x8b])
        script = MachineScript.wrap("""
        set -e; umask 077; L="$HOME/\(MachineScript.folder)"; N="$L/new.$$"; V="$1"; P="$L/bin/zmx-\(Keeper.version)"; \
        mkdir -p "$L/bin" "$L/shell/zsh" "$L/sessions" "$L/files"; chmod 700 "$L"; mkdir "$N"; trap "rm -rf \\"$N\\"" EXIT; \
        \(isPacked ? "gzip -dc > \"$N/zmx\"" : "cat > \"$N/zmx\"; [ \"$(wc -c < \"$N/zmx\")\" -eq \(program.count) ]"); chmod 755 "$N/zmx"; "$N/zmx" version >/dev/null; \
        [ -x "$P" ] && cmp -s "$N/zmx" "$P" || mv -f "$N/zmx" "$P"; \
        printf %s "$2" > "$N/b"; printf %s "$3" > "$N/z"; printf %s "$4" > "$N/e"; \
        mv -f "$N/b" "$L/shell/hooks.bash"; mv -f "$N/z" "$L/shell/hooks.zsh"; mv -f "$N/e" "$L/shell/zsh/.zshenv"; \
        echo "$V" > "$N/v"; mv -f "$N/v" "$L/version"
        """, [version] + files)
    }

    /// For a machine that calls itself `system` ("Linux x86_64"), or nil when there is no helper for its kind.
    public static func make(for system: String, resources: URL) throws -> HelperPayload? {
        let name: String
        switch system.lowercased() {
        case "linux x86_64", "linux amd64": name = "machines/zmx-\(Keeper.version)-linux-x86_64.gz"
        case "linux aarch64", "linux arm64": name = "machines/zmx-\(Keeper.version)-linux-aarch64.gz"
        case "darwin arm64", "darwin x86_64": name = "zmx"
        default: return nil
        }
        return try HelperPayload(resources: resources, program: Data(contentsOf: resources.appendingPathComponent(name)))
    }
}
