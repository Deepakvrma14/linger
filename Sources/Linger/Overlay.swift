import LingerCore
import SwiftUI

/// What lies over the terminals. Only one thing at a time, and a click beside it puts it away.
enum Panel: Equatable { case question, palette, composer, overview, welcome, seen, database, phone }

struct Overlay: View {
    let model: Model
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.001).onTapGesture { model.putAway() }
            switch model.panel {
            case .question?: if case .needsYou(let t, let q, _, _) = model.line { QuestionPanel(model: model, record: t, question: q).padding(.leading, 8).padding(.trailing, 16).padding(.bottom, 24) }
            case .palette?: Palette(model: model).frame(maxWidth: .infinity).padding(.top, 28)
            case .composer?: if let t = model.composing.flatMap({ model.record($0) }) { Composer(model: model, record: t).id(t.id).padding(.leading, 8).padding(.trailing, 16) }
            case .overview?: Overview(model: model)
            case .welcome?: Welcome(model: model)
            case .seen?: SeenPanel(model: model)
            case .phone?: if let hub = model.phone { PhonePanel(model: model, hub: hub) }
            case .database?: DatabaseFormPanel(databases: model.databases).padding(.leading, 8).padding(.trailing, 16).padding(.bottom, 16)
            case nil: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.theme, model.theme)
    }
}

extension Model {
    // Filled in by the parts that come later.
    func suggestionKey(_ event: NSEvent, in c: TerminalController) -> Bool { suggestions.key(event, in: c) }
    func forgetOutput() { knowledge.forget(); memory.forget() }
    func showSeen() { if panel == .seen { putAway() } else { panel = .seen; memory.open() } }

    /// For ⌘K: earlier chats and the folders you work in.
    func extraDestinations(all: Bool) -> [Destination] {
        let closed = chats.all.lazy.filter { self.chats.terminal($0) == nil }
        var list = (all ? Array(closed) : Array(closed.prefix(3))).map { c in
            Destination(id: "chat " + c.id, sign: .symbol("bubble.left"), title: c.title, detail: c.detail(home: home, now: now), verb: chats.elsewhere[c.id] == nil ? "Continue" : "Open") { [weak self] beside in self?.chats.open(c, beside: beside) }
        }
        guard all else { return list }
        list.append(Destination(id: "add database", sign: .symbol("plus"), title: "Add a database", detail: "Postgres", verb: "Add") { [weak self] _ in self?.databases.add() })
        list += databases.all.map { d in Destination(id: "db " + d.name, sign: .symbol(d.isCareful ? "lock" : "cylinder.split.1x2"), title: d.name, detail: d.detail, verb: "Look Inside", isCareful: d.isCareful) { [weak self] _ in self?.databases.browse(d.name) } }
        for d in databases.all { let names = databases.memory(d.name).databases ?? []; if names.count > 1 { list += names.map { n in Destination(id: "db " + d.name + "/" + n, sign: .symbol(d.isCareful ? "lock" : "cylinder.split.1x2"), title: n, detail: "on " + d.name, verb: "Look Inside", isCareful: d.isCareful) { [weak self] _ in self?.databases.browse(d.name + "/" + n) } } } }
        list += databases.all.filter { d in !workspace.terminals.contains { $0.database == d.name } }.map { d in Destination(id: "psql " + d.name, sign: .symbol("terminal"), title: "psql " + d.name, detail: "a terminal in " + d.detail, verb: "Connect", isCareful: d.isCareful) { [weak self] beside in self?.databases.open(d, beside: beside) } }
        for b in databases.open { list += (b.catalog?.relations ?? []).map { t in Destination(id: "table \(b.name) \(t.id)", sign: .symbol(t.isView ? "eye" : "tablecells"), title: t.name, detail: ([b.name] + (t.isVisible ? [] : [t.schema]) + (t.rows.map { [shortCount($0) + " rows"] } ?? [])).joined(separator: ", "), verb: "Show Rows", isCareful: b.isCareful) { [weak self] _ in self?.databases.browse(b.name, table: t) } } }
        var seen: Set<String> = [home]
        for folder in knowledge.folders(.mac) + chats.all.filter({ $0.place == .mac }).map(\.folder) where seen.insert(folder).inserted && seen.count < 60 {
            list.append(Destination(id: "folder " + folder, sign: .symbol("folder"), title: (folder as NSString).lastPathComponent, detail: shortPath(folder, home: home), verb: "New Terminal") { [weak self] beside in self?.open(.mac, folder: folder, beside: beside) })
        }
        return list
    }
}
