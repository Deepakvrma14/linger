import AppKit
import LingerCore
import SwiftUI

extension Theme {
    /// A value or a statement in the colours of its parts.
    func styled(_ parts: [CellPart]) -> AttributedString {
        parts.reduce(into: AttributedString()) { all, p in
            var s = AttributedString(p.text)
            s.foregroundColor = switch p.tone { case .plain: text.color; case .faint: muted.color; case .key: working.color; case .text: ansi[2].color; case .number: ansi[5].color }
            all += s
        }
    }
}

// MARK: One row, all of it

struct DetailsPanel: View {
    let browser: Browser, edit: (String) -> Void
    @Environment(\.theme) private var theme
    var body: some View {
        let p = browser.page
        if let c = p.cursor, p.rows.indices.contains(c.row) {
            ScrollViewReader { list in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(p.columns.enumerated()), id: \.offset) { i, column in
                            if p.rows[c.row].indices.contains(i) { FieldView(browser: browser, column: column, old: p.rows[c.row][i], place: GridPlace(row: c.row, column: i), isChosen: i == c.column && p.anchor == nil, changed: browser.changed[GridPlace(row: c.row, column: i)], edit: { edit(column.name) }).id(i) }
                        }
                        if !browser.references.isEmpty { PointsHere(browser: browser) }
                    }
                    .padding(.vertical, 8)
                }
                .onChange(of: c.column) { list.scrollTo(c.column) }
            }
        } else { Text("Choose a row to see all of it.").font(.system(size: 12)).foregroundStyle(theme.muted.color) }
    }
}

private struct FieldView: View {
    let browser: Browser, column: GridColumn, old: String?, place: GridPlace, isChosen: Bool
    /// What it will be once it is saved.
    let changed: String??
    let edit: () -> Void
    private var value: String? { changed ?? old }
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    private static let most = 20_000
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(column.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(theme.muted.color).lineLimit(1)
                Spacer(minLength: 4)
                if isHovered {
                    if browser.canChange(row: place.row, column: place.column) { Button(action: edit) { Image(systemName: "pencil").font(.system(size: 11)) }.buttonStyle(QuietButton()).help("Change it") }
                    Button { EngineView.clipboard.clearContents(); EngineView.clipboard.setString(value ?? "", forType: .string); browser.copied() } label: { Image(systemName: "doc.on.doc").font(.system(size: 10.5)) }.buttonStyle(QuietButton()).help("Copy it")
                } else { Text(column.type).font(.system(size: 11)).foregroundStyle(theme.muted.color).lineLimit(1) }
            }
            .frame(height: 20)
            HStack(alignment: .top, spacing: 6) {
                content.frame(maxWidth: .infinity, alignment: .leading)
                if browser.leads(row: place.row, column: place.column) {
                    Button { browser.follow(row: place.row, column: place.column) } label: { Image(systemName: "arrow.up.right").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.working.color) }.buttonStyle(QuietButton()).help("Go to this row").frame(height: 17)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 5)
        .background(changed == nil ? theme.text.color.opacity(isChosen ? 0.06 : 0) : theme.working.color.opacity(isChosen ? 0.24 : 0.16))
        .contentShape(Rectangle()).onHover { isHovered = $0 }
    }

    @ViewBuilder private var content: some View {
        if let value {
            let isLong = value.utf8.count > Self.most, shown = isLong ? String(value.prefix(Self.most)) : value
            switch column.kind {
            case .json where !isLong: Text(jsonLines(value).map { theme.styled($0) } ?? AttributedString(value)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(theme.text.color).textSelection(.enabled).lineSpacing(2)
            case .list where (listItems(value)?.count ?? 0) > 0 && (listItems(value)?.count ?? 99) < 60:
                Wrap(gap: 5) { ForEach(Array(listItems(value)!.enumerated()), id: \.offset) { _, v in Text(v ?? "null").font(.system(size: 12)).lineLimit(1).foregroundStyle(v == nil ? theme.muted.color : theme.text.color).padding(.horizontal, 7).frame(height: 20).background(RoundedRectangle(cornerRadius: 5).fill(theme.text.color.opacity(0.08))) } }
            case .moment:
                VStack(alignment: .leading, spacing: 1) { plain(value); if let w = momentWords(value, now: Date()) { Text(w).font(.system(size: 11.5)).foregroundStyle(theme.muted.color) } }
            case .uuid, .bytes: Text(shown).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(theme.text.color).textSelection(.enabled)
            case .flag: plain(value == "t" ? "true" : value == "f" ? "false" : value)
            default:
                if column.column.map(isTag) ?? (column.kind == .choice) { TagView(value: value, values: column.values) } else if value.isEmpty { Text("empty text").font(.system(size: 13)).foregroundStyle(theme.muted.color) } else { VStack(alignment: .leading, spacing: 4) { plain(shown); if isLong { Text("This is only the beginning of \(shortSize(Double(value.utf8.count))). Copy it to see all.").font(.system(size: 11.5)).foregroundStyle(theme.muted.color) } } }
            }
        } else { Text("null").font(.system(size: 13)).foregroundStyle(theme.muted.color) }
    }
    private func plain(_ s: String) -> some View { Text(s).font(.system(size: 13)).monospacedDigit().foregroundStyle(theme.text.color).textSelection(.enabled).lineSpacing(2) }
}

