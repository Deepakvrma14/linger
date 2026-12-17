import Foundation
import LingerCore
import SwiftTerm

/// A real program in a real pseudo terminal, without a window.
final class TestTerminal: TerminalDelegate, LocalProcessDelegate, @unchecked Sendable {
    private var terminal: Terminal!
    private var process: LocalProcess!
    private var watch: TerminalOscObservation?
    private let lock = NSLock()
    private var _events: [ShellEvent] = []
    private var _exit: Int32??
    static let token = "t0ken"

    init(_ executable: String, _ arguments: [String] = [], name: String? = nil, environment: [String: String], folder: String, cols: Int = 90, rows: Int = 24) {
        terminal = Terminal(delegate: self, options: TerminalOptions(cols: cols, rows: rows, scrollback: 2000))
        watch = terminal.observeOscEvents(codes: ShellEvent.codes) { [weak self] e in
            guard let self, let event = ShellEvent(code: e.code, payload: String(decoding: e.payload, as: UTF8.self), token: Self.token) else { return }
            lock.withLock { self._events.append(event) }
        }
        process = LocalProcess(delegate: self, dispatchQueue: DispatchQueue(label: "test-terminal"))
        process.startProcess(executable: executable, args: arguments, environment: environment.map { "\($0)=\($1)" }, execName: name, currentDirectory: folder)
    }

    deinit { process.terminate() }

    var events: [ShellEvent] { lock.withLock { _events } }
    var screen: String { terminal.contentSnapshot(region: .all).rows.map(\.text).joined(separator: "\n") }
    var typed: PromptInput? { terminal.terminalLock.withLock { terminal.promptInput() } }
    var exit: Int32?? { lock.withLock { _exit } }

    func type(_ text: String) { process.send(data: Array(text.utf8)[...]) }
    func kill() { process.terminate() }

    /// What the app does after going back to a running terminal: one row less and back again. The shell redraws its prompt, with its marks.
    func nudge() {
        var size = getWindowSize(); size.ws_row -= 1; _ = process.updateWindowSize(&size)
        usleep(30_000)
        size.ws_row += 1; _ = process.updateWindowSize(&size)
    }

    /// Waits until something is true. Returns whether it became true.
    func wait(_ seconds: Double = 8, for condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if condition() { return true }; usleep(10_000) }
        return condition()
    }
    func waitForPrompt(_ number: Int = 1) -> Bool { wait { self.events.filter { if case .at = $0 { true } else { false } }.count >= number && self.typed != nil } }

    func send(source: Terminal, data: ArraySlice<UInt8>) { process.send(data: data) }
    func processTerminated(_ source: LocalProcess, exitCode: Int32?) { lock.withLock { _exit = .some(exitCode) } }
    func dataReceived(slice: ArraySlice<UInt8>) { terminal.terminalLock.withLock { terminal.feed(buffer: slice) } }
    func getWindowSize() -> winsize { winsize(ws_row: UInt16(terminal.rows), ws_col: UInt16(terminal.cols), ws_xpixel: 0, ws_ypixel: 0) }
}

/// A throw-away home folder with its own dotfiles and fake programs.
struct TestHome {
    let url: URL
    static let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static var resources: URL { project.appendingPathComponent("Resources") }

    /// What a run that was stopped half-way has left behind.
    private static let tidied: Void = {
        let tmp = URL(fileURLWithPath: "/private/tmp"), manager = FileManager.default
        for f in (try? manager.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where f.lastPathComponent.hasPrefix("lgt-") {
            guard let at = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, at < Date(timeIntervalSinceNow: -900) else { continue }
            for s in ["s", "far/.linger/sessions"] where manager.fileExists(atPath: f.path + "/" + s) { let k = Keeper(program: Keeper.unpacked, folder: f.path + "/" + s); k.running().forEach { k.end($0.id) } }
            try? manager.removeItem(at: f)
        }
        // Something is sometimes still saved after a folder has been removed, so they all go once more at the very end.
        atexit { TestHome.made.remove() }
    }()
    private final class Made: @unchecked Sendable { private let lock = NSLock(); private var all: [URL] = []; func add(_ u: URL) { lock.withLock { all.append(u) } }; func remove() { lock.withLock { all.forEach { try? FileManager.default.removeItem(at: $0) } } } }
    private static let made = Made()

    init(_ files: [String: String] = [:]) {
        _ = Self.tidied
        // Short, because sockets live below it and their paths may have at most 103 characters.
        let url = URL(fileURLWithPath: "/private/tmp/lgt-\(UInt32.random(in: 0...0xFFFFFF))"); self.url = url
        Self.made.add(url)
        // macOS puts its own folders first in PATH for login shells. The fake programs have to win.
        write(".zprofile", "PATH=$HOME/bin:$PATH\n")
        for (name, text) in files { write(name, text) }
    }
    func write(_ name: String, _ text: String) {
        let file = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: file, atomically: true, encoding: .utf8)
        if name.hasPrefix("bin/") { chmod(file.path, 0o755) }
    }
    func read(_ name: String) -> String? { try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8) }
    func remove() { try? FileManager.default.removeItem(at: url) }

    var environment: [String: String] {
        ["HOME": url.path, "USER": "tester", "LOGNAME": "tester", "SHELL": "/bin/zsh", "TERM": "xterm-256color", "LANG": "en_US.UTF-8",
         "PATH": url.path + "/bin:/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory(), "BASH_SILENCE_DEPRECATION_WARNING": "1"]
    }
}
