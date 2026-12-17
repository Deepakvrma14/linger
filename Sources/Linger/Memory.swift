import AppKit
import LingerCore
import SwiftUI

/// ⇧⌘F: everything terminals have shown, to find it again.
@MainActor @Observable final class Memory {
    enum Source: Sendable { case open(String), earlier(Shown), chat(PastChat) }
    struct Row: Identifiable, Sendable {
        let id: String, source: Source
        var title: String, at: Date?
        /// What it holds, and the line that fits.
        var lines: [String], hit: Int?
        var line: String { hit.map { plain(lines[$0].trimmingCharacters(in: .whitespaces), limit: 300) } ?? "" }
    }
    struct Group: Identifiable, Sendable { let title: String, rows: [Row]; var id: String { title } }

    @ObservationIgnored private unowned let model: Model
    @ObservationIgnored private let log: OutputLog
    /// Writing and tidying up, one after the other.
    private static let queue = DispatchQueue(label: "linger.seen", qos: .utility)
    @ObservationIgnored private var texts: [String: [String]] = [:]
    @ObservationIgnored private var searching: Task<Void, Never>?

    var query = "" { didSet { if query != oldValue { chosen = 0; search(after: 0.12) } } }
    var chosen = 0
    private(set) var groups: [Group] = []
    private(set) var isSearching = false
    var rows: [Row] { groups.flatMap(\.rows) }
    var current: Row? { let all = rows; return all.indices.contains(chosen) ? all[chosen] : nil }

    init(model: Model) {
        self.model = model; log = OutputLog(folder: model.folders.support.appendingPathComponent("output"))
        tidyUp(after: 20)
    }

    /// Linger may stay open for weeks, so once at the start isn't enough.
    private func tidyUp(after seconds: Double) {
        let log = log, pictures = model.folders.pictures
        Self.queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            log.tidyUp(now: Date()); forgetFiles(in: pictures, before: Date() - OutputLog.days * 86_400)
            Task { @MainActor in self?.tidyUp(after: 12 * 3600) }
        }
    }

    /// A command has ended.
    func add(_ command: String, _ text: String, code: Int, in t: TerminalRecord) {
        guard model.settings.savesOutput else { return }
        let log = log, name = model.name(t), now = Date()
        Self.queue.async { if let s = Shown(command: command, text: text, code: code, terminal: t.id, name: name, place: t.place, folder: t.folder, at: now) { try? log.add(s) } }
    }
    func forget() { let log = log; Self.queue.async { log.forget() } }

    func open() {
        query = ""; chosen = 0; texts = [:]; groups = []
        search(after: 0)
        Task {
            // A terminal can hold ten thousand lines, so one at a time.
            for c in model.controllers.values { texts[c.id] = c.view.allText(); await Task.yield() }
            if !query.isEmpty { search(after: 0) }
        }
    }
    func close() { searching?.cancel(); texts = [:]; groups = [] }

    private func search(after wait: Double) {
        searching?.cancel()
        let typed = query.trimmingCharacters(in: .whitespaces), log = log, texts = texts
        let open = model.workspace.inOrder.map { (id: $0.id, name: model.name($0) + ($0.place == .mac ? "" : " on \($0.place.title)")) }
        isSearching = true
        searching = Task {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { () -> [Group] in
                let words = Words(typed)
                let live = open.compactMap { t -> Row? in
                    guard let lines = texts[t.id], words.areIn(lines: lines) else { return nil }
                    return Row(id: "open " + t.id, source: .open(t.id), title: t.name, at: nil, lines: lines, hit: words.best(in: lines, fromEnd: true))
                }
                let earlier = log.find(typed, limit: words.isEmpty ? 40 : 80) { Task.isCancelled }.enumerated().map { i, f in Row(id: "earlier \(i)", source: .earlier(f.shown), title: plain(f.shown.command, limit: 200), at: f.shown.at, lines: f.shown.lines, hit: f.line) }
                return [Group(title: "In Open Terminals", rows: live), Group(title: words.isEmpty ? "Run Lately" : "Earlier", rows: earlier)].filter { !$0.rows.isEmpty }
            }
            var result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            groups = result; chosen = min(chosen, max(0, rows.count - 1))
            let said = await model.chats.said(typed, limit: 8)
            guard !Task.isCancelled else { return }
            if !said.isEmpty { result.append(Group(title: "Said in a Chat", rows: said.map { Row(id: "chat " + $0.id, source: .chat($0.chat), title: $0.chat.title, at: $0.chat.at, lines: [$0.text], hit: 0) })); groups = result }
            isSearching = false
        }
    }

    // MARK: Going there

    func verb(_ row: Row) -> String {
        switch row.source {
        case .open: "Go There"
        case .earlier(let s): model.workspace[s.terminal] != nil ? "Go There" : "New Terminal There"
        case .chat(let c): model.chats.terminal(c) == nil ? "Continue" : "Go There"
        }
    }

    func go(_ row: Row, beside: Bool = false) {
        let words = query.trimmingCharacters(in: .whitespaces)
        model.putAway()
        func show(_ id: String) {
            if beside { model.showBeside(id) } else { model.select(id) }
            // Marks it there, the way ⌘F does.
            if !words.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in _ = self?.model.controllers[id]?.mark(words) } }
        }
        switch row.source {
        case .open(let id): show(id)
        case .earlier(let s): if model.workspace[s.terminal] != nil { show(s.terminal) } else { model.open(s.place, folder: s.folder, sshArguments: model.workspace.terminals.first { $0.place == s.place }?.sshArguments ?? [], beside: beside) }
        case .chat(let c): model.chats.open(c, beside: beside)
        }
    }

    func copy(_ row: Row) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(row.lines.joined(separator: "\n"), forType: .string) }

    /// "2h ago", "Tue 14:05", "3 Dec 14:05"
    static func when(_ at: Date, now: Date) -> String {
        let ago = now.timeIntervalSince(at)
        if ago < 60 { return "just now" }
        if ago < 20 * 3600 { return shortTime(ago) + " ago" }
        return at.formatted(ago < 6 * 86_400 ? .dateTime.weekday(.abbreviated).hour().minute() : .dateTime.day().month(.abbreviated).hour().minute())
    }
}

