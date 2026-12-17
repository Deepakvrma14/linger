import Foundation
import Testing
@testable import LingerCore

@Suite struct HandoverTests {
    @Test func knowsLinksToTheMachineItself() {
        func there(_ s: String) -> String? { OwnAddress(s).map { "\($0.port) \($0.url(local: 5180).absoluteString)" } }
        #expect(there("http://localhost:5173/") == "5173 http://localhost:5180/")
        #expect(there("http://localhost:5173/a/b?c=d#e") == "5173 http://localhost:5180/a/b?c=d#e")
        #expect(there("http://127.0.0.1:8000") == "8000 http://127.0.0.1:5180")
        #expect(there("http://0.0.0.0:8080/x") == "8080 http://localhost:5180/x", "that one can't be opened in a browser")
        #expect(there("http://[::1]:3000/") == "3000 http://localhost:5180/" && there("http://[::]:3000/") == "3000 http://localhost:5180/")
        #expect(there("https://localhost/x") == "443 https://localhost:5180/x" && there("http://app.localhost/x") == "80 http://app.localhost:5180/x")
        #expect(there("localhost:3000/x") == "3000 http://localhost:5180/x")
        for other in ["https://example.com:5173/", "http://10.0.0.4:5173", "file:///etc/hosts", "/var/log/x", "localhost", "http://localhost.evil.com/", "http://notlocalhost:1/", "ftp://localhost/", "", "localhost:abc"] { #expect(there(other) == nil, "\(other)") }
    }
    @Test func fileNamesThatNeedNoQuotes() {
        #expect(fileNameForMachine("Screenshot 2026-12-17 at 1.02.03\u{202f}AM.png") == "Screenshot-2026-12-17-at-1.02.03-AM.png")
        #expect(fileNameForMachine("über  $(rm -rf ~)'\".txt") == "über-rm-rf.txt")
        #expect(fileNameForMachine("-rf") == "rf" && fileNameForMachine(".env") == "env" && fileNameForMachine("../../x") == "x" && fileNameForMachine("///") == "file" && fileNameForMachine("🎉.png") == "file.png")
        let long = fileNameForMachine(String(repeating: "a", count: 300) + ".jpeg"); #expect(long.count <= 100 && long.hasSuffix(".jpeg"))
        #expect(fileNameForMachine(String(repeating: "ü🎉", count: 300) + ".jpeg").utf8.count < 200, "a machine counts bytes, not letters")
    }
    @Test func pathsAreEscapedTheWayTerminalDoes() {
        #expect(escapedPath("/a/b.png") == "/a/b.png" && escapedPath("/My Files/it's (1).png") == "/My\\ Files/it\\'s\\ \\(1\\).png" && escapedPath("/ü/$x") == "/ü/\\$x")
    }
    @Test func pastedPicturesAreKeptForAWhile() throws {
        let f = FileManager.default, folder = f.temporaryDirectory.appendingPathComponent("linger-\(UUID().uuidString)"), now = Date()
        try f.createDirectory(at: folder.appendingPathComponent("folder"), withIntermediateDirectories: true); defer { try? f.removeItem(at: folder) }
        for (name, age) in [("old.png", 31.0), ("new.png", 29.0)] {
            f.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data([1]))
            try f.setAttributes([.modificationDate: now - age * 86_400], ofItemAtPath: folder.appendingPathComponent(name).path)
        }
        try f.setAttributes([.modificationDate: now - 99 * 86_400], ofItemAtPath: folder.appendingPathComponent("folder").path)
        forgetFiles(in: folder, before: now - 30 * 86_400)
        #expect(try f.contentsOfDirectory(atPath: folder.path).sorted() == ["folder", "new.png"])
        forgetFiles(in: folder.appendingPathComponent("not there"), before: now)
    }
}
