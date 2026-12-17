import AppKit
import Testing
import LingerCore
@testable import Linger

extension Windows { @MainActor @Suite struct MachinesTests {
    private static let two = "Host a\n  HostName 10.0.0.1\n\nHost b\n"
    /// Linger has been opened with these before.
    private func open(_ config: String = two) async -> Rig {
        let names = SSHConfig.machines(in: config).map { "\"\($0.name)\"" }.joined(separator: ", ")
        let r = Rig(nil, [".ssh/config": config, ".zsh_history": "ssh b\n", "support/machines.json": "{\"format\": \"linger\", \"content\": {\"seen\": [\(names)]}}"]); #expect(await r.wait { !r.model.machineNames.isEmpty }); return r
    }
    private func file(_ r: Rig) -> String { r.home.url.path + "/.ssh/config" }
    private func add(_ text: String, to file: String) { let h = FileHandle(forWritingAtPath: file); _ = try? h?.seekToEnd(); try? h?.write(contentsOf: Data(text.utf8)); try? h?.close() }
    private func atTheSide(_ r: Rig) async -> String { await r.pause(0.15); r.window.contentView!.layoutSubtreeIfNeeded(); return r.words(in: r.main.sidebarView).joined(separator: " ") }

    /// In whatever way it gets into the file, and without going to another app and back.
    @Test func aMachineThatIsAddedIsThereByItself() async {
        let r = await open(), file = file(r); defer { r.end() }; var names: [String] { r.model.machineNames }; #expect(names == ["b", "a"])
        add("\nHost first\n  HostName 10.0.0.9\n", to: file); #expect(await r.wait(3) { names == ["first", "b", "a"] }, "written into it, \(names)")
        let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""; try? (text + "\nHost second\n").write(toFile: file, atomically: true, encoding: .utf8); #expect(await r.wait(3) { names == ["first", "second", "b", "a"] }, "another file in its place, \(names)")
        add("\nHost third\n", to: file); #expect(await r.wait(3) { names.contains("third") }, "and then that one, \(names)")
        try? ("Include config.d/*\n" + text).write(toFile: file, atomically: true, encoding: .utf8); #expect(await r.wait(3) { !names.contains("third") }); r.home.write(".ssh/config.d/work", "Host fourth\n"); #expect(await r.wait(3) { names.contains("fourth") }, "in a file of its own, \(names)")
        add("\nHost fifth\n", to: r.home.url.path + "/.ssh/config.d/work"); #expect(await r.wait(3) { names.contains("fifth") }, "\(names)")
    }
    /// It is read once before it is watched. What comes in between counts, too.
    @Test func nothingIsMissedAtTheStart() async {
        let r = Rig(nil, [".ssh/config": Self.two]); defer { r.end() }; for i in 1...40 { add("\nHost n\(i)\n", to: file(r)); await r.pause(0.002) }; #expect(await r.wait(3) { r.model.machineNames.count == 42 }, "\(r.model.machineNames.count)")
    }
    /// Then nobody can say which ones are new. When the file was changed today, one of them probably is.
    @Test func theVeryFirstTimeAllOfThemCanBeSeenWhenOneIsLikelyNew() async {
        let r = Rig(nil, [".ssh/config": (1...9).map { "Host box-\($0)\n" }.joined()]); defer { r.end() }; #expect(await r.wait { r.model.showsAllMachines && r.model.machineNames.count == 9 } && r.model.newMachines.isEmpty); r.model.machines.showAll(false); let again = r.openAgain(); #expect(await r.wait { again.machineNames.count == 9 }); #expect(!again.showsAllMachines, "only once")
        try? FileManager.default.removeItem(atPath: r.home.url.path + "/support/machines.json"); try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3 * 86400)], ofItemAtPath: file(r)); let late = r.openAgain(); #expect(await r.wait { late.machineNames.count == 9 }); #expect(!late.showsAllMachines)
    }
    @Test func aFileThatComesLaterIsNoticed() async {
        let r = await open(); defer { r.end() }; var names: [String] { r.model.machineNames }; try? FileManager.default.removeItem(atPath: file(r)); #expect(await r.wait(3) { names.isEmpty }, "\(names)"); r.home.write(".ssh/config", "Host b\nHost c\n"); #expect(await r.wait(3) { names == ["c", "b"] }, "\(names)")
    }
    @Test func staysNewUntilItIsOpenedAlsoAfterARestart() async {
        let r = await open(); defer { r.end() }; var names: [String] { r.model.machineNames }; add("\nHost c\n", to: file(r)); #expect(await r.wait(3) { names.first == "c" && r.model.newMachines == ["c"] }); let again = r.openAgain(); #expect(await r.wait { again.machineNames == ["c", "b", "a"] && again.newMachines == ["c"] }, "\(again.machineNames)")
        r.model.openMachine("c"); #expect(await r.wait { r.model.newMachines.isEmpty }); r.model.openMachine("a"); r.model.openMachine("a"); #expect(await r.wait { names.first == "a" && names.count == 3 }, "those that are opened here count as used, \(names)")
    }
    @Test func theSidebarShowsWhatIsNewAndReadsAgainWhenAsked() async {
        let r = await open((1...9).map { "Host box-\($0)\n" }.joined()); defer { r.end() }; var words = await atTheSide(r); #expect(words.contains("Connect") && words.contains("box-5") && !words.contains("box-6") && words.contains("All 9 machines"), "\(words)")
        r.model.machines.sync(); #expect(await r.wait { r.model.showsAllMachines }); words = await atTheSide(r); #expect(words.contains("box-6") && words.contains("box-9") && words.contains("Fewer") && !words.contains("new"), "whoever asks is looking for one, \(words)")
        r.model.tab = .chats; r.model.tab = .terminals; #expect(await atTheSide(r).contains("Fewer"), "it stays like that"); let again = r.openAgain(); #expect(again.showsAllMachines); r.model.machines.showAll(false)
        add("\nHost latest\n", to: file(r)); #expect(await r.wait(3) { r.model.newMachines == ["latest"] }); words = await atTheSide(r); let side = r.main.sidebarView; #expect(words.contains("box-5") && !words.contains("box-6") && words.contains("10 machines"), "it takes nobody's place, \(words)")
        if let name = r.place(of: "latest", in: side), let mark = r.place(of: "new", in: side), let next = r.place(of: "box-1", in: side) { #expect(abs(name.midY - mark.midY) < 5 && name.midY < next.midY) } else { Issue.record("\(words)") }
        r.model.machines.sync(); await r.pause(0.3); #expect(!r.model.showsAllMachines, "it can be seen already")
    }
} }
