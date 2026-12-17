import AppKit
import LingerCore
import SwiftUI

/// The third tab: your databases, and the tables of the one you are looking at.
struct DatabaseList: View {
    let model: Model
    @Environment(\.theme) private var theme
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        let databases = model.databases
        VStack(spacing: 0) {
            if databases.all.isEmpty, databases.file.problems.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Look at your Postgres databases here: their tables, the rows in them, and whatever you ask for in SQL.")
                        .font(.system(size: 12)).foregroundStyle(theme.muted.color).fixedSize(horizontal: false, vertical: true)
                    Button("Add a Database") { databases.add() }.buttonStyle(WordButton(weight: .strong))
                }
                .padding(.horizontal, 16).padding(.top, 10)
                Spacer(minLength: 0)
            } else {
                let isOpen = databases.shown?.catalog != nil
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(databases.all) { DatabaseRow(model: model, database: $0) }
                        ForEach(Array(databases.file.problems.enumerated()), id: \.offset) { _, p in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle").font(.system(size: 10)).frame(width: 14)
                                Text("Line \(p.line): \(p.text)").font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundStyle(theme.error.color).padding(.horizontal, 8).padding(.vertical, 5)
                        }
                        if databases.file.problems.isEmpty { QuietRow(sign: "plus", title: "Add a Database…") { databases.add() } } else { QuietRow(sign: "pencil", title: "Edit the File…") { databases.edit() }.help(databases.path) }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: isOpen ? Double(min(8, databases.all.count + databases.file.problems.count)) * 31 + 38 : .infinity)
                if let b = databases.shown, let c = b.catalog {
                    let choosesDatabase = b.isServer || databases.choosesDatabase
                    theme.hairline.color.frame(height: 1).padding(.horizontal, 16)
                    if b.hasSeveral, !b.isServer { DatabaseChoice(databases: databases, browser: b) }
                    if choosesDatabase { ServerList(model: model, browser: b, names: c.databases).id("databases " + b.name) } else { TableList(model: model, browser: b, catalog: c).id(b.name) }
                }
            }
        }
        .onAppear { databases.refresh() }
        .onReceive(tick) { _ in databases.refresh() }
    }
}

private struct DatabaseRow: View {
    let model: Model, database: Database
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        let databases = model.databases, isShown = databases.shown?.entry == database.name, all = databases.browsers(of: database.name), now = databases.current(database), isInTransaction = all.contains(where: \.isInTransaction), unsaved = all.reduce(0) { $0 + $1.unsaved }, ink = database.isCareful ? theme.error.color : theme.text.color
        Button { if NSEvent.modifierFlags.contains(.command) { databases.open(now, beside: true) } else { databases.browse(database.name) } } label: {
            HStack(spacing: 8) {
                Image(systemName: database.isCareful ? "lock" : "cylinder.split.1x2").font(.system(size: 11)).foregroundStyle(database.isCareful ? theme.error.color : theme.muted.color).frame(width: 14)
                Text(database.name).font(.system(size: 13, weight: isShown ? .semibold : .medium)).foregroundStyle(ink).lineLimit(1).layoutPriority(1)
                Text(isInTransaction ? "open transaction" : unsaved == 1 ? "1 change not saved" : unsaved > 1 ? "\(unsaved) changes not saved" : now.detail).font(.system(size: 11)).foregroundStyle(isInTransaction || unsaved > 0 ? theme.text.color : theme.muted.color).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.text.color.opacity(isShown ? 0.11 : isHovered ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }
        .help("\(now.detail)" + (database.isCareful ? "\nYou can look at everything here, but nothing can be changed." : ""))
        .contextMenu {
            Button("Open") { databases.browse(database.name) }
            Button("Open in a Terminal") { databases.open(now) }
            Button("Open in a Terminal Beside This One") { databases.open(now, beside: true, another: true) }
            if !all.isEmpty { Divider(); Button("Disconnect") { databases.disconnect(database.name) } }
            Divider()
            Button("Change…") { databases.change(database) }
            Button("Remove…") { databases.remove(database) }
            Divider()
            Button("Edit the File…") { databases.edit() }
        }
    }
}

/// Some of the things in a list, under a title.
private struct Found<Item> { var title: String, items: [Item]; /** They are in the list below as well. */ var isExtra = false }

/// Things to choose from, with a search field on top. The arrows and Return work without leaving it.
private struct Finder<Item: Identifiable & Equatable, Row: View>: View {
    let prompt: String, none: String, noneFound: String
    let groups: (_ query: String) -> [Found<Item>], go: (Item) -> Void, leave: () -> Void
    /// The one that is open.
    let current: Item?
    /// It gets the keyboard as soon as it is there.
    var isFirst = false
    @ViewBuilder let row: (_ item: Item, _ isShown: Bool, _ isChosen: Bool) -> Row
    @State private var query = ""
    /// Nothing is before someone types or presses ↓.
    @State private var chosen: Int?