private struct TagView: View {
    let value: String, values: [String]
    @Environment(\.theme) private var theme
    var body: some View { let c = GridStyle(theme, size: 12.5).colours(tagTone(value, among: values)); Text(value).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(nsColor: c.ink)).lineLimit(1).padding(.horizontal, 7).frame(height: 19).background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: c.ground))) }
}

/// Rows elsewhere that name this one.
private struct PointsHere: View {
    let browser: Browser
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Referenced by").font(.system(size: 11.5, weight: .medium)).foregroundStyle(theme.muted.color).padding(.horizontal, 14).frame(height: 24)
            let names = Dictionary(browser.references.map { ($0.table.id, 1) }, uniquingKeysWith: +)
            ForEach(browser.references) { r in
                LinkRow(title: r.table.name + (names[r.table.id]! > 1 ? ", " + r.link.target[0] : ""), detail: r.count.map { longCount($0) } ?? "", isQuiet: r.count == 0) { browser.follow(r) }
            }
        }
        .padding(.top, 10).overlay(alignment: .top) { theme.hairline.color.frame(height: 1).padding(.horizontal, 14).padding(.top, 4) }
    }
}

private struct LinkRow: View {
    let title: String, detail: String, isQuiet: Bool, go: () -> Void
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        Button(action: go) {
            HStack(spacing: 8) {
                Image(systemName: "tablecells").font(.system(size: 10.5)).foregroundStyle(theme.muted.color)
                Text(title).font(.system(size: 12.5)).foregroundStyle(isQuiet ? theme.muted.color : theme.text.color).lineLimit(1)
                Spacer(minLength: 6)
                Text(detail).font(.system(size: 12)).monospacedDigit().foregroundStyle(theme.muted.color)
                Image(systemName: "arrow.up.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(isHovered ? theme.working.color : theme.muted.color.opacity(0.7))
            }
            .padding(.horizontal, 8).frame(height: 26).background(RoundedRectangle(cornerRadius: 6).fill(theme.text.color.opacity(isHovered ? 0.06 : 0))).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, 6).onHover { isHovered = $0 }
    }
}

// MARK: Instead of the rows

/// What is shown where the rows would be: the way in, the overview, or how a table is built.
struct Cover: View {
    let model: Model, browser: Browser
    @Environment(\.theme) private var theme
    var body: some View {
        Group {
            switch browser.phase {
            case .opening(let words): HStack(spacing: 9) { ProgressView().controlSize(.small); Text(words).font(.system(size: 13)).foregroundStyle(theme.muted.color) }.frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let why):
                VStack(alignment: .leading, spacing: 12) {
                    let needsPassword = why.contains("no password supplied")
                    Text(needsPassword ? "\(browser.name) wants a password" : "\(browser.name) can’t be reached").font(.system(size: 17, weight: .semibold)).foregroundStyle(theme.text.color)
                    Text(needsPassword ? "There is none for it yet." : why).font(.system(size: 13)).foregroundStyle(theme.muted.color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        if needsPassword, let d = browser.database { Button("Add the Password…") { model.databases.change(d, at: .password) }.buttonStyle(WordButton(weight: .strong)) }
                        Button("Try Again") { browser.tryAgain() }.buttonStyle(WordButton(weight: needsPassword ? .plain : .strong))
                        if browser.name != browser.entry, browser.isOnServer { Button("Choose Another Database") { model.databases.showAll(browser.entry) }.buttonStyle(WordButton()) }
                        if !needsPassword { if let d = browser.database { Button("Change…") { model.databases.change(d) }.buttonStyle(WordButton()) } else { Button("Edit the File…") { model.databases.edit() }.buttonStyle(WordButton()) } }
                    }
                }
                .frame(maxWidth: 460, alignment: .leading).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .open: if browser.isServer { ServerAtAGlance(databases: model.databases, browser: browser) } else if browser.page.sql.isEmpty { AtAGlance(browser: browser) } else if browser.page.showsStructure, let t = browser.page.table, let f = browser.page.facts { StructureView(browser: browser, table: t, facts: f) }
            }
        }
        .background(theme.terminal.color)
    }
}

