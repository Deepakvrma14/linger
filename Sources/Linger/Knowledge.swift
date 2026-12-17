import AppKit
import LingerCore

/// What suggestions are made from: what you ran before, and what is around.
@MainActor final class Knowledge {
    private unowned let model: Model
    private(set) var log = CommandLog()
    private let file: JSONFile<CommandLog>
    private static let queue = DispatchQueue(label: "linger.knowledge", qos: .utility)
    private var saving: DispatchWorkItem?
    private var macCommands: Set<String> = []
    private var machines: [String: MachineFacts] = [:], asked: Set<String> = []
    private struct Known { var facts: FolderFacts?, at = Date.distantPast, isAsked = false }
    private var folders: [String: Known] = [:]
    private var macItems: [String: (at: Date, items: [Surroundings.Item]?, isAsked: Bool)] = [:]
    private var running: [String: String] = [:]
    /// The last command of a terminal, put right, when it failed because of a slip.
    private(set) var corrections: [String: String] = [:]
    /// More is known than a moment ago.
    var onNews: () -> Void = {}

    init(model: Model) {
        self.model = model
        file = JSONFile(model.folders.support.appendingPathComponent("commands.json"), empty: CommandLog())
    }

    func start() {
        log = file.load()
        let home = model.home, isNew = !log.hasLearned(Place.mac.title)
        let folders = (model.environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/sbin", "/sbin", home + "/.local/bin", home + "/bin"]
        Self.queue.async { [weak self] in
            let names = Set(folders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }).union(shellWords)
            let old = isNew ? (try? Data(contentsOf: URL(fileURLWithPath: home + "/.zsh_history"))).map(shellHistory) ?? [] : []
            DispatchQueue.main.async {
                guard let self else { return }
                self.macCommands = names
                if isNew { self.log.learn(old, place: Place.mac.title, now: Date()); self.saveSoon() }
            }
        }
    }

    func saveNow() { guard saving != nil else { return }; saving?.cancel(); saving = nil; try? file.save(log) }
    private func saveSoon() {
        guard saving == nil else { return }
        let work = DispatchWorkItem { [weak self] in guard let self else { return }; saving = nil; let log = log, file = file; Self.queue.async { try? file.save(log) } }
        saving = work; DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }
    func forget() { log.forget(); saveSoon() }
    /// Where work happened lately, the latest first.
    func folders(_ place: Place) -> [String] { log.folders(place: place.title) }

    // MARK: Listening

    func heard(_ event: ShellEvent, from t: TerminalRecord) {
        switch event {
        case .started(let command):
            running[t.id] = command; corrections[t.id] = nil
            log.add(command, place: t.place.title, folder: t.folder, at: Date()); saveSoon()
        case .ended(let code):
            guard let command = running.removeValue(forKey: t.id) else { break }
            log.ended(command, place: t.place.title, code: code)
            if code != 0, let right = Suggester(log: log, around: around(t), now: Date()).corrected(command) { corrections[t.id] = right; onNews() }
        case .at(let folder, _, _):
            // A command may have changed what is there.
            folders[key(t.place, folder)]?.at = .distantPast; macItems = [:]
        default: break
        }
    }

    // MARK: What is around

    func around(_ t: TerminalRecord) -> Surroundings {
        let here = t.folder.flatMap { look(t, $0) }
        var s: Surroundings
        if case .machine(let name) = t.place {
            s = Surroundings(place: t.place.title, folder: t.folder, home: t.remoteHome ?? "/nowhere")
            learn(name, t)
            s.commands = machines[name]?.commands ?? []; s.services = machines[name]?.services ?? []
            s.list = { [weak self] path in MainActor.assumeIsolated { self?.look(t, path)?.items } }
        } else {
            s = Surroundings(place: t.place.title, folder: t.folder, home: model.home)
            s.commands = macCommands; s.machines = model.machineNames
            s.list = { [weak self] path in MainActor.assumeIsolated { self?.items(path, from: t.folder) } }
        }
        s.branches = here?.branches; s.scripts = here?.scripts
        s.chats = model.chats.all.lazy.filter { $0.place == t.place && $0.folder == t.folder }.prefix(20).map { Surroundings.Chat(id: $0.id, title: $0.title, detail: shortTime(Date().timeIntervalSince($0.at)).replacingOccurrences(of: "now", with: "just now") + ($0.at.timeIntervalSinceNow > -60 ? "" : " ago")) }
        return s
    }

