import Foundation
import Testing
@testable import LingerCore

@Suite struct EnvironmentTests {
    private let app = ["HOME": "/Users/me", "USER": "me", "LOGNAME": "me", "SHELL": "/bin/zsh", "TMPDIR": "/t", "SSH_AUTH_SOCK": "/s", "PATH": "/secret/bin", "CLAUDE_CODE": "1", "ZMX_SESSION": "x", "LINGER_HOME": "/x", "TERM_PROGRAM": "Apple_Terminal", "XPC_FLAGS": "0"]

    @Test func startsFromACleanLogin() {
        let e = loginEnvironment(from: app, language: "en", region: "IN", exists: { $0 == "en_IN.UTF-8" })
        #expect(e["HOME"] == "/Users/me" && e["SSH_AUTH_SOCK"] == "/s" && e["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(e["TERM"] == "xterm-256color" && e["COLORTERM"] == "truecolor" && e["TERM_PROGRAM"] == "Linger" && e["LANG"] == "en_IN.UTF-8")
        #expect(e["CLAUDE_CODE"] == nil && e["ZMX_SESSION"] == nil && e["LINGER_HOME"] == nil && e["XPC_FLAGS"] == nil)
    }
    @Test func unknownLanguagesFallBack() {
        #expect(loginEnvironment(from: app, language: "en", region: "XX", exists: { _ in false })["LANG"] == "en_US.UTF-8")
    }
    @Test func secretsDifferPerTerminalAndCanBeFoundAgain() {
        let a = Secret(Data(repeating: 1, count: 32)), b = Secret(Data(repeating: 2, count: 32))
        #expect(a.token(for: "abcd2345") == a.token(for: "abcd2345") && a.token(for: "abcd2345").count == 24)
        #expect(a.token(for: "abcd2345") != a.token(for: "abcd2346") && a.token(for: "abcd2345") != b.token(for: "abcd2345"))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("linger-secret-\(UUID())/secret"); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let made = Secret.kept(in: file); #expect(Secret.kept(in: file).token(for: "x") == made.token(for: "x") && made.token(for: "x") != a.token(for: "x"))
        #expect(try! FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }
}
