import AppKit
import LingerCore

/// Does something now, and again whenever what it has looked at changes.
@MainActor final class Watch {
    private let body: @MainActor () -> Void
    private var isOver = false
    init(_ body: @escaping @MainActor () -> Void) { self.body = body; run() }
    private func run() {
        guard !isOver else { return }
        withObservationTracking { body() } onChange: { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.run() } } }
    }
    func end() { isOver = true }
}

final class MenuAction: NSMenuItem {
    private let body: () -> Void
    init(_ title: String, isOn: Bool = false, _ body: @escaping () -> Void) { self.body = body; super.init(title: title, action: #selector(go), keyEquivalent: ""); target = self; state = isOn ? .on : .off }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func go() { body() }
}

/// A pull that goes on as long as the pointer rests outside.
@MainActor final class Pull {
    private var last: NSEvent?, timer: Timer?, body: (NSEvent) -> Void = { _ in }
    func go(_ event: NSEvent, in view: NSView, _ body: @escaping (NSEvent) -> Void) {
        last = event; self.body = body; body(event)
        if view.visibleRect.contains(view.convert(event.locationInWindow, from: nil)) { timer?.invalidate(); timer = nil }
        else if timer == nil {
            let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in MainActor.assumeIsolated { if let self, let last = self.last { self.body(last) } } }
            RunLoop.main.add(t, forMode: .common); timer = t
        }
    }
    func end() { last = nil; timer?.invalidate(); timer = nil }
}

/// Fonts and colours of the grid, worked out once for a theme and a text size.
@MainActor final class GridStyle {
    let theme: Theme, size: Double, row: Double
    let font: NSFont, mono: NSFont, small: NSFont, name: NSFont, tag: NSFont
    let ground: NSColor, text: NSColor, muted: NSColor, faint: NSColor, link: NSColor, line: NSColor, hover: NSColor, chosen: NSColor, pending: NSColor, gone: NSColor
    private var tags: [TagTone: (ink: NSColor, ground: NSColor)] = [:], symbols: [String: NSImage] = [:]
    /// Blue, violet, teal, pink, olive, sky. No green and no red, which say that something is good or bad.
    private static let hues: [Double] = [252, 304, 198, 345, 118, 228]

    init(_ theme: Theme, size: Double) {
        self.theme = theme; self.size = size; row = (size * 1.2 + 13).rounded()
        font = .monospacedDigitSystemFont(ofSize: size, weight: .regular); mono = .monospacedSystemFont(ofSize: size - 1, weight: .regular)
        small = .monospacedDigitSystemFont(ofSize: max(9, size - 1.5), weight: .regular); name = .systemFont(ofSize: size - 0.5, weight: .semibold); tag = .systemFont(ofSize: size - 0.5, weight: .medium)
        ground = theme.terminal.ns; text = theme.text.ns; muted = theme.muted.ns; faint = theme.muted.mixed(with: theme.terminal, 0.3).ns; link = theme.working.ns
        line = theme.terminal.mixed(with: theme.text, theme.isDark ? 0.055 : 0.07).ns; hover = theme.terminal.mixed(with: theme.text, 0.035).ns
        chosen = theme.terminal.mixed(with: theme.selection, theme.isDark ? 0.5 : 0.45).ns; pending = theme.terminal.mixed(with: theme.working, 0.22).ns; gone = theme.terminal.mixed(with: theme.error, 0.2).ns
    }

    func colour(_ tone: CellPart.Tone) -> NSColor { switch tone { case .plain: text; case .faint: muted; case .key: link; case .text: theme.ansi[2].ns; case .number: theme.ansi[5].ns } }
    func colours(_ t: TagTone) -> (ink: NSColor, ground: NSColor) {
        if let c = tags[t] { return c }
        let back = theme.terminal, c: (RGB, RGB) = switch t {
        case .good: (theme.done, back.mixed(with: theme.done, 0.13))
        case .bad: (theme.error, back.mixed(with: theme.error, 0.14))
        case .quiet: (theme.muted, back.mixed(with: theme.text, 0.07))
        case .hue(let i): { let ink = RGB.readable(hue: Self.hues[i % Self.hues.count], strength: 0.09, contrast: theme.isDark ? 6.5 : 5.2, on: back); return (ink, back.mixed(with: ink, 0.13)) }()
        }
        tags[t] = (c.0.ns, c.1.ns); return tags[t]!
    }
    func symbol(_ name: String, _ size: Double, _ weight: NSFont.Weight, _ colour: NSColor) -> NSImage {
        let key = "\(name) \(size) \(weight.rawValue) \(colour.hashValue)"
        if let i = symbols[key] { return i }
        let i = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight).applying(.init(paletteColors: [colour]))) ?? NSImage()
        symbols[key] = i; return i
    }
    func words(_ s: String, _ font: NSFont, _ colour: NSColor) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: font, .init(kCTForegroundColorAttributeName as String): colour.cgColor]) }
}

extension NSImage {
    /// In the middle of this place, the right way up.
    func draw(middle: NSPoint, alpha: Double = 1) { draw(in: NSRect(x: (middle.x - size.width / 2).rounded(), y: (middle.y - size.height / 2).rounded(), width: size.width, height: size.height), from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil) }
}

/// The rows of a page: names on top, numbers on the left, and only what can be seen is drawn.
@MainActor final class GridView: NSView {
    let model: Model
    private(set) var style: GridStyle
    private(set) var browser: Browser?
    private(set) var page: Page?
    private(set) lazy var rows = GridRows(self)
    private(set) lazy var header = GridHeader(self)
    private(set) lazy var gutter = GridGutter(self)
    let scroll = NSScrollView()
    /// Where each column begins, and where the last one ends.
    private(set) var edges: [Double] = [0]
    /// What each column needs, and what it gets at most by itself.
    private var fits: [(want: Double, most: Double)] = []
    private var shown: (page: ObjectIdentifier, version: Int, columns: [GridColumn], cursor: GridPlace?)?
    private var watch: Watch?
    private(set) var editor: CellEditor?
    /// The next choice doesn't move what is on screen, or goes sideways even when whole rows are chosen.
    private var staysPut = false, goesAside = false
    static let headerHeight = 31.0