    private func key(_ place: Place, _ folder: String) -> String { place.title + "\n" + folder }

    /// What is in a folder. What isn't known yet, or may have changed, is looked up, and `onNews` tells when it is here.
    private func look(_ t: TerminalRecord, _ folder: String) -> FolderFacts? {
        let key = key(t.place, folder), known = folders[key] ?? Known()
        // Other terminals, and Claude, change files too.
        guard Date().timeIntervalSince(known.at) > 10, !known.isAsked else { return known.facts }
        folders[key] = Known(facts: known.facts, at: known.at, isAsked: true)
        Task {
            let script = MachineScript.look(folder), facts: FolderFacts?
            if case .machine = t.place {
                let r = model.away.contains(t.id) ? nil : await model.machines.run(t, script, seconds: 8)
                facts = r?.worked == true ? FolderFacts(r!.output) : nil
            } else {
                let environment = model.environment
                facts = await withCheckedContinuation { done in Self.queue.async { done.resume(returning: FolderFacts(Command.run("/bin/sh", ["-c", script], environment: environment, seconds: 5).output)) } }
            }
            folders[key] = Known(facts: facts ?? known.facts, at: Date())
            if folders.count > 300 { folders = folders.filter { $0.key == key || $0.value.isAsked } }
            onNews()
        }
        return known.facts
    }

    /// Once per machine and start of the app: its commands, its services, and what you ran there before Linger.
    private func learn(_ name: String, _ t: TerminalRecord) {
        guard !model.away.contains(t.id), asked.insert(name).inserted else { return }
        Task {
            let r = await model.machines.run(t, MachineScript.learn, seconds: 25)
            guard r.worked else { asked.remove(name); return }
            let facts = MachineFacts(r.output)
            machines[name] = facts
            if !log.hasLearned(t.place.title) { log.learn(facts.history, place: t.place.title, now: Date()); saveSoon() }
            onNews()
        }
    }

    /// What is in a folder. A disk that doesn't answer must not hold up the typing, so it only gets a moment. What comes later is used later.
    func items(_ path: String, from folder: String?) -> [Surroundings.Item]? {
        if let known = macItems[path], known.isAsked || Date().timeIntervalSince(known.at) < 2 { return known.items }
        guard !isGuarded(path, from: folder) else { return nil }
        let old = macItems[path]?.items, found = Found(), read = readFolder, isThere = DispatchSemaphore(value: 0)
        macItems[path] = (Date(), old, true)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            found.items = read(path); isThere.signal()
            DispatchQueue.main.async { guard let self, self.macItems[path]?.isAsked == true else { return }; self.macItems[path] = (Date(), found.items, false); self.onNews() }
        }
        guard isThere.wait(timeout: .now() + 0.04) == .success else { return old }
        macItems[path] = (Date(), found.items, false)
        return found.items
    }
    /// Written before the signal and read after it.
    private final class Found: @unchecked Sendable { var items: [Surroundings.Item]? }

    /// The tests put a slow one here.
    var readFolder: @Sendable (String) -> [Surroundings.Item]? = { path in
        (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]))?.prefix(5000).map { url in
            let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            var isFolder: ObjCBool = false
            if v?.isSymbolicLink == true { FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) }
            return Surroundings.Item(name: url.lastPathComponent, isFolder: v?.isDirectory == true || isFolder.boolValue)
        }
    }

    /// The Mac asks you before an app may look into these folders. Typing a letter should never bring up that question.
    private func isGuarded(_ path: String, from folder: String?) -> Bool {
        (["Desktop", "Documents", "Downloads", "Library", "Pictures", "Movies", "Music", ".Trash"].map { model.home + "/" + $0 } + ["/Volumes"]).contains { guarded in
            func isInside(_ p: String?) -> Bool { p == guarded || p?.hasPrefix(guarded + "/") == true }
            return isInside(path) && !isInside(folder)
        }
    }
}

/// What the shell itself knows, next to the programs on disk.
private let shellWords: Set<String> = Set("""
. : [ alias autoload bg bindkey break builtin case cd command continue declare dirs disown do done echo elif else emulate enable esac eval exec exit export false fc fg fi for function getopts hash history if jobs kill let \
limit local log logout noglob popd print printf pushd pwd read readonly rehash return select set setopt shift source suspend test then time times trap true type typeset ulimit umask unalias unset unsetopt until wait \
whence where which while zmodload zmv zstyle
""".split(separator: " ").map(String.init))