struct SeenPanel: View {
    let model: Model
    @Environment(\.theme) private var theme
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var memory = model.memory
        let rows = memory.rows
        GeometryReader { space in
            let width = min(1000, space.size.width - 32), isWide = width > 620
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(theme.muted.color)
                    TextField("", text: $memory.query).textFieldStyle(.plain).background(alignment: .leading) { if memory.query.isEmpty { Prompt("Anything your terminals have shown") } }.accessibilityLabel("Anything your terminals have shown").font(.system(size: 16)).foregroundStyle(theme.text.color).focused($isFocused)
                }
                .padding(.horizontal, 16).frame(height: 48)
                theme.hairline.color.frame(height: 1)
                if rows.isEmpty {
                    nothing.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    HStack(spacing: 0) {
                        list(rows).frame(width: isWide ? min(360, width * 0.4) : width)
                        if isWide, let row = memory.current { theme.hairline.color.frame(width: 1); SeenPreview(model: model, row: row) }
                    }
                }
            }
            .frame(width: width, height: max(240, min(620, space.size.height - 44)))
            .background(RoundedRectangle(cornerRadius: 12).fill(theme.raised.color).shadow(color: .black.opacity(theme.isDark ? 0.5 : 0.2), radius: 24, y: 10))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.hairline.color))
            .frame(maxWidth: .infinity).padding(.top, 16)
        }
        .onAppear { isFocused = true }
    }

    @ViewBuilder private var nothing: some View {
        if !model.settings.savesOutput {
            VStack(alignment: .leading, spacing: 12) {
                Text("Remembering is off, so only what is in open terminals right now can be found.").font(.system(size: 13)).foregroundStyle(theme.muted.color)
                Button("Turn It On") { model.settings.savesOutput = true }.buttonStyle(WordButton(weight: .strong))
            }
            .padding(20)
        } else if !model.memory.query.isEmpty {
            Text(model.memory.isSearching ? "Looking…" : "Nothing found.").font(.system(size: 13)).foregroundStyle(theme.muted.color).padding(20)
        } else { Text("From now on, what your commands print is kept here for 30 days. It stays on this Mac, and only you can read it.").font(.system(size: 13)).foregroundStyle(theme.muted.color).padding(20) }
    }

    private func list(_ rows: [Memory.Row]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(model.memory.groups) { g in
                        ListTitle(g.title)
                        ForEach(g.rows) { r in
                            SeenRow(model: model, row: r, isChosen: r.id == model.memory.current?.id).id(r.id)
                                .onTapGesture(count: 2) { model.memory.go(r) }
                                .simultaneousGesture(TapGesture().onEnded { if let i = rows.firstIndex(where: { $0.id == r.id }) { model.memory.chosen = i } })
                        }
                    }
                }
                .padding(.horizontal, 6).padding(.bottom, 8)
            }
            .onChange(of: model.memory.chosen) { _, i in if rows.indices.contains(i) { scroll.scrollTo(rows[i].id) } }
        }
    }
}