    init(model: Model) {
        self.model = model; style = GridStyle(model.theme, size: model.settings.usableFontSize - 0.5)
        super.init(frame: .zero)
        wantsLayer = true; clipsToBounds = true
        scroll.documentView = rows; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true; scroll.automaticallyAdjustsContentInsets = false; scroll.contentView.postsBoundsChangedNotifications = true
        for v in [scroll, header, gutter] as [NSView] { addSubview(v) }
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.scrolled() } }
        watch = Watch { [weak self] in self?.look() }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    func show(_ b: Browser?) { finishEditing(); browser = b; watch?.end(); watch = Watch { [weak self] in self?.look() } }
    /// The rows on screen follow the page a moment later. Until then, nothing can be done to them, because it would be done to those of the new page.
    var isCurrent: Bool { page != nil && browser?.page === page }

    // MARK: Keeping up

    private func look() {
        let size = model.settings.usableFontSize - 0.5
        var isNew = false
        if model.theme.id != style.theme.id || size != style.size { style = GridStyle(model.theme, size: size); isNew = true }
        guard let b = browser else { page = nil; return }
        let p = b.page, state = (ObjectIdentifier(p), p.version, p.columns, p.cursor)
        _ = (p.anchor, p.sorted, p.look?.order, b.changed, b.going, p.widths)
        let isOther = shown?.page != state.0
        if isOther { finishEditing(); rows.letGo(); gutter.letGo() }
        page = p
        // A shorter table moves the view by itself, and that is remembered as if someone had scrolled.
        let start = p.scroll
        if isOther || isNew || shown?.columns != state.2 || shown?.version != state.1 && fits.isEmpty { measure() }
        if isOther || isNew || shown?.version != state.1 { rows.forget() }
        place()
        if isOther { scroll.contentView.scroll(to: limited(start)); scroll.reflectScrolledClipView(scroll.contentView) } else if shown?.cursor != state.3, !staysPut { reveal() }
        staysPut = false; goesAside = false
        if !isOther, shown?.version != state.1 { followEditor() }
        shown = state
        for v in [scroll, gutter] as [NSView] { v.alphaValue = b.isSlow ? 0.45 : 1 }
        for v in [self, rows, header, gutter] as [NSView] { v.needsDisplay = true }
    }

    private func limited(_ p: NSPoint) -> NSPoint { NSPoint(x: max(0, min(p.x, rows.frame.width - scroll.contentSize.width)), y: max(0, min(p.y, rows.frame.height - scroll.contentSize.height))) }

    private func scrolled() {
        let o = scroll.contentView.bounds.origin
        page?.scroll = o; header.setBoundsOrigin(NSPoint(x: o.x, y: 0)); gutter.setBoundsOrigin(NSPoint(x: 0, y: o.y)); header.needsDisplay = true; gutter.needsDisplay = true
        rows.pointerMoved()
        if let page, page.hasMore, o.y + scroll.contentSize.height > Double(page.rows.count - 40) * style.row { browser?.more() }
    }

    // MARK: Places

    private var gutterWidth: Double { let digits = Double(max(2, String(page?.rows.count ?? 0).count)); return (digits * style.size * 0.6 + 22).rounded() }

    override func layout() { super.layout(); place() }
    private func place() {
        let g = gutterWidth, h = Self.headerHeight
        header.frame = NSRect(x: g, y: 0, width: max(0, bounds.width - g), height: h); gutter.frame = NSRect(x: 0, y: h, width: g, height: max(0, bounds.height - h)); scroll.frame = NSRect(x: g, y: h, width: max(0, bounds.width - g), height: max(0, bounds.height - h))
        share()
        let size = NSSize(width: max(edges.last! + 24, scroll.contentSize.width), height: max(Double(page?.rows.count ?? 0) * style.row + 16, scroll.contentSize.height))
        if rows.frame.size != size { rows.setFrameSize(size) }
        let o = scroll.contentView.bounds.origin
        header.setBoundsOrigin(NSPoint(x: o.x, y: 0)); gutter.setBoundsOrigin(NSPoint(x: 0, y: o.y))
        header.placeTips()
    }

    /// What each column needs for its name and the first rows.
    private func measure() {
        guard let page else { fits = []; return }
        fits = page.columns.enumerated().map { c, column in
            let most: Double = switch column.kind { case .uuid: 128; case .json: 260; case .bytes: 160; default: 280 }
            var want = header.width(of: column)
            for r in page.rows.prefix(60) { want = max(want, rows.width(of: r[c], in: column)); if want > 900 { break } }
            return (want.rounded(.up), most * style.size / 12.5)
        }
    }
    /// Columns that had to be cut short get what is left over.
    private func share() {
        guard let page, fits.count == page.columns.count else { edges = [0]; return }
        var widths = zip(page.columns, fits).map { c, f in page.widths[c.name] ?? max(44, min(f.want, f.most)) }
        let open = fits.indices.filter { page.widths[page.columns[$0].name] == nil && page.columns[$0].kind != .uuid && fits[$0].want > widths[$0] }
        var left = Double(scroll.contentSize.width) - 24 - widths.reduce(0.0, +)
        if left > 0 {
            func missing(_ i: Int) -> Double { fits[i].want - widths[i] }
            for (n, i) in open.sorted(by: { missing($0) < missing($1) }).enumerated() { let more = min(missing(i), (left / Double(open.count - n)).rounded(.down)); widths[i] += more; left -= more }
        }
        let new = widths.reduce(into: [0]) { $0.append($0.last! + $1) }
        // Each text was cut to the room it had.
        if new != edges { edges = new; rows.forget() }
    }
    func fit(_ c: Int) { guard let page, fits.indices.contains(c) else { return }; page.widths[page.columns[c].name] = min(fits[c].want, 900) }

    func column(at x: Double) -> Int? { guard edges.count > 1, x >= 0, x < edges.last! else { return nil }; return (edges.firstIndex { $0 > x } ?? edges.count) - 1 }
    func place(at p: NSPoint) -> GridPlace? { guard let page, let c = column(at: p.x), p.y >= 0, case let r = Int(p.y / style.row), r < page.rows.count else { return nil }; return GridPlace(row: r, column: c) }
    func rect(_ p: GridPlace) -> NSRect { guard edges.indices.contains(p.column + 1) else { return .zero }; return NSRect(x: edges[p.column], y: Double(p.row) * style.row, width: edges[p.column + 1] - edges[p.column], height: style.row) }

    /// Brings the chosen cell into view, and no more than that.
    func reveal() {
        guard let page, let c = page.cursor, page.rows.indices.contains(c.row), edges.indices.contains(c.column + 1) else { return }
        var r = rect(c), view = scroll.contentView.bounds; r.size.width = min(r.width, view.width)
        if page.anchor?.column == edges.count - 2, c.column == 0, !goesAside { r.origin.x = view.minX; r.size.width = 1 }
        if r.minY < view.minY { view.origin.y = r.minY } else if r.maxY > view.maxY { view.origin.y = r.maxY - view.height }
        if r.minX < view.minX { view.origin.x = r.minX } else if r.maxX > view.maxX { view.origin.x = r.maxX - view.width }
        let o = limited(view.origin)
        if o != scroll.contentView.bounds.origin { scroll.contentView.scroll(to: o); scroll.reflectScrolledClipView(scroll.contentView) }
    }

    // MARK: Choosing

    /// The rows and columns that are chosen.
    var chosen: (rows: ClosedRange<Int>, columns: ClosedRange<Int>)? {
        guard let page, let c = page.cursor, page.rows.indices.contains(c.row), page.columns.indices.contains(c.column) else { return nil }
        let a = page.anchor ?? c
        return (min(a.row, c.row)...min(page.rows.count - 1, max(a.row, c.row)), min(a.column, c.column)...min(page.columns.count - 1, max(a.column, c.column)))
    }
    func choose(_ p: GridPlace?, extend: Bool = false) {
        guard let page else { return }
        goesAside = p?.column != page.cursor?.column
        page.anchor = extend ? page.anchor ?? page.cursor : nil
        page.cursor = p
    }
    /// The first one that can be seen.
    func chooseFirst() {
        guard let page, page.cursor == nil, !page.rows.isEmpty, !page.columns.isEmpty else { return }
        if let l = page.lost { page.cursor = GridPlace(row: min(l.row, page.rows.count - 1), column: min(l.column, page.columns.count - 1)); return }
        let o = scroll.contentView.bounds.origin, c = column(at: max(0, o.x)) ?? 0
        page.cursor = GridPlace(row: max(0, min(page.rows.count - 1, Int((o.y / style.row).rounded(.up)))), column: edges.indices.contains(c) && edges[c] < o.x ? min(page.columns.count - 1, c + 1) : c)
    }
    func chooseRow(_ r: Int, extend: Bool = false) {
        guard let page, page.rows.indices.contains(r), !page.columns.isEmpty else { return }
        page.anchor = GridPlace(row: extend ? page.anchor?.row ?? page.cursor?.row ?? r : r, column: page.columns.count - 1); page.cursor = GridPlace(row: r, column: 0)
    }
    /// All of them are chosen through their numbers.
    var hasWholeRows: Bool { guard let page, page.anchor != nil, let s = chosen else { return false }; return s.columns.count == page.columns.count }
    func step(_ columns: Int) { if let page, let c = page.cursor { choose(GridPlace(row: c.row, column: max(0, min(page.columns.count - 1, c.column + columns)))) } }
    func chooseAll() { guard let page, !page.rows.isEmpty, !page.columns.isEmpty else { return }; staysPut = page.cursor != GridPlace(row: 0, column: 0); page.anchor = GridPlace(row: page.rows.count - 1, column: page.columns.count - 1); page.cursor = GridPlace(row: 0, column: 0) }

    // MARK: Taking along

    enum Form { case plain, names, json, insert }
    func copyChosen(_ form: Form = .plain) {
        guard let page, let s = chosen else { return }
        let columns = Array(page.columns[s.columns]), rows = page.rows[s.rows].map { Array($0[s.columns]) }
        let text: String
        switch form {
        case .plain: text = rows.count == 1 && columns.count == 1 ? rows[0][0] ?? "" : asTable(nil, rows)
        case .names: text = asTable(columns.map(\.name), rows)
        case .json: text = asJSON(columns.map { $0.column ?? Column(number: 0, name: $0.name, type: $0.type, kind: $0.kind) }, rows)
        case .insert: guard isCurrent, let b = browser, let t = page.table, let f = page.facts else { return }; text = s.rows.map { f.insert(b.record($0, of: t.id), in: t) + ";" }.joined(separator: "\n")
        }
        EngineView.clipboard.clearContents(); EngineView.clipboard.setString(text, forType: .string)
        browser?.copied()
    }

    // MARK: Writing

    /// Writes a new value into a cell, or chooses one where there are only a few. It waits there until it is saved.
    func edit() {
        guard isCurrent, let page, let b = browser, let at = page.cursor, page.columns.indices.contains(at.column), page.rows.indices.contains(at.row), !b.going.contains(at.row) else { return }
        guard let cell = b.cell(at) else { b.showsDetails = true; b.sayWhyFixed(at); return }
        finishEditing(); reveal()
        let column = page.columns[at.column], facts = column.column, value = b.changed[at] ?? page.rows[at.row][at.column]
        let choices = column.kind == .flag ? ["true", "false"] : column.kind == .choice ? column.values : []
        if !choices.isEmpty {
            let menu = NSMenu(), now = column.kind == .flag ? value.map { $0 == "t" ? "true" : "false" } : value
            func set(_ v: String?) { b.change([cell], to: column.kind == .flag ? v.map { $0 == "true" ? "t" : "f" } : v) }
            menu.items = choices.map { v in MenuAction(v, isOn: v == now) { set(v) } } + (facts?.isRequired == true ? [] : [.separator(), MenuAction("null", isOn: value == nil) { set(nil) }])
            popUp(menu, at); return
        }
        let shownText = value.map { v in column.type == "jsonb" ? jsonLines(v).map { $0.map(\.text).joined() } ?? v : v } ?? ""
        b.writing = cell
        let e = CellEditor(shownText, font: column.kind == .json || column.kind == .uuid ? style.mono : style.font, style: style, isRight: column.kind == .number, cell: rect(at), in: rows.visibleRect) { [weak self] text, way in
            guard let self else { return }
            let cell = b.writing ?? cell; editor?.removeFromSuperview(); editor = nil; b.writing = nil
            if way != .elsewhere { window?.makeFirstResponder(rows) }
            if let text, !same(text, shownText) { b.change([cell], to: text) }
            if way == .right { step(1) } else if way == .left { step(-1) }
        }
        editor = e; rows.addSubview(e); e.begin()
    }
    /// Whoever was writing is done, and what they wrote counts. The keyboard stays with the rows.
    func finishEditing() {
        guard let e = editor else { return }
        let isHere = e.hasKeyboard; e.finish(keep: true, .elsewhere)
        if isHere { window?.makeFirstResponder(rows) }
    }
    /// The rows have been read again, and the one that is being written in can be in another place.
    private func followEditor() {
        guard let e = editor, let b = browser, let writing = b.writing else { return }
        if let at = b.place(of: writing) { e.move(to: rect(at), in: rows.visibleRect) } else { finishEditing() }
    }
    /// Takes the chosen values away, or the rows when they are chosen as a whole.
    func deleteChosen() {
        guard isCurrent, let b = browser, let page, let at = page.cursor, let s = chosen else { return }
        if hasWholeRows { if s.rows.contains(where: b.canChange(row:)) { b.deleteRows(s.rows) } else { b.sayWhyFixed(at) }; return }
        let all = cells(s); if !all.isEmpty { empty(all) } else if !s.rows.allSatisfy(b.going.contains) { b.sayWhyFixed(at) }
    }
    /// Those that can be changed. A row that will be gone doesn't count.
    private func cells(_ s: (rows: ClosedRange<Int>, columns: ClosedRange<Int>)) -> [Browser.Cell] {
        guard let b = browser else { return [] }
        return s.rows.filter { !b.going.contains($0) }.flatMap { r in s.columns.compactMap { b.cell(GridPlace(row: r, column: $0)) } }
    }
    private func empty(_ all: [Browser.Cell]) {
        let open = all.filter { !$0.isRequired }
        if !open.isEmpty { browser?.change(open, to: nil) } else if let c = all.first { browser?.note("\(c.name) can’t be null.") }
    }
    /// For the tests, in which no menu can open.
    var onMenu: ((NSMenu) -> Void)?
    private func popUp(_ menu: NSMenu, _ at: GridPlace) { if let onMenu { onMenu(menu) } else { let r = rect(at); menu.popUp(positioning: nil, at: NSPoint(x: r.minX + 4, y: r.maxY + 2), in: rows) } }

    // MARK: The menu of a cell

    func menu(for at: GridPlace) -> NSMenu? {
        guard isCurrent, let b = browser, let page, page.columns.indices.contains(at.column), page.rows.indices.contains(at.row) else { return nil }
        let column = page.columns[at.column], value = page.rows[at.row][at.column], menu = NSMenu(), many = chosen.map { $0.rows.count * $0.columns.count > 1 } ?? false
        if b.leads(row: at.row, column: at.column), let t = column.link.flatMap({ b.catalog?[$0.table] }) { menu.items += [MenuAction("Go to This Row in \(t.name)") { b.follow(row: at.row, column: at.column) }, .separator()] }
        menu.items += [MenuAction("Copy") { [weak self] in self?.copyChosen() }]
        if many { menu.items.append(MenuAction("Copy with Column Names") { [weak self] in self?.copyChosen(.names) }) }
        menu.items.append(MenuAction("Copy as JSON") { [weak self] in self?.copyChosen(.json) })
        if page.table != nil, page.facts != nil { menu.items.append(MenuAction("Copy as Insert") { [weak self] in self?.copyChosen(.insert) }) }
        if page.look != nil {
            menu.items.append(.separator()); let n = column.name, short = value.map { v in "“\(v.count > 24 ? v.prefix(23) + "…" : v[...])”" } ?? ""
            if let value {
                if value.count <= 200 { menu.items += [MenuAction("Only \(short)") { b.add(.test(n, .is, value)) }, MenuAction("Without \(short)") { b.add(.test(n, .isNot, value)) }] }
                if [.number, .moment, .day].contains(column.kind) {
                    let isDate = column.kind != .number
                    menu.items += [MenuAction(isDate ? "From Here On" : "This or More") { b.add(.test(n, .atLeast, value)) }, MenuAction(isDate ? "Up to Here" : "This or Less") { b.add(.test(n, .atMost, value)) }]
                    if column.kind == .moment, let next = dayAfter(value) { menu.items.append(MenuAction("Only This Day") { b.add([.test(n, .atLeast, String(value.prefix(10))), .test(n, .less, next)]) }) }
                }
                if column.column?.isRequired != true { menu.items.append(MenuAction("Only Where It Is Null") { b.add(.test(n, .isNull, "")) }) }
            } else { menu.items += [MenuAction("Only Where It Is Null") { b.add(.test(n, .isNull, "")) }, MenuAction("Only Where It Is Not Null") { b.add(.test(n, .isNotNull, "")) }] }
        }
        menu.items.append(.separator())
        let lines = chosen?.rows ?? at.row...at.row, words = lines.count == 1 ? "Row" : "\(lines.count) Rows", isGoing = lines.allSatisfy(b.going.contains)
        // The rows can be read again while this is open. It stays about those it was opened for.
        let these = b.lines(lines), those = cells(chosen ?? (at.row...at.row, at.column...at.column))
        if let cell = b.cell(at), !isGoing {
            if !many { menu.items.append(MenuAction("Change…") { [weak self] in self?.edit() }) }
            if many || value != nil, column.column?.isRequired != true, !hasWholeRows { menu.items.append(MenuAction("Set to Null") { [weak self] in self?.empty(those) }) }
            if b.changed[at] != nil { menu.items.append(MenuAction("Take This Change Back") { b.leave([cell]) }) }
        }
        if b.canChange(row: at.row) {
            if lines.count == 1, !isGoing, let l = these.first { menu.items.append(MenuAction("Duplicate Row…") { b.duplicateRow(l) }) }
            menu.items.append(isGoing ? MenuAction("Keep \(words)") { b.keepRows(these) } : MenuAction("Delete \(words)") { b.deleteRows(these) })
        }
        menu.items.append(MenuAction(b.showsDetails ? "Hide Details" : "Show Details") { b.showsDetails.toggle() })
        return menu
    }
}

