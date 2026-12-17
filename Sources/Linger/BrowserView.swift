import AppKit
import LingerCore
import SwiftUI

/// A database in the window: the line with the statement, what is said about it, and the rows.
@MainActor final class BrowserView: NSView {
    let model: Model, grid: GridView, field: SQLField
    private let steps: NSHostingView<AnyView>, more: NSHostingView<AnyView>, cover: NSHostingView<AnyView>, empty: NSHostingView<AnyView>
    let message: NSHostingView<AnyView>, tools: NSHostingView<AnyView>, details: NSHostingView<AnyView>, bar: NSHostingView<AnyView>
    private let state = ToolState(), edge = NSView()
    private(set) var browser: Browser?
    private var watch: Watch?
    private static let toolsHeight = 38.0, detailsWidth = 320.0, barHeight = 42.0
    /// Whose rows were on screen last.
    private var table: UInt32?

    init(model: Model) {
        self.model = model; grid = GridView(model: model); field = SQLField(model: model)
        func host() -> NSHostingView<AnyView> { let v = NSHostingView(rootView: AnyView(EmptyView())); v.sizingOptions = []; v.safeAreaRegions = []; return v }
        steps = host(); more = host(); message = host(); cover = host(); empty = host(); tools = host(); details = host(); bar = host()
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        wantsLayer = true; clipsToBounds = true; edge.wantsLayer = true
        for v in [steps, field, more, message, tools, grid, empty, details, edge, cover, bar] as [NSView] { addSubview(v) }
        field.onHeight = { [weak self] in self?.needsLayout = true }; field.onRun = { [weak self] in self?.finishEditing() }
        field.onLeave = { [weak self] in self?.grid.chooseFirst(); self?.focusRows() }; field.onFocus = { [weak self] in self?.wasInField = true }; grid.rows.onFocus = { [weak self] in self?.wasInField = false }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    func show(_ b: Browser?) {
        guard b !== browser else { return }
        browser = b; state.filter = nil; state.search = b?.page.look?.search ?? ""
        grid.show(b); field.show(b)
        guard let b else { watch?.end(); return }
        b.onWrite = { [weak self] in self?.focusField() }; b.onLeaveUp = { [weak self] in self?.focusField() }
        b.onShow = { [weak self, weak b] since in DispatchQueue.main.async { if let self, b === self.browser { self.takeKeyboard(since) } } }
        b.onLeave = { [weak self, weak b] in if let self, b === self.browser { self.grid.finishEditing() } }
        b.onFilter = { [weak self] in self?.state.filter = .init(column: $0) }
        func put(_ v: NSHostingView<AnyView>, _ view: some View) { v.rootView = AnyView(view.frame(maxWidth: .infinity, maxHeight: .infinity).modifier(Themed(model: model))) }
        put(steps, Steps(browser: b)); put(more, MoreButtons(model: model, browser: b)); put(message, MessageLine(browser: b)); put(tools, Tools(browser: b, state: state) { [weak self] in self?.focusRows() })
        put(details, DetailsPanel(browser: b, edit: { [weak self] in self?.edit($0) })); put(cover, Cover(model: model, browser: b)); put(empty, NoRows(browser: b)); put(bar, BottomBar(browser: b) { [weak self] in self?.saveChanges() })
        watch?.end(); watch = Watch { [weak self] in self?.look() }
    }

    /// Reads everything the arrangement depends on.
    private func look() {
        guard let b = browser else { return }
        _ = (b.problem, b.remark?.text, b.saving, b.waiting.isEmpty, b.isInTransaction, b.phase, b.page.showsStructure, b.page.rows.isEmpty, b.page.columns.isEmpty, b.page.sql, b.showsDetails, model.theme.id)
        layer?.backgroundColor = model.theme.terminal.ns.cgColor; edge.layer?.backgroundColor = model.theme.hairline.ns.cgColor
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let b = browser else { return }
        let w = bounds.width, hasBar = (!b.waiting.isEmpty || b.remark != nil) && b.phase == .open, h = bounds.height - (hasBar ? Self.barHeight : 0), line = field.height
        // It takes its place at the bottom, so nothing above it moves. A cell that would be under it comes into view again.
        if bar.isHidden == hasBar { bar.isHidden = !hasBar; if hasBar { DispatchQueue.main.async { [weak self] in self?.grid.reveal() } } }
        bar.frame = NSRect(x: 0, y: h, width: w, height: Self.barHeight)
        steps.frame = NSRect(x: 8, y: 8, width: 58, height: 34); field.frame = NSRect(x: 70, y: 8, width: max(100, w - 70 - 72), height: line); more.frame = NSRect(x: w - 68, y: 8, width: 60, height: 34)
        var y = 8 + line + 4
        let words = MessageLine.height(b, width: w); message.isHidden = words == 0; message.frame = NSRect(x: 0, y: y, width: w, height: words); y += words
        let hasPage = !b.page.sql.isEmpty && b.phase == .open
        tools.isHidden = !hasPage; tools.frame = NSRect(x: 0, y: y, width: w, height: Self.toolsHeight); let room: ToolState.Room = w < 440 ? .tiny : w < 640 ? .narrow : .wide; if state.room != room { state.room = room }
        let top = hasPage ? y + Self.toolsHeight : y + 4
        let showsRows = hasPage && !b.page.showsStructure, side = showsRows && b.showsDetails ? min(Self.detailsWidth, (w * 0.45).rounded()) : 0
        grid.isHidden = !showsRows; grid.frame = NSRect(x: 0, y: top, width: w - side, height: max(0, h - top))
        empty.isHidden = !(showsRows && b.page.rows.isEmpty); empty.frame = NSRect(x: 0, y: top + GridView.headerHeight, width: w - side, height: max(0, min(220, h - top - GridView.headerHeight)))
        details.isHidden = side == 0; details.frame = NSRect(x: w - side + 1, y: top, width: max(0, side - 1), height: max(0, h - top)); edge.isHidden = side == 0; edge.frame = NSRect(x: w - side, y: top, width: 1, height: max(0, h - top))
        cover.isHidden = showsRows; cover.frame = NSRect(x: 0, y: top, width: w, height: max(0, h - top))
    }

    // MARK: The keyboard

    func focusRows() {
        guard let window, !isHidden else { return }
        guard let b = browser, b.page.sql.isEmpty else { window.makeFirstResponder(grid.rows); return }
        // Nothing is shown yet, and nobody has asked for the line either. So finding a table can still take the keyboard.
        let isWanted = b.isBeingWritten; window.makeFirstResponder(field.text); b.isBeingWritten = isWanted
    }
    /// After a click, the keyboard goes to the rows. Whoever has begun to write somewhere else since then is left alone.
    private func takeKeyboard(_ since: Date) {
        let now = browser?.page.table?.id, isSame = now == table, writer = window?.firstResponder as? NSText; table = now
        guard model.panel == nil, grid.editor == nil else { return }
        // The search field shows something else at every pause, and the typing goes on.
        if isInTools, isSame { return }
        if writer === field.text, let at = field.focusedAt, at > since { return }
        if let writer, writer !== field.text, !writer.isDescendant(of: self), !writer.string.isEmpty { return }
        focusRows()
    }
    private var isInTools: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: tools) == true }
    /// Back to where it was, for example after ⌘K.
    func focus() { if wasInField, browser?.isDraft == true { focusField() } else { focusRows() } }
    private var wasInField = false
    func focusField() { guard let window, !isHidden else { return }; window.makeFirstResponder(field.text) }
    func focusSearch() { browser?.page.showsStructure = false; state.searches += 1 }
    /// Return in the line. What someone is still writing in a cell waits from then on, and what they see in the line is still what is run.
    private func finishEditing() {
        guard let b = browser, grid.editor != nil else { return }
        let line = b.savesFromLine && !b.isRecalled ? nil : b.sql; grid.finishEditing(); if let line, b.sql != line { b.sql = line }
    }
    /// What someone is still writing in a cell counts.
    func saveChanges() { grid.finishEditing(); browser?.save() }
    /// Something can be saved, or someone can be told why nothing is.
    var hasChanges: Bool { browser?.waiting.isEmpty == false || browser?.isDraft == true || grid.editor != nil }
    private func edit(_ column: String) { guard let p = browser?.page, let r = p.cursor?.row, let c = p.columns.firstIndex(where: { $0.name == column }) else { return }; grid.choose(GridPlace(row: r, column: c)); window?.makeFirstResponder(grid.rows); DispatchQueue.main.async { self.grid.edit() } }
    /// What the keyboard is in belongs to the database.
    var hasFocus: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) == true }
}

