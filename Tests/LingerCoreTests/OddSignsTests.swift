import Foundation
import Testing
@testable import LingerCore

/// Byte by byte. Swift calls two texts equal that only look the same.
private func same(_ a: String?, _ b: String?) -> Bool { a.map { Array($0.utf8) } == b.map { Array($0.utf8) } }
private struct Exact: Hashable { let bytes: [UInt8]; init(_ s: String) { bytes = Array(s.utf8) } }

/// For Swift, an apostrophe with an accent on it is one letter, and so is a semicolon behind certain letters of other scripts. For a shell and a database they are two signs, and the first or second one of them does something.
/// Names of files and values are what others have chosen, so every one of these has to arrive as what it is.
@Suite struct OddSignsTests {
    private static let signs = "'\"\\$`;&|<>()[]{}*?!#~^% =\t"
    /// An accent behind the sign, and letters and signs that take in whatever comes after them.
    static let names: [String] = signs.unicodeScalars.flatMap { s in ["\(s)\u{301}", "\u{d4e}\(s)", "\u{600}\(s)", "\u{110bd}\(s)", "\(s)\u{200d}", "\(s)\u{fe0f}"].map { "a\($0)b" } } + [signs, "a'\u{301}; echo no; '\u{301}b", "\u{d4e}; echo no", "\u{d4e}'; echo no; \u{d4e}'", "'\u{301}", "\u{600}'", "\\\u{301}", "\u{600}\\"]

    /// Written behind `printf %s`, it has to come out again just like that, and nothing else.
    /// What isn't taken for a name does something, such as writing a file. In this folder, nothing can be written.
    private func comesOut(_ written: String, of shell: String) -> String { Command.run(shell, (shell.hasSuffix("zsh") ? ["-f"] : []) + ["-c", "printf %s " + written], folder: "/var/empty").output }
    /// Many of them at once, because starting a shell takes a moment.
    private func wrong(_ names: [String], _ shell: String, _ write: (String) -> String) -> [String] {
        let out = comesOut(names.map(write).joined(separator: " @ "), of: shell)
        return same(out, names.joined(separator: "@")) ? [] : names.filter { !same(comesOut(write($0), of: shell), $0) }.map { $0.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ") }
    }

    @Test(arguments: ["/bin/sh", "/bin/zsh", "/bin/bash"]) func areOneWordForAShell(_ shell: String) {
        let quoted = wrong(Self.names, shell, shellQuoted); #expect(quoted.isEmpty, "\(quoted.count) of \(Self.names.count) in quotes: \(quoted.prefix(6))")
        let escaped = wrong(Self.names, shell, escapedPath); #expect(escaped.isEmpty, "\(escaped.count) of \(Self.names.count) escaped: \(escaped.prefix(6))")
    }
    /// On a machine, a file gets a name without any of them.
    @Test func areLeftOutOfNamesOnAMachine() {
        for n in Self.names + Self.names.map({ "x." + $0 }) { let all = fileNameForMachine(n).unicodeScalars; #expect(all.allSatisfy { !$0.isASCII || "._-".unicodeScalars.contains($0) || $0.properties.isAlphabetic || $0.properties.numericType != nil }, "\(all.map { String($0.value, radix: 16) })") }
        #expect(fileNameForMachine("Zoe\u{308} \u{928}\u{93f}.png") == "Zoe\u{308}-\u{928}\u{93f}.png", "letters of every script stay whole")
    }
    /// The server gets exactly this text, and reads it back as exactly this.
    @Test func areOneValueForADatabase() {
        for n in Self.names {
            for (written, kind) in [(sqlText(n), SQLToken.Kind.text), (sqlName(n), .name)] { let t = SQLText(written).tokens; #expect(t.count == 1 && t[0].kind == kind && same(unquoted(written), n), "\(written.debugDescription) → \(t.count), \(String(describing: unquoted(written)))") }
            let both = SQLText(sqlText(n) + "," + sqlText(n)).tokens; #expect(both.count == 3 && both[0].kind == .text && both[2].kind == .text)
        }
        #expect(same(unquoted("$\u{301}$"), nil) && same(unquoted("$$\u{301}a$$"), "\u{301}a") && same(unquoted("E'\\'\u{301}\\\\\u{301}\\n\u{301}'"), "'\u{301}\\\u{301}\n\u{301}"), "\(String(describing: unquoted("$$\u{301}a$$")))")
    }
    /// What others have called their files is offered at the prompt as one word.
    @Test func areOneWordWhenSuggested() {
        for (begun, end) in [("cat z", ""), ("cat 'z", "'"), ("cat \"z", "\"")] {
            // The only file there is stands behind the cursor in grey.
            let offered = Self.names.filter { !holdsKeys($0) }.compactMap { n -> (name: String, word: String)? in
                var s = Surroundings(place: "mac", folder: "/w", home: "/h"); s.list = { _ in [Surroundings.Item(name: "z" + n, isFolder: false)] }
                let rest = Suggester(log: CommandLog(), around: s, now: Date()).suggest(begun).ghost; return rest.isEmpty ? nil : ("z" + n, begun.dropFirst(4) + rest + end)
            }
            #expect(offered.count > (end == "" ? 150 : 100), "\(begun): only \(offered.count) of \(Self.names.count)")
            let words = Dictionary(offered.map { (Exact($0.name), $0.word) }, uniquingKeysWith: { a, _ in a }), bad = wrong(offered.map(\.name), "/bin/zsh") { words[Exact($0)]! }; #expect(bad.isEmpty, "\(begun): \(bad.count), \(bad.prefix(5))")
        }
    }
    /// A table with them in it can be read again by whatever it is pasted into.
    @Test func areOneValueInATable() {
        for s in ["\"", ",", "\n", "\r", "\t"] { for n in ["a\(s)\u{301}b", "a\u{d4e}\(s)b"] {
            let csv = asCSV(nil, [[n, "x"]]), table = asTable(nil, [[n, "x"]]); #expect(csv.utf8.first == 34 || !s.unicodeScalars.contains { "\",\n\r".unicodeScalars.contains($0) }, "\(csv.debugDescription)"); #expect(table.utf8.first == 34 || s == ",", "\(table.debugDescription)")
            #expect(s != "\"" || csv.utf8.count == n.utf8.count + 3 + 2 + 1 && table.utf8.count == n.utf8.count + 3 + 2, "\(csv.debugDescription)")
        } }
    }
}