// MARK: The cells

@MainActor final class GridRows: NSView, NSMenuItemValidation {
    private unowned let grid: GridView
    private struct Cell { var line: CTLine, width: Double, tag: NSColor? }
    private var cells: [GridPlace: Cell] = [:]
    private(set) var hovered: GridPlace?
    private var isOverArrow = false, pressed: GridPlace?
    private let pull = Pull()
    static let inset = 10.0, arrow = 24.0
    static func baseline(_ s: GridStyle, _ height: Double) -> Double { ((height + s.font.capHeight) / 2).rounded() }

    init(_ grid: GridView) { self.grid = grid; super.init(frame: .zero); wantsLayer = true; clipsToBounds = true; layerContentsRedrawPolicy = .onSetNeedsDisplay; setAccessibilityRole(.table) }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var onFocus: () -> Void = {}
    override func becomeFirstResponder() -> Bool { needsDisplay = true; onFocus(); return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    func forget() { cells = [:] }

    // MARK: Drawing

    private func text(_ value: String?, _ column: GridColumn, limit: Int) -> NSMutableAttributedString {
        let s = grid.style, font = value == nil ? s.font : column.kind == .uuid || column.kind == .json || column.kind == .bytes ? s.mono : s.font, all = NSMutableAttributedString()
        for p in cellParts(value, column.kind, limit: limit) { all.append(s.words(p.text, font, s.colour(p.tone))) }
        return all
    }
    func isTagged(_ column: GridColumn) -> Bool { column.column.map(isTag) ?? (column.kind == .choice) }
    func width(of value: String?, in column: GridColumn) -> Double {
        let w = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text(value, column, limit: 140)), nil, nil, nil)
        return w + 2 * Self.inset + 1 + (isTagged(column) ? 12 : 0) + (column.link == nil ? 0 : Self.arrow - 6)
    }
    private func cell(_ at: GridPlace, _ value: String?, _ column: GridColumn, _ room: Double) -> Cell {
        let s = grid.style, isPending = grid.browser?.changed[at] != nil
        if !isPending, let c = cells[at] { return c }
        if cells.count > 6000 { cells = [:] }
        var tag: NSColor?, words: NSAttributedString
        if let value, isTagged(column) { let c = s.colours(tagTone(value, among: column.values)); tag = c.ground; words = s.words(cellParts(value, column.kind, limit: 60).map(\.text).joined(), s.tag, c.ink) }
        else { words = text(value, column, limit: max(8, Int(room / s.size * 3))) }
        var line = CTLineCreateWithAttributedString(words), width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let most = max(8, room - (tag == nil ? 0 : 12))
        if width > most { line = CTLineCreateTruncatedLine(line, most, .end, CTLineCreateWithAttributedString(s.words("…", s.font, s.faint))) ?? line; width = min(most, CTLineGetTypographicBounds(line, nil, nil, nil)) }
        let c = Cell(line: line, width: width, tag: tag)
        if !isPending { cells[at] = c }
        return c
    }

    override func draw(_ dirty: NSRect) {
        let s = grid.style, h = s.row, edges = grid.edges
        s.ground.setFill(); dirty.fill()
        guard let context = NSGraphicsContext.current?.cgContext, let page = grid.page, edges.count == page.columns.count + 1, edges.count > 1 else { return }
        let first = max(0, Int(dirty.minY / h)), last = min(page.rows.count - 1, Int((dirty.maxY - 0.01) / h))
        guard first <= last else { return }
        let left = grid.column(at: max(0, dirty.minX)) ?? edges.count - 2, right = grid.column(at: dirty.maxX) ?? edges.count - 2, chosen = grid.chosen, changed = grid.browser?.changed ?? [:], going = grid.browser?.going ?? [], hasFocus = window?.firstResponder === self
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let baseline = Self.baseline(s, h)
        for r in first...last {
            let y = Double(r) * h, isChosen = chosen?.rows.contains(r) == true, isGone = going.contains(r)
            if isGone { s.gone.setFill(); NSRect(x: 0, y: y, width: bounds.width, height: h).fill() }
            else if isChosen, let chosen { (hasFocus ? s.chosen : s.hover).setFill(); NSRect(x: chosen.rows.count == 1 && chosen.columns.count == 1 ? 0 : edges[chosen.columns.lowerBound], y: y, width: chosen.rows.count == 1 && chosen.columns.count == 1 ? bounds.width : edges[chosen.columns.upperBound + 1] - edges[chosen.columns.lowerBound], height: h).fill() }
            else if hovered?.row == r { s.hover.setFill(); NSRect(x: 0, y: y, width: bounds.width, height: h).fill() }
            s.line.setFill(); NSRect(x: 0, y: y + h - 1, width: max(edges.last!, 0), height: 1).fill()
            for c in left...right {
                let column = page.columns[c], at = GridPlace(row: r, column: c), x = edges[c], w = edges[c + 1] - x, new = changed.isEmpty ? nil : changed[at], isPending = new != nil, value = new ?? page.rows[r][c]
                let isLinked = column.link != nil && value != nil, after = column.link == nil ? Self.inset : Self.arrow, room = w - Self.inset - after
                guard room > 4 else { continue }
                if isPending { s.pending.setFill(); NSRect(x: x, y: y, width: w, height: h - 1).fill() }
                let cell = cell(at, value, column, room), isRight = column.kind == .number, textX = isRight ? x + w - after - cell.width : x + Self.inset
                context.saveGState(); context.clip(to: CGRect(x: x, y: y, width: w - 1, height: h))
                if let tag = cell.tag {
                    tag.setFill(); NSBezierPath(roundedRect: NSRect(x: x + Self.inset - 1, y: y + 4.5, width: cell.width + 13, height: h - 10), xRadius: 5, yRadius: 5).fill()
                    context.textPosition = CGPoint(x: x + Self.inset + 5.5, y: y + baseline)
                } else { context.textPosition = CGPoint(x: textX, y: y + baseline) }
                CTLineDraw(cell.line, context)
                if isGone { s.theme.error.ns.setFill(); NSRect(x: cell.tag == nil ? textX : x + Self.inset, y: y + h / 2, width: cell.width, height: 1).fill() }
                context.restoreGState()
                if isLinked { let isHot = isOverArrow && hovered == at; s.symbol("arrow.up.right", s.size - 3.5, .semibold, isHot ? s.text : hovered?.row == r || chosen?.rows.contains(r) == true ? s.link : s.faint).draw(middle: NSPoint(x: x + w - Self.arrow / 2, y: y + h / 2 - 0.5)) }
            }
        }
        if let c = page.cursor, (first...last).contains(c.row), edges.indices.contains(c.column + 1), page.anchor == nil {
            let ring = NSBezierPath(roundedRect: grid.rect(c).insetBy(dx: 1, dy: 0.75).offsetBy(dx: -0.5, dy: -0.5), xRadius: 4, yRadius: 4); ring.lineWidth = 1.5
            (hasFocus ? s.link : s.faint).setStroke(); ring.stroke()
        }
    }

    // MARK: The pointer

    override func updateTrackingAreas() { super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)) }
    override func mouseMoved(with event: NSEvent) { point(to: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { point(to: nil) }
    func pointerMoved() { if hovered != nil, let window { point(to: convert(window.mouseLocationOutsideOfEventStream, from: nil)) } }
    private func point(to p: NSPoint?) {
        let new = p.flatMap { visibleRect.contains($0) ? grid.place(at: $0) : nil }, isArrow = p.flatMap { p in new.map { self.isArrow(p, $0) } } ?? false
        if isArrow != isOverArrow { (isArrow ? NSCursor.pointingHand : .arrow).set() }
        guard new != hovered || isArrow != isOverArrow else { return }
        for r in Set([hovered?.row, new?.row].compactMap(\.self)) { setNeedsDisplay(NSRect(x: visibleRect.minX, y: Double(r) * grid.style.row, width: visibleRect.width, height: grid.style.row)) }
        hovered = new; isOverArrow = isArrow
    }
    private func isArrow(_ p: NSPoint, _ at: GridPlace) -> Bool { grid.browser?.leads(row: at.row, column: at.column) == true && p.x > grid.rect(at).maxX - Self.arrow }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        guard let at = grid.place(at: p) else { grid.choose(nil); pressed = nil; return }
        if event.modifierFlags.contains(.command) || isArrow(p, at), grid.browser?.leads(row: at.row, column: at.column) == true { pressed = nil; grid.choose(at); grid.browser?.follow(row: at.row, column: at.column); return }
        pressed = at; grid.choose(at, extend: event.modifierFlags.contains(.shift))
        if event.clickCount == 2 { pressed = nil; grid.edit() }
    }
    override func mouseDragged(with event: NSEvent) {
        if pressed != nil { pull.go(event, in: self) { [weak self] in self?.choose($0) } }
    }
    func letGo() { pressed = nil; pull.end() }
    private func choose(_ event: NSEvent) {
        guard let pressed, let page = grid.page, !page.rows.isEmpty, !page.columns.isEmpty else { return }
        autoscroll(with: event)
        let p = convert(event.locationInWindow, from: nil), at = GridPlace(row: max(0, min(page.rows.count - 1, Int(p.y / grid.style.row))), column: grid.column(at: p.x) ?? (p.x < 0 ? 0 : page.columns.count - 1))
        if at != page.cursor { page.anchor = at == pressed ? nil : pressed; page.cursor = at }
    }
    override func mouseUp(with event: NSEvent) { letGo() }
    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        guard let at = grid.place(at: convert(event.locationInWindow, from: nil)) else { return nil }
        if let c = grid.chosen, c.rows.contains(at.row), c.columns.contains(at.column) {} else { grid.choose(at) }
        return grid.menu(for: at)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        guard let page = grid.page, let b = grid.browser, grid.isCurrent else { return }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift]), isShift = flags == .shift, toEnd = flags.subtracting(.shift) == .command, height = max(1, Int(visibleRect.height / grid.style.row) - 1)
        // The first key finds the first cell.
        if page.cursor == nil, [36, 48, 49, 51, 76, 115, 117, 116, 119, 121, 123, 124, 125].contains(event.keyCode) { grid.chooseFirst(); if event.keyCode != 49, event.keyCode != 119 { return } }
        func move(_ rows: Int, _ columns: Int) {
            guard !page.rows.isEmpty, !page.columns.isEmpty else { return }
            let c = page.cursor ?? GridPlace(row: 0, column: 0)
            func next(_ i: Int, _ step: Int, _ count: Int) -> Int { max(0, min(count - 1, step == .max ? count - 1 : step == .min ? 0 : i + step)) }
            grid.choose(GridPlace(row: next(c.row, rows, page.rows.count), column: next(c.column, columns, page.columns.count)), extend: flags.contains(.shift))
        }
        switch event.keyCode {
        case 125 where flags.isSubset(of: [.shift, .command]): move(toEnd ? .max : 1, 0)
        case 126 where flags.isSubset(of: [.shift, .command]): if !toEnd, !isShift, page.cursor?.row ?? 0 == 0 { if !event.isARepeat { b.onLeaveUp() } } else { move(toEnd ? .min : -1, 0) }
        case 124 where flags.isSubset(of: [.shift, .command]): move(0, toEnd ? .max : 1)
        case 123 where flags.isSubset(of: [.shift, .command]): move(0, toEnd ? .min : -1)
        case 121: move(height, 0)
        case 116: move(-height, 0)
        case 119: move(.max, 0)
        case 115: move(.min, 0)
        case 48: move(0, isShift ? -1 : 1)
        // Held down, these would go on and on.
        case 53 where event.isARepeat: break
        case 36, 49, 51, 76, 117: if !event.isARepeat { if event.keyCode == 49 { b.showsDetails.toggle() } else if [51, 117].contains(event.keyCode) { grid.deleteChosen() } else { grid.edit() } }
        // First the answer to what someone has just been asked.
        case 53: if b.isSlow { b.stop() } else if page.anchor != nil, !b.isSaving, !b.isAsking { page.anchor = nil } else if b.canTakeBack { b.takeBackLast() } else if b.showsDetails { b.showsDetails = false } else if b.isBusy { b.stop() } else { page.cursor = nil }
        default: if flags.contains(.command) || flags.contains(.control) { super.keyDown(with: event) }
        }
    }
    @objc func copy(_ sender: Any?) { grid.copyChosen() }
    /// ⌘Z takes back what isn't saved yet, one step at a time.
    @objc func undo(_ sender: Any?) { if grid.isCurrent { grid.browser?.takeBackLast() } }
    override func selectAll(_ sender: Any?) { grid.chooseAll() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action == #selector(copy(_:)) ? grid.chosen != nil : item.action == #selector(undo(_:)) ? grid.browser?.canTakeBack == true : true }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? { grid.page?.table?.name ?? "Result" }
    override func accessibilityValue() -> Any? { grid.page.flatMap { p in p.cursor.flatMap { c in p.columns.indices.contains(c.column) && p.rows.indices.contains(c.row) ? "\(p.columns[c.column].name): \(p.rows[c.row][c.column] ?? "null")" : nil } } }
}