private struct Themed: ViewModifier { let model: Model; func body(content: Content) -> some View { content.environment(\.theme, model.theme) } }

/// What is being typed in the tools, kept outside of them so that keys and menus can reach it.
@MainActor @Observable final class ToolState {
    /// `old`: the one that is being changed.
    struct Filter: Equatable { var column: String; var old: Condition?; var test = Condition.Test.is; var value = "" }
    var filter: Filter?
    var search = ""
    var searches = 0
    /// What the field has asked for last. Its answer mustn't undo what was typed since.
    @ObservationIgnored var asked: String?
    /// Someone is searching, so the field is there even where it is only a button otherwise.
    var isSearching = false
    enum Room { case tiny, narrow, wide }
    /// There isn't always room for everything. The name of the table always comes first.
    var room = Room.wide
}

// MARK: The line on top

private struct Steps: View {
    let browser: Browser
    var body: some View {
        HStack(spacing: 2) {
            Button { browser.goBack() } label: { Image(systemName: "chevron.left").font(.system(size: 13, weight: .medium)) }.buttonStyle(QuietButton()).disabled(!browser.canGoBack).opacity(browser.canGoBack ? 1 : 0.35).help("Back (⌘[)")
            Button { browser.goForward() } label: { Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)) }.buttonStyle(QuietButton()).disabled(!browser.canGoForward).opacity(browser.canGoForward ? 1 : 0.35).help("Forward (⌘])")
        }
    }
}

