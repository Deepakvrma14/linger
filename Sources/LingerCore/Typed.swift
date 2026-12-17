import Foundation

/// The command being typed, read up to the cursor.
public struct Typed: Equatable, Sendable {
    /// The words of the command the cursor is in, without quotes. The last one is still being typed and may be empty.
    public private(set) var words: [String] = [""]
    /// The last word as it was written, with its quotes and backslashes.
    public private(set) var raw = ""
    /// The quote the last word is still inside of.
    public private(set) var quote: Character?
    /// What comes next is a file, because of a `>` or `<` before it.
    public private(set) var isFile = false

    public var command: String { words[0] }
    public var word: String { words[words.count - 1] }

    public init(_ line: String) {
        var done: [String] = [], word = "", isEscaped = false, hasWord = false
        func finish() { if hasWord { done.append(word); isFile = false }; word = ""; raw = ""; hasWord = false }
        for c in line {
            if isEscaped { word.append(c); raw.append(c); isEscaped = false; continue }
            if let q = quote {
                raw.append(c)
                if c == q { quote = nil } else if c == "\\", q == "\"" { isEscaped = true } else { word.append(c) }
                continue
            }
            switch c {
            case "\\": isEscaped = true; hasWord = true; raw.append(c)
            case "'", "\"": quote = c; hasWord = true; raw.append(c)
            case " ", "\t": finish()
            case "|", "&", ";", "\n", "(", ")", "`":
                // "2>&1" is one redirect, not the end of a command.
                if c == "&", isFile, !hasWord { hasWord = true; continue }
                finish(); done = []; isFile = false
            case ">", "<":
                if hasWord, word.allSatisfy(\.isNumber) { word = ""; raw = ""; hasWord = false }
                finish(); isFile = true
            default: word.append(c); raw.append(c); hasWord = true
            }
        }
        words = Self.withoutWrappers(done + [word])
    }

    /// `PORT=3000 sudo npm run` is about npm.
    private static func withoutWrappers(_ words: [String]) -> [String] {
        var rest = words[...]
        while rest.count > 1, let first = rest.first {
            if let equals = first.firstIndex(of: "="), equals > first.startIndex, first[..<equals].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) { rest = rest.dropFirst(); continue }
            guard ["sudo", "time", "nohup", "command", "exec", "env", "caffeinate"].contains(first) else { break }
            var after = rest.dropFirst()
            while after.count > 1, let flag = after.first, flag.hasPrefix("-") { after = after.dropFirst(["-u", "-g", "-h", "-p"].contains(flag) && after.count > 2 ? 2 : 1) }
            if after.first?.hasPrefix("-") == true { break }
            rest = after
        }
        return Array(rest)
    }
}

/// A command the way it may be kept and shown: as it is, or only the name of its program when it holds a secret or was typed with a space in front.
/// Nil when nothing is left to call it by. `isWhole`: it can be run again like this. The shell hooks end what they had to cut with "…".
public func presentable(_ line: String) -> (text: String?, isWhole: Bool) {
    guard let first = line.first else { return (nil, false) }
    guard first.isWhitespace || looksSecret(line) else { return (line, !line.hasSuffix("…")) }
    let program = CommandName(line)
    return (program.word.range(of: #"^[\w./~+-]+$"#, options: .regularExpression) != nil && !looksSecret(program.word) ? program.name : nil, false)
}

/// Lines like this are never remembered or offered again.
public func looksSecret(_ line: String) -> Bool {
    let all = NSRange(line.startIndex..., in: line)
    if secretShapes.contains(where: { $0.firstMatch(in: line, range: all) != nil }) { return true }
    // A long run of capitals, small letters and digits is a key. Names and checksums don't mix all three.
    return line.split { !($0.isASCII && ($0.isLetter || $0.isNumber || "+_=-".contains($0))) }.contains { run in
        run.count >= 24 && run.contains(where: \.isUppercase) && run.contains(where: \.isLowercase) && run.filter(\.isNumber).count >= 2
    }
}

private let secretShapes: [NSRegularExpression] = [
    #"(?i)(pass(word|wd|phrase)?|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|credentials?|authorization)[a-z0-9_]*["']?\s*[=:]\s*\S"#,
    #"(?i)--?(pass(word|wd|phrase)?|(\w+-)?token|(\w+-)?secret|api-?key)[= ]\s*\S"#,
    #"\w+://[^/\s:@]*:[^/\s@]+@"#, #"://[^/\s:@]{20,}@"#, #"\b[A-Z][A-Z0-9_]*_(KEY|PAT|PWD|PASS|AUTH|CREDS?)\s*=\s*\S"#,
    #"(?i)\baws\s+configure\s+set\s+\S*(secret|token|key)\S*\s+\S"#, #"\b(docker|podman|helm|nerdctl|skopeo|buildah|crane|oras)\b.*\blogin\b.*\s-p\s*\S"#, #"\b(mongo\w*|snowsql|cqlsh|influx)\b.*\s-p\s*\S"#,
    #"\bvault\s+(login|write|kv\s+(put|patch))\s+\S"#, #"(?i)\bsecrets?\s+(set|put|add|create|import)\s+\S"#, #"\bconfig:set\b"#, #"\b(echo|printf)\b.*\|.*(-stdin|--with-token|\blogin\b)"#,
    #"\bldap\w+\b.*\s-w\s*\S"#, #"\bsqlcmd\b.*\s-P\s*\S"#, #"\bsmbclient\b.*%\S"#, #"\bsqlplus\s+(-\S+\s+)*\S+/\S"#, #"\bbw\s+(unlock|login)\s+\S"#,
    #"\b(mysql\w*|mariadb|7z)\b.*\s-p\S"#, #"\bsshpass\b"#, #"\b(curl|wget|http)\b.*\s(-u|--user)\s*\S+:\S"#, #"\bredis-cli\b.*\s-a\s*\S"#, #"\bopenssl\b.*\s-(k|K|pass|passin|passout)\s"#,
    #"\|\s*sudo\s+(-\S+\s+)*-S\b"#, #"\bcreate\s+secret\b"#, #"\bhtpasswd\b.*\s-\w*b"#, #"\bssh-keygen\b.*\s-N\s*\S"#,
    #"AKIA[0-9A-Z]{12,}|gh[pousr]_\w{20,}|github_pat_\w+|glpat-[\w-]{10,}|xox[abprs]-|\bsk-[\w-]{10,}|\beyJ[\w-]{10,}\.|npm_\w{20,}|AIza[\w-]{30,}|\b[rsp]k_(live|test)_\w+|-----BEGIN"#,
].map { try! NSRegularExpression(pattern: $0) }