private struct SeenRow: View {
    let model: Model, row: Memory.Row, isChosen: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        let isCommand = if case .earlier = row.source { true } else { false }
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(row.title).font(isCommand ? .system(size: 12, design: .monospaced) : .system(size: 13, weight: .medium)).foregroundStyle(theme.text.color).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if let at = row.at { Text(Memory.when(at, now: model.now)).font(.system(size: 11)).foregroundStyle(theme.muted.color).fixedSize() }
            }
            Text(detail).font(row.line.isEmpty ? .system(size: 11) : .system(size: 11, design: .monospaced)).foregroundStyle(theme.muted.color).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(theme.text.color.opacity(isChosen ? 0.11 : 0)))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine).accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }
    private var detail: String {
        if !row.line.isEmpty { return row.line }
        if case .earlier(let s) = row.source { return s.name + (s.place == .mac ? "" : " on \(s.place.title)") }
        return " "
    }
}

private struct SeenPreview: View {
    let model: Model, row: Memory.Row
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(theme.text.color).lineLimit(3).textSelection(.enabled)
                Text(about).font(.system(size: 11)).foregroundStyle(theme.muted.color).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
            theme.hairline.color.frame(height: 1)
            if row.lines.allSatisfy(\.isEmpty) { Text("It printed nothing, or something that isn’t kept.").font(.system(size: 12)).foregroundStyle(theme.muted.color).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) } else { SeenText(row: row, words: model.memory.query, theme: theme) }
            theme.hairline.color.frame(height: 1)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Copy All") { model.memory.copy(row) }.buttonStyle(WordButton())
                Button(model.memory.verb(row) + "  ↩") { model.memory.go(row) }.buttonStyle(WordButton(weight: .strong))
            }
            .padding(.horizontal, 12).frame(height: 44)
        }
        .frame(maxWidth: .infinity)
    }
    private var about: String {
        if case .chat(let c) = row.source { return c.detail(home: model.home, now: model.now) }
        guard case .earlier(let s) = row.source else {
            guard case .open(let id) = row.source, let t = model.workspace[id] else { return "" }
            return (t.place == .mac ? "This Mac" : t.place.title) + ", " + model.sentence(t)
        }
        return [s.name, s.place == .mac ? nil : s.place.title, s.folder.map { shortPath($0, home: s.place == .mac ? model.home : model.workspace.terminals.first { $0.place == s.place }?.remoteHome ?? "/nowhere") }, s.code == 0 ? nil : "failed (\(s.code))"].compactMap(\.self).joined(separator: ", ")
    }
}

/// The text around the line that fits, with the words marked. Can be selected and copied.
private struct SeenText: NSViewRepresentable {
    let row: Memory.Row, words: String, theme: Theme

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView(), text = scroll.documentView as! NSTextView
        text.isEditable = false; text.drawsBackground = false; text.textContainerInset = NSSize(width: 11, height: 10)
        scroll.drawsBackground = false; scroll.scrollerStyle = .overlay
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let key = "\(row.id)\n\(row.lines.count)\n\(row.hit ?? -1)\n\(words)\n\(theme.id)"
        guard context.coordinator.key != key, let text = scroll.documentView as? NSTextView else { return }
        context.coordinator.key = key
        // Enough to read on from the match, not so much that it takes long to lay out.
        let from = max(0, (row.hit ?? row.lines.count - 1) - 1500), lines = row.lines[from..<min(row.lines.count, from + 3000)]
        let style = NSMutableParagraphStyle(); style.lineSpacing = 2
        let all = NSMutableAttributedString(string: lines.joined(separator: "\n"), attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: theme.text.ns, .paragraphStyle: style])
        let string = all.string as NSString
        for word in words.split(whereSeparator: \.isWhitespace) {
            var place = NSRange(location: 0, length: string.length)
            while true {
                let r = string.range(of: String(word), options: .caseInsensitive, range: place)
                guard r.location != NSNotFound else { break }
                all.addAttributes([.backgroundColor: theme.selection.ns, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: theme.working.ns], range: r)
                place = NSRange(location: r.upperBound, length: string.length - r.upperBound)
            }
        }
        text.textStorage?.setAttributedString(all)
        text.selectedTextAttributes = [.backgroundColor: theme.working.ns.withAlphaComponent(0.35)]
        let before = row.hit.map { lines[from..<$0].reduce(0) { $0 + ($1 as NSString).length + 1 } }
        DispatchQueue.main.async {
            guard let layout = text.layoutManager, let container = text.textContainer else { return }
            layout.ensureLayout(for: container)
            guard let before else { text.scroll(.zero); return }
            let place = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: NSRange(location: min(before, string.length), length: 0), actualCharacterRange: nil), in: container)
            text.scroll(NSPoint(x: 0, y: max(0, place.minY - scroll.contentSize.height / 3)))
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var key = "" }
}