// MARK: The names on top

@MainActor final class GridHeader: NSView {
    private unowned let grid: GridView
    private var hovered: Int?, pressed: (column: Int, x: Double, width: Double, isEdge: Bool)?, hasMoved = false
    init(_ grid: GridView) { self.grid = grid; super.init(frame: .zero); wantsLayer = true; clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    private func marks(_ c: GridColumn) -> Double { c.isKey ? 15 : 0 }
    private func name(_ c: GridColumn) -> NSAttributedString { grid.style.words(c.name, grid.style.name, grid.style.text) }
    private func type(_ c: GridColumn) -> NSAttributedString { grid.style.words(c.type, grid.style.small, grid.style.muted) }
    func width(of c: GridColumn) -> Double { GridRows.inset * 2 + marks(c) + name(c).size().width + 14 + (name(c).length < 22 ? type(c).size().width + 6 : 0) }

    override func draw(_ dirty: NSRect) {
        let s = grid.style; s.ground.setFill(); dirty.fill()
        defer { s.theme.hairline.ns.setFill(); NSRect(x: dirty.minX, y: bounds.height - 1, width: dirty.width, height: 1).fill() }
        guard let context = NSGraphicsContext.current?.cgContext, let page = grid.page, grid.edges.count == page.columns.count + 1 else { return }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let order = page.look?.order ?? page.sorted.map { [$0] } ?? [], baseline = ((bounds.height + s.name.capHeight) / 2).rounded()
        for (c, column) in page.columns.enumerated() where grid.edges[c + 1] > dirty.minX && grid.edges[c] < dirty.maxX {
            let x = grid.edges[c], w = grid.edges[c + 1] - x, sort = order.first { $0.column == column.name }, mark = marks(column), room = w - 2 * GridRows.inset - mark - (sort == nil ? 0 : 12)
            if hovered == c { s.hover.setFill(); NSRect(x: x, y: 0, width: w, height: bounds.height - 1).fill() }
            var words = CTLineCreateWithAttributedString(name(column)), width = CTLineGetTypographicBounds(words, nil, nil, nil)
            if width > room { words = CTLineCreateTruncatedLine(words, max(4, room), .end, CTLineCreateWithAttributedString(s.words("…", s.name, s.text))) ?? words; width = min(room, width) }
            let type = CTLineCreateWithAttributedString(type(column)), typeWidth = CTLineGetTypographicBounds(type, nil, nil, nil), fits = !column.type.isEmpty && width + 6 + typeWidth <= room
            let all = mark + width + (fits ? 6 + typeWidth : 0) + (sort == nil ? 0 : 12)
            var at = column.kind == .number ? x + w - (column.link == nil ? GridRows.inset : GridRows.arrow) - all : x + GridRows.inset
            at = max(x + GridRows.inset, at)
            context.saveGState(); context.clip(to: CGRect(x: x, y: 0, width: w, height: bounds.height))
            if column.isKey { s.symbol("key.fill", 8.5, .regular, s.muted).draw(middle: NSPoint(x: at + 5, y: bounds.height / 2)); at += mark }
            context.textPosition = CGPoint(x: at, y: baseline); CTLineDraw(words, context); at += width
            if let sort { s.symbol(sort.isDown ? "chevron.down" : "chevron.up", 8.5, .bold, s.link).draw(middle: NSPoint(x: at + 8, y: bounds.height / 2 + 0.5)); at += 12 }
            if fits { context.textPosition = CGPoint(x: at + 6, y: baseline); CTLineDraw(type, context) }
            context.restoreGState()
            s.theme.hairline.ns.setFill(); NSRect(x: x + w - 1, y: 9, width: 1, height: bounds.height - 18).fill()
        }
    }

    func placeTips() {
        removeAllToolTips()
        guard let page = grid.page, grid.edges.count == page.columns.count + 1 else { return }
        for (c, column) in page.columns.enumerated() {
            let target = column.link.flatMap { l in grid.browser?.catalog?[l.table].map { "Names a row in \($0.name)." } }
            addToolTip(NSRect(x: grid.edges[c], y: 0, width: grid.edges[c + 1] - grid.edges[c], height: bounds.height), owner: ([column.name + (column.type.isEmpty ? "" : ", " + (column.column?.type ?? column.type)), column.column?.note, target].compactMap(\.self).joined(separator: "\n")) as NSString, userData: nil)
        }
    }

    private func edge(_ x: Double) -> Int? { (1..<max(1, grid.edges.count)).first { abs(grid.edges[$0] - x) < 5 }.map { $0 - 1 } }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)) }
    override func scrollWheel(with event: NSEvent) { grid.scroll.scrollWheel(with: event) }
    override func mouseMoved(with event: NSEvent) { let x = convert(event.locationInWindow, from: nil).x; hover(grid.column(at: x)); (edge(x) == nil ? NSCursor.arrow : .resizeLeftRight).set() }
    override func mouseExited(with event: NSEvent) { hover(nil); NSCursor.arrow.set() }
    private func hover(_ c: Int?) { if c != hovered { hovered = c; needsDisplay = true } }

    override func mouseDown(with event: NSEvent) {
        let x = Double(convert(event.locationInWindow, from: nil).x); hasMoved = false
        if let c = edge(x) { if event.clickCount == 2 { grid.fit(c); pressed = nil } else { pressed = (c, x, grid.edges[c + 1] - grid.edges[c], true) } } else if let c = grid.column(at: x) { pressed = (c, x, 0, false) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let p = pressed, let page = grid.page else { return }
        let x = Double(convert(event.locationInWindow, from: nil).x); if abs(x - p.x) > 3 { hasMoved = true }
        guard page.columns.indices.contains(p.column) else { pressed = nil; return }
        // Columns that share the free room would take it back at once, and the edge would stay where it is.
        if p.isEdge, hasMoved, grid.edges.count == page.columns.count + 1 { for i in 0..<p.column where page.widths[page.columns[i].name] == nil { page.widths[page.columns[i].name] = grid.edges[i + 1] - grid.edges[i] } }
        if p.isEdge, hasMoved { page.widths[page.columns[p.column].name] = max(40, (p.width + x - p.x).rounded()) }
    }
    override func mouseUp(with event: NSEvent) { if let p = pressed, !p.isEdge, !hasMoved, let page = grid.page, page.columns.indices.contains(p.column) { grid.browser?.sort(by: page.columns[p.column].name) }; pressed = nil }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let page = grid.page, let b = grid.browser, let c = grid.column(at: convert(event.locationInWindow, from: nil).x) else { return nil }
        let name = page.columns[c].name, menu = NSMenu(), now = (page.look?.order.first ?? page.sorted).flatMap { $0.column == name ? $0 : nil }
        menu.items = [MenuAction("Smallest First", isOn: now?.isDown == false) { b.sort(by: name, isDown: false) }, MenuAction("Largest First", isOn: now?.isDown == true) { b.sort(by: name, isDown: true) }]
        if page.look != nil { menu.items += [.separator(), MenuAction("Filter…") { b.onFilter(name) }] }
        menu.items += [.separator(), MenuAction("Copy Name") { EngineView.clipboard.clearContents(); EngineView.clipboard.setString(name, forType: .string); b.copied() }, MenuAction("Fit to Its Contents") { [weak self] in self?.grid.fit(c) }]
        return menu
    }
}

