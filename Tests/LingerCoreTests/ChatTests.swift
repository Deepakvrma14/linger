import Foundation
import Testing
@testable import LingerCore

@Suite struct OpenChatTests {
    private func folder(_ files: [String: String]) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("linger-chats-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, text) in files { try! text.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        return url
    }

    @Test func readsWhatClaudeNotesAboutItself() {
        let url = folder([
            "10.json": #"{"pid":10,"sessionId":"2b82c31e-dc9a-4614-bd12-3ffbfaf510a0","cwd":"/Users/me/shop","name":"Fix login","status":"idle"}"#,
            "11.json": #"{"pid":11,"sessionId":"x; rm -rf ~","cwd":"/"}"#, "12.json": "{half", "10.key": "secret",
        ]); defer { try? FileManager.default.removeItem(at: url) }
        #expect(OpenChat.all(in: url) == [OpenChat(pid: 10, id: "2b82c31e-dc9a-4614-bd12-3ffbfaf510a0", folder: "/Users/me/shop")], "an id is typed into a shell later, so it must look like one")
        #expect(OpenChat.all(in: url.appendingPathComponent("nope")).isEmpty)
    }

    @Test func eachBelongsToTheTerminalWhoseShellStartedIt() {
        let parents: [Int32: Int32] = [10: 5, 5: 4, 4: 1, 20: 10, 30: 1, 40: 41, 41: 40]
        let chats = [20, 10, 30, 40].map { OpenChat(pid: $0, id: "id\($0)", folder: "/") }
        let found = OpenChat.byTerminal(chats, shells: [4: "a", 99: "b"], parent: { parents[$0] })
        #expect(found.mapValues(\.id) == ["a": "id10"], "a chat opened from within another one is not the terminal's own; loops end")
    }

    @Test func knowsTheRealParent() {
        #expect(parentProcess(of: getpid()) == getppid() && parentProcess(of: 1) == nil && parentProcess(of: 999_999) == nil)
    }
}
