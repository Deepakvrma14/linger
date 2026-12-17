import Foundation

/// A link a program on a machine printed for its own use, such as http://localhost:5173. On this Mac it would lead nowhere.
public struct OwnAddress: Equatable, Sendable {
    public let port: Int
    private let parts: URLComponents

    public init?(_ link: String) {
        let hasScheme = link.range(of: "://") != nil
        guard var c = URLComponents(string: hasScheme ? link : "http://" + link), c.scheme == "http" || c.scheme == "https", let host = c.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return nil }
        let isAny = ["0.0.0.0", "::", "::1"].contains(host)
        guard isAny || host == "localhost" || host.hasSuffix(".localhost") || (host.hasPrefix("127.") && host.allSatisfy { $0.isNumber || $0 == "." }) else { return nil }
        // Without a scheme, only a port makes it a link.
        guard let port = c.port ?? (hasScheme ? (c.scheme == "https" ? 443 : 80) : nil), (1...65535).contains(port) else { return nil }
        if isAny { c.host = "localhost" }
        self.port = port; parts = c
    }

    /// Whether a text is nothing but a link.
    public static func isLink(_ s: String) -> Bool { !s.contains(where: \.isWhitespace) && URLComponents(string: s)?.host?.isEmpty == false }

    /// The same link, for a port on this Mac that leads there.
    public func url(local: Int) -> URL { var c = parts; c.port = local; return c.url! }
}

/// A name that is safe in any shell without quotes, and still recognisable.
public func fileNameForMachine(_ name: String) -> String {
    func clean(_ s: String, _ most: Int) -> String {
        var r = signs(of: s).reduce(into: "") { r, c in
            if c.isLetter || c.isNumber || "._".contains(c) { r.append(c) } else if r.last != "-" { r.append("-") }
        }.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        while r.utf8.count > most { r.removeLast() }
        return r
    }
    let last = (name.split(separator: "/").last.map(String.init) ?? "") as NSString
    let start = clean(last.deletingPathExtension, 80), end = clean(last.pathExtension, 16)
    return (start.isEmpty ? "file" : start) + (end.isEmpty ? "" : "." + end)
}

/// A path as Terminal types it for you when you drop a file. Claude knows that form too.
public func escapedPath(_ path: String) -> String {
    signs(of: path).reduce(into: "") { if !($1.isLetter || $1.isNumber || "/._-+=:@%,".contains($1)) { $0.append("\\") }; $0.append($1) }
}

/// Throws away the files of a folder that are older than that. Folders in it stay.
public func forgetFiles(in folder: URL, before date: Date) {
    for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey])) ?? [] {
        guard let v = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]), v.isRegularFile == true, let changed = v.contentModificationDate, changed < date else { continue }
        try? FileManager.default.removeItem(at: file)
    }
}

extension MachineScript {
    /// Stores what comes in as a file of its own, and says where. A file that is there already stays as it is.
    public static func receive(_ name: String) -> String {
        wrap("""
        umask 077; D="$HOME/\(folder)/files"; mkdir -p "$D" || exit 1; T="$D/.part-$$"; \
        cat > "$T" || { rm -f "$T"; exit 1; }; \
        case "$1" in ?*.*) B="${1%.*}"; E=".${1##*.}";; *) B="$1"; E=;; esac; I=1; F="$D/$1"; \
        while [ -e "$F" ] && ! cmp -s "$T" "$F"; do I=$((I+1)); F="$D/$B-$I$E"; done; \
        mv -f "$T" "$F" && printf "%s\\n" "$F"
        """, [name])
    }
}