private struct MoreButtons: View {
    let model: Model, browser: Browser
    var body: some View {
        HStack(spacing: 2) {
            Button { browser.reload() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(QuietButton()).disabled(browser.page.sql.isEmpty || browser.page.isOnce).opacity(browser.page.sql.isEmpty || browser.page.isOnce ? 0.35 : 1).help("Reload (⌘R)")
            Menu {
                Button("Overview") { browser.showOverview() }
                Button("Save All Rows as CSV…") { browser.askWhereToSave() }.disabled(browser.page.sql.isEmpty || browser.page.isOnce)
                Divider()
                Button("Open \(browser.name) in a Terminal") { if let d = browser.database { model.databases.open(d) } }
                Button("Read the Tables Again") { browser.learnAgain() }
                Button("Disconnect") { browser.leave() }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).buttonStyle(QuietButton()).menuIndicator(.hidden).fixedSize()
        }
    }
}

/// What went wrong, or that something is still going on.
struct MessageLine: View {
    let browser: Browser
    @Environment(\.theme) private var theme

    private static let size = 12.5, line = 15.0, gap = 2.0, buttons = 29.0
    /// What the server has to say can be very long. A question is always there as a whole, because doing the same once more is a yes to all of it.
    private static func parts(_ p: Browser.Problem) -> [(text: String, most: Int?, isMain: Bool)] {
        let isAsked = p.question != nil
        return [(p.text, isAsked ? nil : 5, true)] + [p.detail, p.hint].compactMap(\.self).map { ($0, isAsked ? nil : 3, false) }
    }
    static func height(_ b: Browser, width: Double) -> Double {
        guard let p = b.problem else { return b.saving != nil || b.isInTransaction || b.isTransactionBroken ? 30 : 0 }
        let all = parts(p), n = all.reduce(0) { $0 + min($1.most ?? .max, lines(of: $1.text, width: max(120, width - 64))) }
        return Double(n) * line + Double(all.count) * gap + 13 + (b.isInTransaction || b.isTransactionBroken ? buttons : 0)
    }
    private static func lines(of s: String, width: Double) -> Int {
        let all = NSAttributedString(string: String(s.prefix(2000)), attributes: [.font: NSFont.systemFont(ofSize: size)])
        return max(1, Int((all.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin).height / line).rounded()))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let p = browser.problem {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5)).foregroundStyle(theme.error.color)
                VStack(alignment: .leading, spacing: Self.gap) {
                    Group { ForEach(Array(Self.parts(p).enumerated()), id: \.offset) { _, s in Text(s.text).foregroundStyle(s.isMain ? theme.text.color : theme.muted.color).lineLimit(s.most) } }.textSelection(.enabled)
                    // Next to it, they would take its room.
                    if browser.isInTransaction || browser.isTransactionBroken { HStack(spacing: 8) { transaction }.padding(.top, 3) }
                }
            } else if let file = browser.saving {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 12, height: 12)
                Text("Saving all rows to \(file)…").foregroundStyle(theme.text.color).lineLimit(1)
                Button("Stop") { browser.stopSaving() }.buttonStyle(WordButton())
            } else if browser.isInTransaction { Text(browser.isTransactionBroken ? "Something in this transaction failed, so none of it can be kept." : "A transaction is open. Nobody else sees your changes yet.").foregroundStyle(theme.text.color).lineLimit(1) }
            Spacer(minLength: 8)
            if browser.problem == nil { transaction }
        }
        .font(.system(size: Self.size)).padding(.leading, 16).padding(.trailing, 10)
    }
    @ViewBuilder private var transaction: some View {
        if browser.isInTransaction || browser.isTransactionBroken {
            Button("Roll Back") { browser.endTransaction(keep: false) }.buttonStyle(WordButton())
            // Below a question, it would look like the answer.
            if !browser.isTransactionBroken { Button("Commit") { browser.endTransaction(keep: true) }.buttonStyle(WordButton(weight: browser.isAsking ? .plain : .strong)) }
        }
    }
}

