import AppKit
import LingerCore

/// Every conversation with Claude that can be picked up again, here and on your machines.
@MainActor @Observable final class Chats {
    struct Said: Identifiable { let chat: PastChat, text: String; var id: String { chat.id } }

    @ObservationIgnored private unowned let model: Model
    /// The latest first.
    private(set) var all: [PastChat] = []
    /// Open somewhere else right now, and the app that has it when that is known.
    private(set) var elsewhere: [String: NSRunningApplication?] = [:]
    var query = "" { didSet { if query != oldValue { chosen = 0; search() } } }
    /// The one Return opens.
    var chosen = 0
    /// Chats in which the typed words were said.
    private(set) var said: [Said] = []
    private(set) var isSearching = false

    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private var here: [PastChat] = []
    @ObservationIgnored private var files: [String: URL] = [:]
    @ObservationIgnored private var elsewhereHere: [String: NSRunningApplication?] = [:]
    @ObservationIgnored private let file: JSONFile<[String: [PastChat]]>
    /// What each machine said last. Kept, so that the list is complete while it is out of reach.
    @ObservationIgnored private var there: [String: [PastChat]] = [:]
    @ObservationIgnored private var elsewhereThere: [String: Set<String>] = [:]
    @ObservationIgnored private var asked: [String: Date] = [:]
    @ObservationIgnored private var asking: Set<String> = []
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var readsAgain = false
    @ObservationIgnored private var planned: DispatchWorkItem?
    @ObservationIgnored private var searching: Task<Void, Never>?

    init(model: Model) {
        self.model = model
        reader = Reader(folder: URL(fileURLWithPath: model.home + "/.claude/projects"))
        file = JSONFile(model.folders.support.appendingPathComponent("chats.json"), empty: [:])
        there = file.load()
    }

    /// Those that fit what was typed. Everything when nothing was.
    var found: [PastChat] { findChats(all, query) }

    // MARK: Looking

    /// A chat was opened, closed or got a name. Claude writes it down a moment later.
    func refreshSoon(_ t: TerminalRecord? = nil) {
        if let t, case .machine(let name) = t.place { asked[name] = nil }
        guard planned == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.planned = nil; self?.refresh() }
        planned = work; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func refresh() {
        for t in model.workspace.terminals { if case .machine(let name) = t.place, !model.away.contains(t.id), model.controllers[t.id]?.connection?.isUp == true { ask(name, t) } }
        guard !isReading else { readsAgain = true; return }
        isReading = true
        let keeper = model.keeper!, notes = URL(fileURLWithPath: model.home + "/.claude/sessions")
        Task {
            let r = await reader.look(keeper: keeper, notes: notes)
            isReading = false
            here = r.chats; files = r.files
            elsewhereHere = r.others.mapValues { above in above.lazy.compactMap { NSRunningApplication(processIdentifier: $0) }.first { $0.activationPolicy == .regular } }
            belongs(r.terminals); combine()
            if readsAgain { readsAgain = false; refreshSoon() }
        }
    }

    /// One question at a time for each machine, so that a slow one doesn't get more and more to do.
    private func ask(_ name: String, _ t: TerminalRecord) {
        guard !asking.contains(name), asked[name].map({ Date().timeIntervalSince($0) > 20 }) ?? true else { return }
        asked[name] = Date(); asking.insert(name)
        Task {
            let r = await model.machines.run(t, MachineScript.chats, seconds: 25)
            asking.remove(name)
            if asked[name] == nil { refreshSoon() }   // Something was new while it was looking.
            guard r.worked else { return }
            let m = MachineChats(r.output, machine: name), terminals = m.byTerminal
            if there[name] != m.chats { there[name] = m.chats; try? file.save(there) }
            elsewhereThere[name] = Set(m.open.map(\.id)).subtracting(terminals.values.map(\.id))
            belongs(terminals); combine()
        }
    }

    private func belongs(_ terminals: [String: OpenChat]) {
        for (id, chat) in terminals { if let t = model.record(id), t.isChat, t.chat != chat.id { model.change(id) { $0.chat = chat.id } } }
    }

