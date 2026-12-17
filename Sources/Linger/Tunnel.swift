import Darwin
import Foundation
import LingerCore

/// A way from a port on this Mac to one that only a machine can reach. Like the terminals, it goes on while Linger is closed, and it opens again by itself after a break.
@MainActor final class Tunnel {
    enum State: Equatable { case opening, open, failed(String) }
    private let way: Way
    private unowned let model: Model
    /// The port on this Mac. It stays the same, because programs are talking to it.
    private(set) var local: Int
    private(set) var state = State.opening
    private var pid: pid_t = 0, watch: DispatchSourceProcess?, policy = Reconnect(), retry: DispatchWorkItem?, isStopped = false, isChecking = false, refusals = 0
    private var waiting: [CheckedContinuation<State, Never>] = []
    private static var taken: Set<Int> = []

    init(_ way: Way, model: Model, wish: Int) { self.way = way; self.model = model; local = wish }

    private var socket: String { model.machines.socketFolder + "/" + way.name(local: local) }

    func start() {
        retry?.cancel(); retry = nil; state = .opening
        Task {
            if pid == 0, let there = way.local(in: model.tunnels.names) {
                let mine = local; local = there
                // Unless the app ended before the port was there.
                if let pid = await running(socket) { if !isStopped, !isPortFree(there) { up(pid); return }; kill(pid, SIGTERM); if isStopped { return } }
                try? FileManager.default.removeItem(atPath: socket); local = mine
            }
            guard !isStopped else { return }
            Self.taken.remove(local)
            guard let port = (local..<min(local + 80, 65000)).first(where: { !Self.taken.contains($0) && isPortFree($0) }) else { settle(.failed("No free port on this Mac.")); return }
            local = port; Self.taken.insert(port)
            let log = socket + ".log", socket = socket
            try? FileManager.default.removeItem(atPath: log)
            let a = model.machines.tunnelArguments(way, socket: socket, log: log), environment = model.environment
            // ssh comes back once the connection is there, and goes on without us. Nothing may be left that it could write to.
            let r = await Self.run("/bin/sh", ["-c", "exec \"$@\" >/dev/null 2>&1", "linger", model.ssh] + a, environment, seconds: 30)
            guard r.worked, let pid = await running(socket) else { if !isStopped { ended() }; return }
            let isLeading = await Self.run(model.ssh, SSHCommand.lead(from: port, to: way.host, way.port, socket: socket), environment, seconds: 5).worked
            if isLeading, !isStopped { refusals = 0; up(pid); return }
            kill(pid, SIGTERM)
            guard !isStopped else { return }
            // Someone else took the port in the meantime.
            Self.taken.remove(port); refusals += 1; local = port + 1
            if refusals < 4 { start() } else { settle(.failed("No free port on this Mac.")) }
        }
    }
    private func running(_ socket: String) async -> pid_t? { await Self.running(socket, ssh: model.ssh) }

    private func up(_ pid: pid_t) {
        self.pid = pid; policy.connected(); Self.taken.insert(local)
        let w = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        w.setEventHandler { [weak self] in MainActor.assumeIsolated { guard let self, self.pid == pid else { return }; self.watch?.cancel(); self.watch = nil; self.pid = 0; self.ended() } }
        w.resume(); watch = w
        settle(.open)
    }

    private func ended() {
        guard !isStopped else { return }
        switch policy.ended(code: 255, log: (try? String(contentsOfFile: socket + ".log", encoding: .utf8)).map { String($0.suffix(4000)) } ?? "", reached: .nothing) {
        case .failed(let reason): settle(.failed(reason))
        case .again(let seconds):
            state = .opening
            let work = DispatchWorkItem { [weak self] in self?.start() }
            retry = work; DispatchQueue.main.asyncAfter(deadline: .now() + max(0.2, seconds), execute: work)
        case .over: break
        }
    }

    private func settle(_ new: State) { state = new; let all = waiting; waiting = []; all.forEach { $0.resume(returning: new) } }

