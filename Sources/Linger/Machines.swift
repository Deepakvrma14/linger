import AppKit
import LingerCore
import Network

/// Everything that goes to machines: connections, side jobs over them, and the helper.
@MainActor final class Machines {
    private unowned let model: Model
    /// What is known about those in your SSH settings.
    private let file: JSONFile<MachineMemory>
    private var memory: MachineMemory
    private lazy var watch = FileWatch { [weak self] in self?.refresh() }
    private let reading = DispatchQueue(label: "linger.machines", qos: .userInitiated)
    private let monitor = NWPathMonitor()
    private var wasOnline = true, updating: Set<String> = []
    static let testConfig = ProcessInfo.processInfo.environment["LINGER_SSH_CONFIG"]
    private var configPath: String { Self.testConfig ?? model.home + "/.ssh/config" }
    var socketFolder: String { model.folders.dot.appendingPathComponent("ssh").path }

    init(model: Model) {
        self.model = model
        file = JSONFile(model.folders.support.appendingPathComponent("machines.json"), empty: MachineMemory()); memory = file.load()
    }

    func start() {
        model.showsAllMachines = memory.showsAll; refresh()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        monitor.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status == .satisfied
            DispatchQueue.main.async { MainActor.assumeIsolated { guard let self else { return }; let wake = isOnline; self.wasOnline = isOnline; if wake { self.look() } } }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    /// Reads the names again. That happens by itself when something changes in the files they stand in, and whenever the app comes to the front.
    func refresh(_ then: (@MainActor @Sendable () -> Void)? = nil) {
        let path = configPath, home = model.home, memory = memory
        reading.async {
            let r = SSHConfig.read(path, home: home), names = r.machines.map(\.name)
            let history = (try? Data(contentsOf: URL(fileURLWithPath: home + "/.zsh_history"))).map { String(decoding: $0, as: UTF8.self).split(separator: "\n").map(String.init) } ?? []
            var m = memory; m.look(at: names); let order = m.order(names, history: history)
            let isFresh = ((try? FileManager.default.attributesOfItem(atPath: NSString(string: path).resolvingSymlinksInPath))?[.modificationDate] as? Date).map { $0.timeIntervalSinceNow > -86400 } ?? false
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.found(names, order, r.places, isFresh); then?() } }
        }
    }
    /// `isFresh`: someone has changed the file today.
    private func found(_ names: [String], _ order: [String], _ places: [String], _ isFresh: Bool) {
        let mayBeOld = watch.look(at: places); defer { if mayBeOld { refresh() } }
        // The very first time, nobody can say which ones are new. If one may be, all of them can be seen.
        if memory == MachineMemory(), isFresh, !names.isEmpty { showAll(true) }
        remember { $0.look(at: names) }
        let new = Set(names.filter { memory.new[$0] != nil })
        if model.machineNames != order { model.machineNames = order }; if model.newMachines != new { model.newMachines = new }
    }
    private func remember(_ body: (inout MachineMemory) -> Void) { let old = memory; body(&memory); if memory != old { try? file.save(memory) } }
    /// It isn't new any more, and it counts as used.
    func opened(_ name: String) { remember { $0.open(name) }; refresh() }
    func showAll(_ isOn: Bool) { remember { $0.showsAll = isOn }; model.showsAllMachines = isOn }
    /// Whoever asks for this is looking for a machine. A few new ones are at the top, and any other is somewhere among all of them.
    func sync() { refresh { [weak self] in if let self, !(1...Self.mostNew).contains(model.newMachines.count) { showAll(true) } } }
    static let mostNew = 5

    // MARK: Connecting

    private func command(_ t: TerminalRecord) -> SSHCommand? { if case .machine(let name) = t.place { SSHCommand(machine: name, options: t.sshArguments) } else { nil } }
    func keepsWork(_ name: String) -> Bool? { model.settings.machines[name]?.keepsWork }

    /// A connection carries ten things at once. Seven terminals leave room for what goes on beside them, and the next ones use a second connection.
    private func slot(_ t: TerminalRecord) -> Int {
        let same = model.workspace.terminals.filter { $0.place == t.place && $0.sshArguments == t.sshArguments }
        return (same.firstIndex { $0.id == t.id } ?? 0) >= 7 ? 1 : 0
    }

    private func arguments(_ t: TerminalRecord, remote: String, terminal: Bool, log: String? = nil) -> [String] {
        guard let c = command(t) else { return [] }
        return (Self.testConfig.map { ["-F", $0] } ?? []) + c.arguments(socketFolder: socketFolder, slot: slot(t), log: log, isPatient: keepsWork(c.machine) != true, remote: remote, terminal: terminal)
    }

    /// For a way through a machine. It is a connection of its own.
    func tunnelArguments(_ way: Way, socket: String, log: String) -> [String] {
        let options = model.workspace.terminals.first { $0.place == .machine(way.machine) }?.sshArguments ?? []
        return (Self.testConfig.map { ["-F", $0] } ?? []) + SSHCommand(machine: way.machine, options: options).tunnel(socket: socket, log: log)
    }

    func logFile(_ id: String) -> String { socketFolder + "/\(id).log" }
    /// Throws away what was noted about connections of terminals that are gone.
    func tidyUp(keeping ids: Set<String>) {
        for file in (try? FileManager.default.contentsOfDirectory(atPath: socketFolder)) ?? [] where file.hasSuffix(".log") && !file.hasPrefix("way-") && !ids.contains(String(file.dropLast(4))) { try? FileManager.default.removeItem(atPath: socketFolder + "/" + file) }
    }

    func openArguments(_ t: TerminalRecord) -> [String] {
        try? FileManager.default.removeItem(atPath: logFile(t.id))
        return arguments(t, remote: MachineScript.open(id: t.id, token: model.secret.token(for: t.id), folder: t.folder, machine: t.place.title, isKept: t.isKept), terminal: true, log: logFile(t.id))
    }

    /// Runs something beside the terminals, over the connection they already have.
    func run(_ t: TerminalRecord, _ script: String, input: Data? = nil, seconds: Double = 20) async -> Command.Result {
        let a = arguments(t, remote: script, terminal: false), environment = model.environment, ssh = model.ssh
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: Command.run(ssh, a, environment: environment, input: input, seconds: seconds)) }
        }
    }

    /// For something that goes on beside the terminals. It only ever uses a connection that is there, and never makes one.
    func listenArguments(_ t: TerminalRecord, _ script: String) -> [String] { ["-o", "ControlMaster=no", "-o", "ProxyCommand=false"] + arguments(t, remote: script, terminal: false) }

    /// After waking up or on a new network: whoever waits tries at once, and connections that only look alive are cut.
    func look() {
        for c in model.controllers.values { c.connection?.hurry() }
        model.tunnels.hurry(); model.databases.hurry()
        var asked: Set<String> = []
        for c in model.controllers.values {
            guard let t = model.workspace[c.id], case .machine(let name) = t.place, c.connection?.isUp == true, keepsWork(name) == true, asked.insert("\(name) \(slot(t))").inserted else { continue }
            Task {
                guard await !self.run(t, "true", seconds: 5).worked else { return }
                let a = ["-O", "exit"] + self.arguments(t, remote: "", terminal: false).dropLast(), environment = self.model.environment, ssh = self.model.ssh
                DispatchQueue.global().async { Command.run(ssh, a, environment: environment, seconds: 5) }
            }
        }
    }

    // MARK: The helper

    /// Puts the helper on a machine, after a yes. Returns a reason when it didn't work.
    func install(for t: TerminalRecord, system: String) async -> String? {
        guard let resources = Bundle.main.resourceURL, let payload = try? HelperPayload.make(for: system, resources: resources) else { return "There is no helper for this kind of machine (\(plain(system, limit: 40)))." }
        let r = await run(t, payload.script, input: payload.input, seconds: 240)
        return r.worked ? nil : plain(r.errors.split(separator: "\n").last.map(String.init) ?? "The upload didn't finish.", limit: 140)
    }

    func remove(from name: String) async -> Bool {
        let t = model.workspace.terminals.first { $0.place == .machine(name) } ?? TerminalRecord(place: .machine(name))
        return await run(t, MachineScript.remove, seconds: 30).worked
    }

    /// The hooks there are from another version of the app. The running terminals don't notice.
    func updateIfOld(_ t: TerminalRecord, version: String) {
        guard case .machine(let name) = t.place, let resources = Bundle.main.resourceURL, let mine = try? HelperPayload(resources: resources, program: Data()).version, mine != version, updating.insert(name).inserted else { return }
        Task {
            let system = await run(t, "uname -sm").output.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = await install(for: t, system: system)
            updating.remove(name)
        }
    }

    /// Ends a terminal on its machine. When it can't be reached now, that happens at the next connection.
    func end(_ t: TerminalRecord) {
        guard case .machine(let name) = t.place, t.isKept || keepsWork(name) == true else { return }
        // Noted first, because the app may be closed before the machine has answered.
        model.rememberToEnd(t.id, on: name)
        Task { if await run(t, MachineScript.end([t.id])).worked { model.forgetLeftovers([t.id], on: name) } }
    }

    func endLeftovers(_ t: TerminalRecord) {
        guard case .machine(let name) = t.place, let ids = model.workspace.leftovers[name], !ids.isEmpty else { return }
        Task { if await run(t, MachineScript.end(ids)).worked { model.forgetLeftovers(ids, on: name) } }
    }
}