/// What has just been done, and what has been changed in the rows and isn't saved yet. It stands below them, so they never move.
struct BottomBar: View {
    let browser: Browser, save: () -> Void
    @Environment(\.theme) private var theme
    var body: some View {
        let n = browser.unsaved, places = browser.places, hidden = browser.hidden.count, isHere = browser.canTakeBack && !browser.isAsking && !browser.isDraft, more = n > 1
        HStack(spacing: 9) {
            if let r = browser.remark {
                Image(systemName: r.isDone ? "checkmark" : "info.circle").font(.system(size: r.isDone ? 10 : 11.5, weight: r.isDone ? .bold : .regular)).foregroundStyle(r.isDone ? theme.done.color : theme.muted.color).frame(width: 11)
                Text(r.text).foregroundStyle(theme.text.color).lineLimit(2).help(r.text)
                if let b = r.button { Button(b) { browser.act() }.buttonStyle(WordButton()).fixedSize() }
            } else {
                let mark = RoundedRectangle(cornerRadius: 2.5).fill(theme.terminal.mixed(with: theme.working, 0.5).color).frame(width: 9, height: 9).padding(.horizontal, 1)
                let count = Self.count(n), all = Text(Self.words(n, places)), short = Text(count + (more ? " aren’t saved yet" : " isn’t saved yet"))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) { mark; all; if isHere { Text(more ? "Esc takes the last one back" : "Esc takes it back").foregroundStyle(theme.muted.color) } }
                    HStack(spacing: 9) { mark; all }; HStack(spacing: 9) { mark; short }; HStack(spacing: 9) { mark; Text(count) }; Text(count)
                }
                .foregroundStyle(theme.text.color).monospacedDigit().lineLimit(1)
                if hidden > 0 { Button(hidden == 1 ? "Show It" : "Show Them") { browser.showHidden() }.buttonStyle(WordButton()).fixedSize() }
            }
            Spacer(minLength: 8)
            if n > 0 {
                // Esc only takes back what is on screen.
                if more || !isHere { Button(more ? "Take All Back" : "Take It Back") { browser.takeBack() }.buttonStyle(WordButton()).fixedSize() }
                Button { save() } label: { HStack(spacing: 6) { Text(browser.isSaving ? "Saving…" : "Save"); if !browser.isSaving { Text("⌘S").opacity(0.65) } } }.buttonStyle(WordButton(weight: .strong)).disabled(browser.isSaving).fixedSize()
            }
        }
        .font(.system(size: 12.5)).padding(.leading, 16).padding(.trailing, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.raised.color).overlay(alignment: .top) { theme.hairline.color.frame(height: 1) }
    }
    private static func count(_ n: Int) -> String { n == 1 ? "1 change" : "\(n) changes" }
    /// Says where they are when it isn't what is on screen: "3 changes aren’t saved yet: 1 in users and 2 in orders".
    static func words(_ n: Int, _ places: [(table: String, count: Int)]) -> String {
        let end = n == 1 ? " isn’t saved yet" : " aren’t saved yet"
        switch places.count {
        case 0: return count(n) + end
        case 1: return "\(count(n)) in \(places[0].table)\(end)"
        case 2, 3: return "\(count(n))\(end): \(places.map { "\($0.count) in \($0.table)" }.formatted(.list(type: .and)))"
        default: return "\(count(n)) in \(places.count) tables\(end)"
        }
    }
}