    /// Open, or the reason why not.
    func ready() async -> State { if state == .opening { await withCheckedContinuation { waiting.append($0) } } else { state } }

    /// After waking up or on a new network: don't wait any longer, and cut a connection that only looks alive.
    func hurry() {
        if retry != nil { policy.hurry(); start(); return }
        guard pid != 0, !isChecking else { return }
        isChecking = true
        let asked = pid, socket = socket, start = Date()
        Task {
            let r = await Self.run(model.ssh, ["-F", "/dev/null", "-S", socket, "-T", "x", "true"], nil, seconds: 5)
            isChecking = false
            if !r.worked, Date().timeIntervalSince(start) > 4.5, pid == asked { kill(asked, SIGTERM) }
        }
    }

    func stop() {
        isStopped = true; retry?.cancel(); retry = nil; watch?.cancel(); watch = nil
        if pid != 0 { kill(pid, SIGTERM); pid = 0 }
        Self.taken.remove(local); settle(.failed("Closed."))
    }

    // MARK: Asking ssh

    private static func run(_ program: String, _ arguments: [String], _ environment: [String: String]?, seconds: Double) async -> Command.Result {
        await withCheckedContinuation { done in DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: Command.run(program, arguments, environment: environment, seconds: seconds)) } }
    }

    /// The program behind it, if it is there.
    static func running(_ socket: String, ssh: String) async -> pid_t? {
        let r = await run(ssh, ["-F", "/dev/null", "-S", socket, "-O", "check", "x"], nil, seconds: 5)
        guard r.worked, let start = (r.errors + r.output).range(of: "pid=") else { return nil }
        return pid_t((r.errors + r.output)[start.upperBound...].prefix { $0.isNumber })
    }
}

/// All ways that are open, and who uses them.
@MainActor final class Tunnels {
    enum Answer: Equatable { case open(Int), failed(String) }
    private unowned let model: Model
    private var all: [Way: Tunnel] = [:], users: [Way: Set<String>] = [:]
    /// The user of everything that was opened by clicking a link.
    static let links = "link"
    init(model: Model) { self.model = model }

    /// What is there, including from before the app was opened.
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: model.machines.socketFolder)) ?? []).filter { Way.local(of: $0) != nil } }

    /// `user`: the terminal that needs it, or `links` for something that is only looked at. `wish`: the port on this Mac it should be, if that is free.
    func open(_ way: Way, for user: String, wish: Int) async -> Answer {
        users[way, default: []].insert(user)
        if let t = all[way], case .failed = t.state { t.stop(); all[way] = nil }
        let t = all[way] ?? { let t = Tunnel(way, model: model, wish: wish); all[way] = t; t.start(); return t }()
        if t.state != .open { t.hurry() }
        if case .failed(let why) = await t.ready() { return .failed(why) }
        return .open(t.local)
    }

    /// Someone doesn't need it any more.
    func release(_ user: String) {
        for way in users.keys where users[way]?.remove(user) != nil && users[way]!.isEmpty { users[way] = nil; all.removeValue(forKey: way)?.stop() }
    }
    func hurry() { all.values.forEach { $0.hurry() } }

    func close(_ way: Way) { users[way] = nil; all.removeValue(forKey: way)?.stop() }
    /// Nothing is open on a machine any more, so its pages aren't looked at either.
    func closeLinks(to machine: String) { for way in users.keys where way.machine == machine && users[way] == [Self.links] { close(way) } }

    /// Linger closes. What terminals need goes on, like they do.
    func leave() { release(Self.links) }

    /// Closes what nobody needs any more, such as after a crash.
    func tidyUp(keeping ports: Set<Int>) {
        for name in names where !ports.contains(Way.local(of: name)!) {
            let socket = model.machines.socketFolder + "/" + name
            Task { if let pid = await Tunnel.running(socket, ssh: model.ssh) { kill(pid, SIGTERM) } else { try? FileManager.default.removeItem(atPath: socket) } }
        }
    }
}