// MARK: The numbers on the left

@MainActor final class GridGutter: NSView {
    private unowned let grid: GridView
    private let pull = Pull()
    init(_ grid: GridView) { self.grid = grid; super.init(frame: .zero); wantsLayer = true; clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        let s = grid.style, h = s.row; s.ground.setFill(); dirty.fill()
        guard let page = grid.page, !page.rows.isEmpty else { return }
        let first = max(0, Int(dirty.minY / h)), last = min(page.rows.count - 1, Int(dirty.maxY / h)), chosen = grid.chosen
        guard first <= last else { return }
        for r in first...last {
            let isOn = chosen?.rows.contains(r) == true, words = NSAttributedString(string: "\(r + 1)", attributes: [.font: s.small, .foregroundColor: isOn ? s.text : s.muted]), size = words.size()
            words.draw(at: NSPoint(x: bounds.width - size.width - 8, y: Double(r) * h + ((h - size.height) / 2).rounded()))
        }
    }
    override func scrollWheel(with event: NSEvent) { grid.scroll.scrollWheel(with: event) }
    private func row(_ event: NSEvent) -> Int? { let y = convert(event.locationInWindow, from: nil).y; return y < 0 ? nil : min(Int(y / grid.style.row), (grid.page?.rows.count ?? 0) - 1) }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(grid.rows); if let r = row(event) { grid.chooseRow(r, extend: event.modifierFlags.contains(.shift)) } }
    override func mouseDragged(with event: NSEvent) { pull.go(event, in: self) { [weak self] e in if let self, let r = row(e) { grid.chooseRow(r, extend: true) } } }
    override func mouseUp(with event: NSEvent) { letGo() }
    func letGo() { pull.end() }
    override func menu(for event: NSEvent) -> NSMenu? { guard let r = row(event), r >= 0 else { return nil }; window?.makeFirstResponder(grid.rows); if grid.chosen?.rows.contains(r) != true { grid.chooseRow(r) }; return grid.menu(for: GridPlace(row: r, column: grid.page?.cursor?.column ?? 0)) }
}