// MARK: What is shown, and how to narrow it down

private struct Tools: View {
    let browser: Browser
    @Bindable var state: ToolState
    let leave: () -> Void
    @Environment(\.theme) private var theme
    @FocusState private var isSearching: Bool

    var body: some View {
        let p = browser.page
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: p.table == nil ? "text.page" : p.table!.isView ? "eye" : "tablecells").font(.system(size: 12)).foregroundStyle(theme.muted.color)
                Text(p.table?.name ?? "Result").font(.system(size: 14, weight: .semibold)).foregroundStyle(theme.text.color).lineLimit(1).truncationMode(.middle).help(p.table?.note ?? p.table.map { $0.schema + "." + $0.name } ?? "").frame(minWidth: 46).layoutPriority(1)
            }
            .layoutPriority(2)
            if p.look != nil {
                if state.room == .tiny { Button { p.showsStructure.toggle() } label: { Image(systemName: "list.bullet.rectangle") }.buttonStyle(QuietButton(isOn: p.showsStructure)).help(p.showsStructure ? "Back to the rows" : "Structure") }
                else { HStack(spacing: 2) { side("Rows", false); side("Structure", true) }.fixedSize() }
                if !p.showsStructure, state.room != .tiny || !isSearchOpen {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(p.look?.conditions ?? [], id: \.self) { c in Chip(words: c.words(p.facts), change: { open(c) }) { browser.remove(c) } }
                            Button { state.filter = .init(column: p.cursor.flatMap { c in p.columns.indices.contains(c.column) ? p.columns[c.column].name : nil } ?? p.columns.first?.name ?? "") } label: { HStack(spacing: 4) { Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11)); if state.room == .wide { Text("Filter").font(.system(size: 12)) } }.padding(.horizontal, 6) }.buttonStyle(QuietButton()).help("Show only some of the rows")
                                .popover(isPresented: Binding { state.filter != nil } set: { if !$0 { state.filter = nil } }, arrowEdge: .bottom) { FilterForm(browser: browser, state: state).environment(\.theme, theme) }
                        }
                        .frame(height: 38)
                    }
                    .scrollBounceBehavior(.basedOnSize).layoutPriority(1)
                }
            }
            Spacer(minLength: 0)
            if p.look != nil, !p.showsStructure { search.layoutPriority(0.5) }
            if !p.showsStructure, !p.columns.isEmpty, state.room == .wide { Text(p.look == nil && p.seconds > 0 ? "\(p.countWords), \(duration(p.seconds))" : p.countWords).font(.system(size: 12)).monospacedDigit().foregroundStyle(theme.muted.color).lineLimit(1).fixedSize().layoutPriority(1.5) }
            if !p.showsStructure { Button { browser.showsDetails.toggle() } label: { Image(systemName: "sidebar.right") }.buttonStyle(QuietButton(isOn: browser.showsDetails)).help("Everything in the chosen row (Space)") }
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .onChange(of: ObjectIdentifier(p)) { let s = p.look?.search ?? ""; if !isSearching || s != state.asked { state.search = s }; if state.filter?.old != nil { state.filter = nil } }
        .onChange(of: state.searches) { state.isSearching = true; isSearching = true }
        .onChange(of: isSearching) { if !$1 { state.isSearching = false } }
    }
    private var isSearchOpen: Bool { state.room == .wide || state.isSearching || !state.search.isEmpty }

    private func side(_ title: String, _ isStructure: Bool) -> some View {
        let isOn = browser.page.showsStructure == isStructure
        return Button { browser.page.showsStructure = isStructure } label: {
            Text(title).font(.system(size: 12, weight: isOn ? .medium : .regular)).foregroundStyle(isOn ? theme.text.color : theme.muted.color).padding(.horizontal, 8).frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(isOn ? theme.text.color.opacity(0.09) : .clear)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    private func open(_ c: Condition) { if case .test(let column, let test, let value) = c { state.filter = .init(column: column, old: c, test: test, value: value) } }

    @ViewBuilder private var search: some View {
        if isSearchOpen { searchField.onAppear { if state.isSearching { DispatchQueue.main.async { isSearching = true } } } }
        else { Button { state.searches += 1 } label: { Image(systemName: "magnifyingglass") }.buttonStyle(QuietButton()).help("Search rows (⌘F)") }
    }
    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(theme.muted.color)
            TextField("", text: $state.search).textFieldStyle(.plain).background(alignment: .leading) { if state.search.isEmpty { Prompt("Search rows") } }.font(.system(size: 12)).accessibilityLabel("Search rows").foregroundStyle(theme.text.color).focused($isSearching)
                .onSubmit { search(state.search); leave() }.onExitCommand { state.search = browser.page.look?.search ?? ""; leave() }
            if !state.search.isEmpty { Button { state.search = ""; browser.search("") } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(theme.muted.color) }.buttonStyle(.plain).help("Show all again") }
        }
        .padding(.horizontal, 8).frame(minWidth: 110, idealWidth: 170, maxWidth: 190).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6).fill(theme.raised.color)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isSearching ? theme.working.color.opacity(0.75) : theme.hairline.color))
        .task(id: state.search) { guard isSearching, state.search != browser.page.look?.search ?? "" else { return }; try? await Task.sleep(for: .seconds(0.4)); if !Task.isCancelled { search(state.search) } }
    }
    private func search(_ words: String) { state.asked = words; browser.search(words) }
}