/// The connection of one terminal to its machine, and what happens when it breaks.
@MainActor final class Connection {
    enum State: Equatable { case connecting, up, waiting(Date), failed(String) }
    private(set) var state = State.connecting { didSet { onChange() } }
    private var policy: Reconnect
    private var retry: DispatchWorkItem?
    private(set) var system: String?
    /// The shell there has Linger's hooks.
    private(set) var tells = true
    /// How far this connection has come.
    private(set) var reached = Reconnect.Reached.nothing
    /// What the helper there says when it can't do its work.
    var trouble: String?
    var onStart: () -> Void = {}, onChange: () -> Void = {}
    var isUp: Bool { state == .up }
    /// Tries since the connection was lost.
    private(set) var tries = 0
    /// It has been up before, also before the app was opened.
    private(set) var hasWorked: Bool

    init(worked: Bool) { policy = Reconnect(worked: worked); hasWorked = worked }

    func begin() { retry?.cancel(); retry = nil; reached = .nothing; trouble = nil; if state != .connecting { state = .connecting } }
    /// `system`: when there is no helper.
    func connected(shell: String = "", system: String? = nil) {
        self.system = system; tells = system == nil && Shell(path: shell) != nil; trouble = nil
        reached = system == nil ? .kept : .login; tries = 0; hasWorked = true; policy.connected(); state = .up
    }

    /// True when the terminal is over for good.
    func ended(code: Int32?, log: String) -> Bool {
        if let trouble { state = .failed("Linger's helper can't do its work there right now (\(trouble)). What runs in this terminal most likely goes on."); return false }
        switch policy.ended(code: code, log: log, reached: reached) {
        case .over: return true
        case .failed(let reason): state = .failed(reason)
        case .again(let seconds): tries += 1; plan(after: seconds)
        }
        return false
    }

    private func plan(after seconds: Double) {
        retry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onStart() }
        retry = work; state = .waiting(Date().addingTimeInterval(seconds))
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Don't wait any longer.
    func hurry() { if case .waiting = state { policy.hurry(); plan(after: 0) } }
    /// Not while a try is already going on. ssh may be asking for a password right now.
    func tryAgain() { if state != .connecting { policy.hurry(); onStart() } }
    func stop() { retry?.cancel(); retry = nil }
}
