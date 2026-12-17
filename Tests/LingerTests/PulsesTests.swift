import AppKit
import LingerCore
import Testing
@testable import Linger

extension Windows {
    /// When a machine is slow, the line at the top says why.
    @MainActor @Suite(.serialized) struct PulsesTests {
        private let r: Rig, far: String
        private static func program(_ id: Int, _ name: String, parent: Int, bytes: Int = 0) -> [String: String] {
            ["far/proc/\(id)/comm": name + "\n", "far/proc/\(id)/io": "read_bytes: \(bytes)\nwrite_bytes: 0\n", "far/proc/\(id)/stat": "\(id) (\(name)) S \(parent)" + String(repeating: " 0", count: 40) + "\n"]
        }
        private static func pressure(_ disk: Double, _ processor: Double = 1) -> [String: String] { ["io": disk, "cpu": processor, "memory": 0].reduce(into: [:]) { $0["far/proc/pressure/" + $1.key] = "some avg10=\($1.value) avg60=0.00 avg300=0.00 total=1\n" } }

        init() async {
            r = Rig(nil, Self.pressure(2).merging(Self.program(30, "claude", parent: 1)) { $1 }.merging(Self.program(31, "grep", parent: 30)) { $1 })
            r.model.pulses.proc = r.home.url.path + "/far/proc"; r.model.pulses.every = 0.1; r.model.isWindowInFront = { true }
            r.helperOnTheMachine(); far = r.model.open(.machine("far")); #expect(await r.ready(far), "\(r.screen(far))")
        }
        private func write(_ files: [String: String]) { for (name, text) in files { try! Data(text.utf8).write(to: r.home.url.appendingPathComponent(name), options: .atomic) } }
        /// A search reads and reads until it is told to stop.
        private func search() -> Task<Void, Never> { write(Self.pressure(45.26)); return Task { var n = 0; while !Task.isCancelled { n += 13_000_000; write(Self.program(31, "grep", parent: 30, bytes: n)); try? await Task.sleep(for: .milliseconds(50)) } } }
        /// How many listen on the machine right now.
        private var listening: Int { Command.run("/usr/bin/pgrep", ["-f", "linger \(r.home.url.path)/far/proc"]).output.split(separator: "\n").count }
        private var top: String { r.words(in: r.main.topLineView).joined(separator: " ") }