/// "12 ms", "3.4 s"
func duration(_ s: Double) -> String { s < 0.0995 ? "\(max(1, Int((s * 1000).rounded()))) ms" : s < 0.9995 ? "\(Int((s * 100).rounded()) * 10) ms" : s < 60 ? String(format: "%.1f s", s) : "\(Int(s) / 60)m \(Int(s) % 60)s" }

/// One condition. A click changes it, the cross takes it away.
private struct Chip: View {
    let words: (column: String, test: String, value: String), change: () -> Void, remove: () -> Void
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        HStack(spacing: 2) {
            Button(action: change) {
                (Text(words.column).foregroundStyle(theme.text.color) + Text(words.test.isEmpty ? "" : " \(words.test)").foregroundStyle(theme.muted.color) + Text(words.value.isEmpty ? "" : " \(words.value)").foregroundStyle(theme.text.color).fontWeight(.medium))
                    .font(.system(size: 12)).lineLimit(1).frame(maxWidth: 260).fixedSize()
            }
            .buttonStyle(.plain)
            Button(action: remove) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(isHovered ? theme.text.color : theme.muted.color).frame(width: 18, height: 22).contentShape(Rectangle()) }.buttonStyle(.plain).help("Take this away")
        }
        .padding(.leading, 8).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6).fill(theme.working.color.opacity(isHovered ? 0.24 : 0.16)))
        .onHover { isHovered = $0 }
    }
}

/// Which rows: a column, how to compare it, and with what.
private struct FilterForm: View {
    let browser: Browser
    @Bindable var state: ToolState
    @Environment(\.theme) private var theme
    @FocusState private var isWriting: Bool