// MARK: Writing a value

/// Sits right over its cell and grows with what is in it.
@MainActor final class CellEditor: NSView, NSTextViewDelegate {
    /// Where the keyboard goes afterwards.
    enum Way { case stay, left, right, elsewhere }
    private let field: KeyTextView, scroll = NSScrollView(), style: GridStyle, isRight: Bool
    private var cell: NSRect, around: NSRect, rest = 0.0
    private var onDone: ((String?, Way) -> Void)?
    /// ⌘Z is only about this cell while someone writes in it.
    private let undoing = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { undoing }

    init(_ text: String, font: NSFont, style: GridStyle, isRight: Bool, cell: NSRect, in around: NSRect, onDone: @escaping (String?, Way) -> Void) {
        let storage = NSTextStorage(), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout); layout.addTextContainer(container)
        field = KeyTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20), textContainer: container); self.cell = cell; self.around = around; self.style = style; self.isRight = isRight; self.onDone = onDone
        super.init(frame: cell)
        wantsLayer = true; layer?.backgroundColor = style.theme.raised.ns.cgColor; layer?.cornerRadius = 5; layer?.borderWidth = 1.5; layer?.borderColor = style.link.cgColor
        shadow = NSShadow(); layer?.shadowColor = .black; layer?.shadowOpacity = 0.28; layer?.shadowRadius = 10; layer?.shadowOffset = CGSize(width: 0, height: 3)
        field.delegate = self; field.isRichText = false; field.allowsUndo = true; field.font = font; field.textColor = style.text; field.drawsBackground = false; field.insertionPointColor = style.theme.cursor.ns; field.selectedTextAttributes = [.backgroundColor: style.theme.selection.ns]
        field.isAutomaticQuoteSubstitutionEnabled = false; field.isAutomaticDashSubstitutionEnabled = false; field.isAutomaticTextReplacementEnabled = false; field.isAutomaticSpellingCorrectionEnabled = false; field.isContinuousSpellCheckingEnabled = false
        field.isVerticallyResizable = true; field.isHorizontallyResizable = false; field.autoresizingMask = [.width]; container.widthTracksTextView = true; container.lineFragmentPadding = 0; field.alignment = isRight ? .right : .left
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude); field.string = text
        // The words stay exactly where they were. A text view leaves out half points, so those move the whole view.
        layout.ensureLayout(for: container); let y = max(2, GridRows.baseline(style, cell.height) + 0.5 - (layout.numberOfGlyphs == 0 ? layout.defaultBaselineOffset(for: font) : layout.location(forGlyphAt: 0).y))
        field.textContainerInset = NSSize(width: GridRows.inset, height: y.rounded(.down)); rest = y - y.rounded(.down)
        scroll.documentView = field; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; addSubview(scroll)
        fit()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    func begin() { window?.makeFirstResponder(field); field.selectAll(nil) }
    var hasKeyboard: Bool { window?.firstResponder === field }
    func move(to cell: NSRect, in around: NSRect) { self.cell = cell; self.around = around; fit() }
    var text: String { get { field.string } set { field.string = newValue; fit() } }

    private func fit() {
        let needed = (field.string as NSString).size(withAttributes: [.font: field.font!]), isLong = field.string.contains("\n") || needed.width + 22 > max(cell.width, 220)
        let width = min(around.width - 12, isLong ? max(cell.width, min(520, needed.width + 34)) : isRight ? max(cell.width, needed.width + 26) : max(cell.width, 180)), start = isRight ? cell.maxX - width : cell.minX
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: 10); field.setFrameSize(NSSize(width: width, height: field.frame.height)); field.layoutManager!.ensureLayout(for: field.textContainer!)
        let height = min(max(60, min(300, around.height - 12)), max(cell.height, field.layoutManager!.usedRect(for: field.textContainer!).height + 2 * field.textContainerInset.height + rest))
        frame = NSRect(x: max(min(around.minX + 6, max(around.minX, start)), min(start, max(around.maxX - width - 6, min(start, around.maxX - width)))), y: max(around.minY + 2, min(cell.minY - 0.5, around.maxY - height - 6)), width: width, height: height)
        scroll.frame = NSRect(x: 0, y: rest, width: width, height: height - rest)
    }
    func textDidChange(_ notification: Notification) { fit() }
    func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)): if field.wantsNewLine { field.insertText("\n", replacementRange: field.selectedRange()) } else if !field.isHeld { finish(keep: true, .stay) }; return true
        case #selector(insertLineBreak(_:)), #selector(insertNewlineIgnoringFieldEditor(_:)): field.insertText("\n", replacementRange: field.selectedRange()); return true
        case #selector(insertTab(_:)): finish(keep: true, .right); return true
        case #selector(insertBacktab(_:)): finish(keep: true, .left); return true
        case #selector(cancelOperation(_:)): finish(keep: false, .stay); return true
        default: return false
        }
    }
    func textDidEndEditing(_ notification: Notification) { finish(keep: true, .elsewhere) }
    func finish(keep: Bool, _ way: Way) { guard let done = onDone else { return }; onDone = nil; done(keep ? field.string : nil, way) }
}