        @Test func saysWhyWhileItLasts() async {
            defer { r.end() }; #expect(await r.wait { listening > 0 }); await r.pause(0.5); #expect(r.model.slow == nil && !top.contains("Slow"))
            let s = search(); #expect(await r.wait { r.model.slow == Slow(place: .machine("far"), why: .busy(.disk, by: "Claude’s grep")) }, "\(String(describing: r.model.slow))"); #expect(top.contains("Slow: Claude") && top.contains("grep keeps the disk busy"), "\(top)")
            s.cancel(); write(Self.pressure(3)); #expect(await r.wait { r.model.slow == nil }); #expect(!top.contains("Slow"))
        }
        @Test func listensOnlyWhileSomeoneLooks() async {
            defer { r.end() }; let s = search(); defer { s.cancel() }; #expect(await r.wait { r.model.slow != nil })
            let here = r.model.open(.mac); #expect(await r.wait { listening == 0 && r.model.slow == nil }, "another terminal is in front"); #expect(await r.ready(here))
            r.model.select(far); #expect(await r.wait { r.model.slow != nil }); r.model.isWindowInFront = { false }; #expect(await r.wait { listening == 0 && r.model.slow == nil }, "another app is in front")
            r.model.isWindowInFront = { true }; #expect(await r.wait { listening > 0 }); r.model.close(far); #expect(await r.wait { listening == 0 && r.model.slow == nil }, "the terminal is closed")
        }
        @Test func aSecondTerminalThereGoesOnWithTheSameOne() async {
            defer { r.end() }; #expect(await r.wait { listening > 0 }); let which = Command.run("/usr/bin/pgrep", ["-f", "linger \(r.home.url.path)/far/proc"]).output
            try! Data("0.5".utf8).write(to: r.home.url.appendingPathComponent("slow"))   // It takes a moment until the second one is connected.
            let two = r.model.open(.machine("far")); #expect(await r.ready(two)); await r.pause(0.4); #expect(Command.run("/usr/bin/pgrep", ["-f", "linger \(r.home.url.path)/far/proc"]).output == which)
        }
        @Test func saysWhenNothingComesBack() async {
            defer { r.end() }; #expect(await r.wait { listening > 0 }); await r.pause(0.3); let ids = Command.run("/usr/bin/pgrep", ["-f", "linger \(r.home.url.path)/far/proc"]).output.split(separator: "\n").compactMap { Int32($0) }
            ids.forEach { kill($0, SIGSTOP) }; #expect(await r.wait { r.model.slow?.why == .silent }); #expect(top.contains("No answer right now"), "\(top)")
            ids.forEach { kill($0, SIGCONT) }; #expect(await r.wait { r.model.slow == nil })
        }
        @Test func goesWithTheConnectionAndComesBackWithIt() async {
            defer { r.end() }; r.model.pulses.every = 0.4; let s = search(); defer { s.cancel() }; #expect(await r.wait { r.model.slow != nil })
            // Everything that goes over one connection ends with it.
            write(["down": "", "cut": ""]); Command.run("/usr/bin/pkill", ["-f", "linger \(r.home.url.path)/far/proc"]); #expect(await r.wait { r.controller(far).connection?.isUp == false && r.model.slow == nil }); await r.pause(0.6); #expect(listening == 0)
            try? FileManager.default.removeItem(at: r.home.url.appendingPathComponent("down")); r.controller(far).connection?.hurry(); #expect(await r.wait { r.controller(far).connection?.isUp == true }); #expect(await r.wait(2.5) { listening > 0 }, "and soon")
        }
        /// A machine where it can't listen isn't asked again and again.
        @Test func givesUpForAWhileWhereItCant() async {
            defer { r.end() }; #expect(await r.wait { listening > 0 }); write(["deaf": ""]); Command.run("/usr/bin/pkill", ["-f", "linger \(r.home.url.path)/far/proc"]); await r.pause(1); let tries = r.home.read("asked-pulse")?.count ?? 0; #expect(tries <= 2, "\(tries) tries in a second")
            #expect(r.model.slow == nil)
        }
        /// Right now it matters more than the folder.
        @Test func hasRoomInASmallWindow() async {
            defer { r.end() }; r.model.pulses.every = 60; r.model.pulses.stop(); r.model.rename(far, to: "nightly checks"); r.model.change(far) { $0.folder = "/home/me/services/shop-gateway"; $0.branch = "fix/login-path" }; r.model.slow = Slow(place: .machine("far"), why: .busy(.disk, by: "Claude’s grep"))
            r.window.setContentSize(NSSize(width: 760, height: 420)); await r.pause(0.3); #expect(top.contains("nightly checks") && top.contains("keeps the disk busy"), "\(top)")
            r.window.setContentSize(NSSize(width: 560, height: 420)); await r.pause(0.3); #expect(top.contains("nightly checks") && top.contains("Disk busy"), "\(top)")
            r.window.setContentSize(NSSize(width: 1180, height: 740)); await r.pause(0.3); #expect(top.contains("fix/login-path") && top.contains("shop-gateway") && top.contains("keeps the disk busy"), "\(top)")
        }
        /// Whole names or nothing. Half a name and a lonely sign only look untidy.
        @Test func whatDoesntFitIsLeftOutAsAWhole() async {
            defer { r.end() }; r.model.pulses.every = 60; r.model.pulses.stop(); r.model.rename(far, to: "nightly checks"); r.model.change(far) { $0.folder = "/home/me/services/shop-gateway"; $0.branch = "fix/login-path" }
            for width in stride(from: 1000.0, through: 560, by: -40) {
                r.window.setContentSize(NSSize(width: width, height: 420)); await r.pause(0.15); let words = r.words(in: r.main.topLineView).flatMap { $0.split(separator: " ").map(String.init) }
                #expect(words.contains("nightly") && words.contains("checks"), "\(width): \(words)")
                for w in words where w.contains("/") && !w.contains("fix") && !w.contains("path") { #expect(["/home/me/services/shop-gateway", "/me/services/shop-gateway", "/services/shop-gateway", "/shop-gateway"].contains { w.hasSuffix($0) && w.dropLast($0.count).allSatisfy { ".…".contains($0) } }, "\(width): \(words)") }
                // The sign of a branch reads like a Y.
                #expect(!words.contains { $0.hasPrefix("Y") } || words.contains { $0.contains("fix/") }, "\(width): \(words)")
            }
        }
        @Test func neverMakesAConnectionOfItsOwn() { defer { r.end() }; let a = r.model.machines.listenArguments(r.record(far), "x"); #expect(a.firstIndex(of: "ControlMaster=no")! < a.firstIndex(of: "ControlMaster=auto")! && a.contains("ProxyCommand=false") && a.last == "x" && a.contains("BatchMode=yes"), "\(a)") }
    }
}