    var body: some View {
        let f = state.filter ?? .init(column: ""), facts = browser.page.facts, column = facts?[f.column], isDate = column.map { [.moment, .day].contains($0.kind) } ?? false
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("", selection: binding(\.column)) { ForEach(facts?.columns ?? []) { Text($0.name).tag($0.name) } }.labelsHidden().frame(width: 170)
                Picker("", selection: binding(\.test)) { ForEach(tests(column), id: \.self) { Text(Condition.words($0, isDate: isDate)).tag($0) } }.labelsHidden().frame(width: 120)
            }
            if f.test != .isNull, f.test != .isNotNull {
                TextField("", text: binding(\.value), prompt: Text(isDate ? "2026-12-17" : column?.kind == .number ? "A number" : "A value")).textFieldStyle(.roundedBorder).frame(width: 298).focused($isWriting).onSubmit(add)
                if let values = column?.values, !values.isEmpty, [.is, .isNot].contains(f.test) {
                    Wrap { ForEach(values.prefix(16), id: \.self) { v in Button(v.isEmpty ? "(empty)" : v.count > 30 ? v.prefix(29) + "…" : v) { state.filter?.value = v; add() }.buttonStyle(WordButton()) } }.frame(width: 298, alignment: .leading)
                }
            }
            HStack { Spacer(); Button(f.old == nil ? "Add" : "Change") { add() }.keyboardShortcut(.defaultAction) }.frame(width: 298)
        }
        .padding(14).onAppear { isWriting = true }
    }
    private func tests(_ c: Column?) -> [Condition.Test] {
        switch c?.kind { case .moment: [.is, .more, .less, .atLeast, .atMost, .isNull, .isNotNull]; case .number, .day, .time: [.is, .isNot, .more, .less, .atLeast, .atMost, .isNull, .isNotNull]; case .flag, .choice, .uuid: [.is, .isNot, .isNull, .isNotNull]; default: [.is, .isNot, .contains, .lacks, .begins, .isNull, .isNotNull] }
    }
    private func binding<T>(_ path: WritableKeyPath<ToolState.Filter, T>) -> Binding<T> { Binding { (state.filter ?? .init(column: ""))[keyPath: path] } set: { state.filter?[keyPath: path] = $0; if path == \ToolState.Filter.column, let f = state.filter, !tests(browser.page.facts?[f.column]).contains(f.test) { state.filter?.test = .is } } }
    private func add() {
        guard let f = state.filter else { return }
        let isPlain = f.test == .isNull || f.test == .isNotNull, all = Condition.meant(f.column, f.test, isPlain ? "" : f.value, browser.page.facts)
        if !isPlain, f.value.isEmpty, browser.page.facts?[f.column].map({ ![.text, .choice, .other].contains($0.kind) }) ?? true { return }
        if let old = f.old { browser.replace(old, with: all) } else { browser.add(all) }
        state.filter = nil
    }
}

/// Puts things next to each other and goes on in the next line.
struct Wrap: Layout {
    var gap = 6.0
    private func places(_ width: Double, _ subviews: Subviews) -> (all: [CGPoint], size: CGSize) {
        var x = 0.0, y = 0.0, line = 0.0, most = 0.0, all: [CGPoint] = []
        for v in subviews { let s = v.sizeThatFits(.unspecified); if x > 0, x + s.width > width { x = 0; y += line + gap; line = 0 }; all.append(CGPoint(x: x, y: y)); x += s.width + gap; line = max(line, s.height); most = max(most, x - gap) }
        return (all, CGSize(width: most, height: y + line))
    }
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(p.width ?? .infinity, subviews).size }
    func placeSubviews(in b: CGRect, proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) { for (v, at) in zip(subviews, places(b.width, subviews).all) { v.place(at: CGPoint(x: b.minX + at.x, y: b.minY + at.y), proposal: .unspecified) } }
}

private struct NoRows: View {
    let browser: Browser
    @Environment(\.theme) private var theme
    var body: some View {
        let l = browser.page.look, isNarrowed = l.map { !$0.conditions.isEmpty || !$0.search.isEmpty } ?? false
        VStack(spacing: 10) {
            Text(isNarrowed ? "No rows like that" : l == nil ? "No rows" : "This table is empty").font(.system(size: 13)).foregroundStyle(theme.muted.color)
            if isNarrowed { Button("Show All Rows") { browser.clearConditions() }.buttonStyle(WordButton()) }
        }
    }
}