    var body: some View {
        let groups = groups(query), all = groups.flatMap { g in g.items.map { (key: g.title + "\($0.id)", item: $0) } }, at = (chosen ?? (query.isEmpty ? nil : 0)).flatMap { all.indices.contains($0) ? $0 : nil }, chosenKey = at.map { all[$0].key }
        VStack(spacing: 0) {
            SearchField(text: $query, prompt: prompt, step: { s in if !all.isEmpty { chosen = at.map { ($0 + s + all.count) % all.count } ?? (s > 0 ? 0 : all.count - 1) } }, go: { _ in if let at { go(all[at].item); query = ""; chosen = nil } }, leave: leave, isFirst: isFirst)
                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
            ScrollViewReader { list in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if all.isEmpty { EmptyNote(query.isEmpty ? none : noneFound) }
                        ForEach(groups, id: \.title) { g in
                            if !g.title.isEmpty { ListTitle(g.title) }
                            ForEach(g.items) { i in row(i, !g.isExtra && i.id == current?.id, g.title + "\(i.id)" == chosenKey).id(g.title + "\(i.id)") }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 12)
                }
                .onChange(of: chosenKey) { if let chosenKey { list.scrollTo(chosenKey) } }
                .onChange(of: current?.id) { if let current, let g = groups.first(where: { !$0.isExtra && $0.items.contains { $0.id == current.id } }) { list.scrollTo(g.title + "\(current.id)") } }
            }
        }
        .onChange(of: query) { chosen = nil }
    }
}

private struct ListRow: View {
    let sign: String, title: String, detail: String, isShown: Bool, isChosen: Bool, go: () -> Void
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        Button(action: go) {
            HStack(spacing: 8) {
                Image(systemName: sign).font(.system(size: 10.5)).foregroundStyle(theme.muted.color).frame(width: 14)
                Text(title).font(.system(size: 12.5, weight: isShown ? .medium : .regular)).foregroundStyle(theme.text.color).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(theme.muted.color).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.text.color.opacity(isShown || isChosen ? 0.11 : isHovered ? 0.05 : 0))).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }
    }
}

/// Which database of the server it is, and the way to the others.
private struct DatabaseChoice: View {
    let databases: Databases, browser: Browser
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        Button { databases.choosesDatabase.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "cylinder").font(.system(size: 11)).foregroundStyle(theme.muted.color).frame(width: 14)
                Text(browser.databaseName ?? "").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text.color).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: databases.choosesDatabase ? "xmark" : "chevron.up.chevron.down").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(theme.muted.color)
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.text.color.opacity(isHovered ? 0.09 : 0.05))).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }.padding(.horizontal, 10).padding(.top, 10)
        .help(databases.choosesDatabase ? "Back to its tables" : "Open another database on \(browser.entry)")
    }
}

