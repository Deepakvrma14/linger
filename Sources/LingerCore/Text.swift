import Foundation

/// Text from a program, made safe to show outside the terminal: no control codes, no invisible or direction-changing characters, one line.
public func plain(_ text: String, limit: Int = 200) -> String {
    var out = "", escape = Escape.none, pendingSpace = false
    for scalar in text.unicodeScalars {
        switch escape {
        case .start:
            switch scalar { case "[": escape = .csi; case "]", "P", "_", "^", "X": escape = .string; default: escape = .none }
            continue
        case .csi:
            if (0x40...0x7e).contains(scalar.value) { escape = .none }
            continue
        case .string:
            if scalar.value == 7 || scalar.value == 0x9c { escape = .none } else if scalar.value == 0x1b { escape = .start }
            continue
        case .none: break
        }
        if scalar.value == 0x1b { escape = .start; continue }
        if scalar.properties.isWhitespace { pendingSpace = !out.isEmpty; continue }
        switch scalar.properties.generalCategory {
        case .control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator: continue
        default: break
        }
        if pendingSpace { out.append(" "); pendingSpace = false }
        out.unicodeScalars.append(scalar)
    }
    return out.count > limit ? out.prefix(max(0, limit - 1)).trimmingCharacters(in: .whitespaces) + "…" : out
}

private enum Escape { case none, start, csi, string }

/// "now", "5m", "3h", "2d"
public func shortTime(_ seconds: Double) -> String {
    switch seconds {
    case ..<60: "now"
    case ..<3600: "\(Int(seconds / 60))m"
    case ..<86400: "\(Int(seconds / 3600))h"
    default: "\(Int(seconds / 86400))d"
    }
}

/// "45s", "1m 35s", "2h 5m"
public func duration(_ seconds: Double) -> String {
    let s = Int(seconds)
    return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" + (s % 60 == 0 ? "" : " \(s % 60)s") : "\(s / 3600)h" + (s / 60 % 60 == 0 ? "" : " \(s / 60 % 60)m")
}

/// A path the way people say it: `~/Code/shop`.
public func shortPath(_ path: String, home: String) -> String {
    if path == home { return "~" }
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}
/// The same path with ever less in front of it, for where there is little room. Every name stays whole.
public func shorterPaths(_ path: String) -> [String] {
    let names = path.split(separator: "/")
    return [path] + names.indices.dropFirst().map { "…/" + names[$0...].joined(separator: "/") }
}