    private func combine() {
        let new = (here + there.values.joined()).sorted { $0.at > $1.at }
        if new != all { all = new }
        var others = elsewhereHere
        for id in elsewhereThere.values.joined() { others[id] = .some(nil) }
        if others.keys != elsewhere.keys || others.contains(where: { elsewhere[$0.key] != $0.value }) { elsewhere = others }
    }

    /// Goes through everything that was said, once the typing pauses.
    private func search() {
        searching?.cancel(); said = []
        let words = query.trimmingCharacters(in: .whitespaces)
        isSearching = words.count >= 3
        guard isSearching else { return }
        let titles = Set(found.map(\.id))
        searching = Task {
            try? await Task.sleep(for: .seconds(0.25))
            guard !Task.isCancelled else { return }
            let result = await said(words, without: titles)
            if !Task.isCancelled { said = result; isSearching = false }
        }
    }

    /// Chats on this Mac in which these words were said, the latest first.
    func said(_ words: String, without: Set<String> = [], limit: Int = 100) async -> [Said] {
        guard words.count >= 3 else { return [] }
        let all = here.filter { !without.contains($0.id) }.compactMap { c in files[c.id].map { (c, $0) } }
        let work = Task.detached(priority: .userInitiated) { () -> [Said] in
            await withTaskGroup(of: Said?.self) { group in
                for (chat, file) in all { group.addTask { Task.isCancelled ? nil : LingerCore.said(words, in: file).map { Said(chat: chat, text: $0) } } }
                return Array(await group.reduce(into: []) { if let s = $1 { $0.append(s) } }.sorted { $0.chat.at > $1.chat.at }.prefix(limit))
            }
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    // MARK: Going there

    /// The terminal a chat is open in.
    func terminal(_ chat: PastChat) -> TerminalRecord? { model.workspace.terminals.first { $0.chat == chat.id && $0.isChat } }

    func open(_ chat: PastChat, beside: Bool = false, asCopy: Bool = false) {
        if !asCopy {
            if let t = terminal(chat) { if beside { model.showBeside(t.id) } else { model.select(t.id) }; return }
            if let other = elsewhere[chat.id] {
                // Two windows writing in one chat would mix up both.
                if let app = other { app.activate(); return }
                model.ask("“\(chat.title)” is open somewhere else\(chat.place == .mac ? "" : " on \(chat.place.title)").", "A copy goes on from where it is now. The original stays as it is.", "Continue as a Copy", false) { [weak self] in if $0 { self?.open(chat, beside: beside, asCopy: true) } }
                return
            }
        }
        guard chat.place != .mac || FileManager.default.fileExists(atPath: chat.folder) else {
            model.ask("The folder of this chat is gone.", "Claude can only continue it in \(shortPath(chat.folder, home: model.home)). Make that folder again and try once more.", nil, false) { _ in }; return
        }
        let same = model.workspace.terminals.first { $0.place == chat.place }
        model.open(chat.place, folder: chat.folder, run: [Self.command(chat, asCopy: asCopy)], sshArguments: same?.sshArguments ?? [], beside: beside)
    }

    static func command(_ chat: PastChat, asCopy: Bool = false) -> String { "claude --resume \(chat.id)" + (asCopy ? " --fork-session" : "") }

    func closeUp() { query = "" }

    /// Keeps the files it has read in mind.
    private actor Reader {
        struct Now: Sendable { var chats: [PastChat] = [], files: [String: URL] = [:], terminals: [String: OpenChat] = [:], others: [String: [Int32]] = [:] }
        private var reader: ChatReader
        init(folder: URL) { reader = ChatReader(folder: folder) }

        func look(keeper: Keeper, notes: URL) -> Now {
            var now = Now(chats: reader.read()); now.files = reader.files
            let open = OpenChat.all(in: notes).filter { kill($0.pid, 0) == 0 }
            guard !open.isEmpty else { return now }
            now.terminals = OpenChat.byTerminal(open, shells: Dictionary(keeper.running().map { ($0.pid, $0.id) }, uniquingKeysWith: { a, _ in a }))
            let ours = Set(now.terminals.values.map(\.id))
            for chat in open where !ours.contains(chat.id) {
                var above: [Int32] = [], pid = chat.pid
                while above.count < 24, let next = parentProcess(of: pid), next > 1 { above.append(next); pid = next }
                now.others[chat.id] = above
            }
            return now
        }
    }
}