/// The first page: what this database is, and where most of it is.
private struct AtAGlance: View {
    let browser: Browser
    @Environment(\.theme) private var theme
    var body: some View {
        if let c = browser.catalog {
            let tables = c.relations.filter { !$0.isView }, size = tables.reduce(0) { $0 + $1.bytes }, large = tables.sorted { $0.bytes > $1.bytes }.prefix(14), most = max(1, large.first?.bytes ?? 1), recent = browser.recent
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(c.database.isEmpty ? browser.name : c.database).font(.system(size: 24, weight: .semibold)).foregroundStyle(theme.text.color)
                    Text("\(c.versionWords), \(shortSize(size)) in \(tables.count == 1 ? "one table" : "\(tables.count) tables"), signed in as \(c.user)").font(.system(size: 13)).foregroundStyle(theme.muted.color).padding(.top, 3)
                    if !recent.isEmpty { Wrap { ForEach(recent.prefix(8)) { t in Button(t.name) { browser.go(to: t) }.buttonStyle(WordButton()) } }.padding(.top, 18) }
                    if tables.isEmpty { Text("There are no tables in it yet.").font(.system(size: 13)).foregroundStyle(theme.muted.color).padding(.top, 24) } else {
                        Text("Largest tables").font(.system(size: 12, weight: .medium)).foregroundStyle(theme.muted.color).padding(.top, 26).padding(.bottom, 6)
                        ForEach(Array(large)) { t in SizeRow(title: t.isVisible ? t.name : t.schema + "." + t.name, share: t.bytes / most, size: shortSize(t.bytes), count: t.rows.map { shortCount($0) + ($0 == 1 ? " row" : " rows") } ?? "") { browser.go(to: t) } }
                    }
                }
                .padding(.horizontal, 28).padding(.vertical, 24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// The same for a server: which databases there are.
private struct ServerAtAGlance: View {
    let databases: Databases, browser: Browser
    @Environment(\.theme) private var theme
    var body: some View {
        if let c = browser.catalog {
            let names = c.databases, sizes = browser.sizes, large = names.sorted { (sizes[$0] ?? 0, $1) > (sizes[$1] ?? 0, $0) }.prefix(sizes.isEmpty ? 40 : 14), most = max(1, large.first.flatMap { sizes[$0] } ?? 1), recent = (databases.memory(browser.entry).recentDatabases ?? []).filter(names.contains)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(browser.entry).font(.system(size: 24, weight: .semibold)).foregroundStyle(theme.text.color)
                    Text("\(c.versionWords), \(names.count == 1 ? "one database" : "\(names.count) databases"), signed in as \(c.user)").font(.system(size: 13)).foregroundStyle(theme.muted.color).padding(.top, 3)
                    if !recent.isEmpty { Wrap { ForEach(recent, id: \.self) { n in Button(n) { open(n) }.buttonStyle(WordButton()) } }.padding(.top, 18) }
                    Text(sizes.isEmpty ? "Databases" : "Largest databases").font(.system(size: 12, weight: .medium)).foregroundStyle(theme.muted.color).padding(.top, 26).padding(.bottom, 6)
                    ForEach(Array(large), id: \.self) { n in SizeRow(title: n, share: (sizes[n] ?? 0) / most, size: sizes[n].map(shortSize) ?? "", count: "") { open(n) } }
                }
                .padding(.horizontal, 28).padding(.vertical, 24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func open(_ name: String) { databases.browse(browser.entry + "/" + name) }
}

private struct SizeRow: View {
    let title: String, share: Double, size: String, count: String, go: () -> Void
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        Button(action: go) {
            HStack(spacing: 14) {
                Text(title).font(.system(size: 13)).foregroundStyle(theme.text.color).lineLimit(1).truncationMode(.middle).frame(width: 210, alignment: .leading)
                GeometryReader { g in RoundedRectangle(cornerRadius: 3).fill(theme.working.color.opacity(isHovered ? 0.75 : 0.45)).frame(width: size.isEmpty ? 0 : max(3, g.size.width * share), height: 10).frame(maxHeight: .infinity) }
                Text(size).frame(width: 66, alignment: .trailing)
                if !count.isEmpty { Text(count).frame(width: 78, alignment: .trailing) }
            }
            .font(.system(size: 12)).monospacedDigit().foregroundStyle(theme.muted.color).lineLimit(1)
            .padding(.horizontal, 8).frame(height: 28).background(RoundedRectangle(cornerRadius: 6).fill(theme.text.color.opacity(isHovered ? 0.05 : 0))).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, -8).onHover { isHovered = $0 }
    }
}

/// How a table is built.
private struct StructureView: View {
    let browser: Browser, table: Relation, facts: TableFacts
    @Environment(\.theme) private var theme
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 0) {
                    if let n = table.note { Text(n).font(.system(size: 13)).foregroundStyle(theme.text.color).textSelection(.enabled).padding(.bottom, 12) }
                    Line { title("Column"); title("Type"); title("Default"); title("Notes") }
                    ForEach(facts.columns) { c in
                        Line {
                            HStack(spacing: 6) { Text(c.name).fontWeight(.medium).foregroundStyle(theme.text.color); if facts.primaryKey.contains(c.name) { Image(systemName: "key.fill").font(.system(size: 9)).help("Part of the primary key") } }
                            Text(shortType(c.type)).help(c.values.isEmpty ? c.type : c.values.joined(separator: ", "))
                            Text(c.standard ?? "").font(.system(size: 11.5, design: .monospaced)).help(c.standard ?? "")
                            HStack(spacing: 8) {
                                if let l = facts.link(of: c.name), let t = browser.catalog?[l.table] { Button { browser.go(to: t, structure: true) } label: { HStack(spacing: 3) { Text(t.name); Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)) }.foregroundStyle(theme.working.color) }.buttonStyle(.plain).help("Names a row in \(t.name)") }
                                Text([c.isGenerated ? "worked out" : nil, c.isRequired ? nil : "can be null", c.note].compactMap(\.self).joined(separator: ", ")).help(c.note ?? "")
                            }
                        }
                    }
                }
                if !facts.indexes.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Line { title("Index"); title("Columns"); title("Size"); title("Notes") }
                        ForEach(facts.indexes, id: \.name) { i in Line { Text(i.name).foregroundStyle(theme.text.color); Text(i.columns.isEmpty ? "an expression" : i.columns.joined(separator: ", ")); Text(shortSize(i.bytes)); Text([i.isPrimary ? "primary key" : i.isUnique ? "unique" : nil, i.isPartial ? "only some rows" : nil].compactMap(\.self).joined(separator: ", ")) }.help(i.text) }
                    }
                }
                let here = facts.references.compactMap { l in browser.catalog?[l.table].map { (l, $0) } }
                if !here.isEmpty { VStack(alignment: .leading, spacing: 8) { title("Referenced by"); Wrap { ForEach(here, id: \.0) { l, t in Button(t.name) { browser.go(to: t, structure: true) }.buttonStyle(WordButton()).help("By \(l.target.joined(separator: ", "))") } } } }
                if !facts.checks.isEmpty { VStack(alignment: .leading, spacing: 6) { title("Checks"); ForEach(facts.checks, id: \.self) { Text($0).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(theme.text.color).textSelection(.enabled) } } }
            }
            .padding(.horizontal, 16).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12.5)).foregroundStyle(theme.muted.color)
    }
    private func title(_ s: String) -> some View { Text(s).font(.system(size: 12, weight: .medium)).foregroundStyle(theme.muted.color) }

    /// Four things in a row, under those above them.
    private struct Line<Content: View>: View {
        @ViewBuilder let content: Content
        @Environment(\.theme) private var theme
        var body: some View { Columns { content.lineLimit(1) }.frame(height: 28).overlay(alignment: .bottom) { theme.hairline.color.opacity(0.7).frame(height: 1) } }
    }
    private struct Columns: Layout {
        private static let shares = [0.28, 0.24, 0.24, 0.24]
        func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { CGSize(width: p.width ?? 700, height: p.height ?? 28) }
        func placeSubviews(in b: CGRect, proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            var x = b.minX, width = min(b.width, 1100)
            width = max(width, 420)
            for (v, share) in zip(subviews, Self.shares) { v.place(at: CGPoint(x: x, y: b.midY), anchor: .leading, proposal: ProposedViewSize(width: width * share - 14, height: b.height)); x += width * share }
        }
    }
}