/// Every database on a server. A click opens it.
private struct ServerList: View {
    let model: Model, browser: Browser, names: [String]
    private struct Entry: Identifiable, Equatable { var id: String }
    var body: some View {
        let databases = model.databases, entry = browser.entry
        Finder(prompt: "Find a database", none: "There is no database you may open.", noneFound: "No database has a name like that.", groups: groups, go: { databases.browse(entry + "/" + $0.id) }, leave: { databases.choosesDatabase = false; model.focusTerminal() }, current: browser.databaseName.map { Entry(id: $0) }, isFirst: true) { e, isShown, isChosen in
            ListRow(sign: databases.isCareful(entry + "/" + e.id) ? "lock" : "cylinder", title: e.id, detail: browser.sizes[e.id].map(shortSize) ?? "", isShown: isShown, isChosen: isChosen) { databases.browse(entry + "/" + e.id) }
                .contextMenu { Button("Open") { databases.browse(entry + "/" + e.id) }; Button("Open in a Terminal") { if let d = databases[entry + "/" + e.id] { databases.open(d) } } }
        }
    }
    private func groups(_ query: String) -> [Found<Entry>] {
        let all = names.map { Entry(id: $0) }
        if !query.isEmpty { return [Found(title: "", items: ranked(all, by: query) { [$0.id] })] }
        // The one that every server has comes last: hardly anyone keeps something in it.
        let sorted = all.sorted { a, b in (a.id == Database.always) != (b.id == Database.always) ? b.id == Database.always : a.id.localizedStandardCompare(b.id) == .orderedAscending }
        let last = names.count > 10 ? (model.databases.memory(browser.entry).recentDatabases ?? []).filter { names.contains($0) && $0 != browser.databaseName }.prefix(4).map { Entry(id: $0) } : []
        return last.isEmpty ? [Found(title: "", items: sorted)] : [Found(title: "Last used", items: last, isExtra: true), Found(title: "All", items: sorted)]
    }
}

/// Every table of the open database. A click shows its rows.
private struct TableList: View {
    let model: Model, browser: Browser, catalog: Catalog
    var body: some View {
        Finder(prompt: "Find a table", none: "There are no tables in it yet.", noneFound: "No table has a name like that.", groups: groups, go: { browser.go(to: $0) }, leave: { model.focusTerminal() }, current: browser.page.table, isFirst: browser.page.sql.isEmpty && browser.sql.isEmpty && !browser.isBeingWritten) { t, isShown, isChosen in
            ListRow(sign: t.isView ? "eye" : "tablecells", title: t.name, detail: t.rows.map { shortCount($0) } ?? "", isShown: isShown, isChosen: isChosen) { browser.go(to: t) }
                .opacity(t.isReadable ? 1 : 0.5).help([t.isReadable ? nil : "You may not read this one.", t.note].compactMap(\.self).joined(separator: "\n"))
                .contextMenu {
                    Button("Show Rows") { browser.go(to: t) }
                    Button("Show Structure") { browser.go(to: t, structure: true) }
                    Button("Copy Name") { EngineView.clipboard.clearContents(); EngineView.clipboard.setString(t.sql, forType: .string); browser.copied() }
                }
        }
    }
    private func groups(_ query: String) -> [Found<Relation>] {
        if !query.isEmpty { return [Found(title: "", items: ranked(catalog.relations, by: query) { [$0.name, $0.schema] })] }
        // With only one schema, its name says nothing.
        let schemas = Dictionary(grouping: catalog.relations, by: \.schema), order = schemas.keys.sorted { a, b in let x = schemas[a]!.contains(where: \.isVisible), y = schemas[b]!.contains(where: \.isVisible); return x != y ? x : a.localizedStandardCompare(b) == .orderedAscending }
        let last = catalog.relations.count > 14 ? Array(browser.recent.prefix(5)) : []
        return (last.count > 1 ? [Found(title: "Last used", items: last, isExtra: true)] : []) + order.map { s in Found(title: schemas.count > 1 ? s : last.count > 1 ? "All" : "", items: schemas[s]!.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
    }
}

private struct QuietRow: View {
    let sign: String, title: String, action: () -> Void
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) { Image(systemName: sign).font(.system(size: 11)).frame(width: 14); Text(title).font(.system(size: 12)); Spacer(minLength: 0) }
                .foregroundStyle(isHovered ? theme.text.color : theme.muted.color).padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }
    }
}
