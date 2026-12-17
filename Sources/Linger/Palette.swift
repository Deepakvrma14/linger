import AppKit
import LingerCore
import SwiftUI

/// Somewhere to go, or something to do.
struct Destination: Identifiable {
    enum Sign { case mark(TerminalRecord), symbol(String) }
    let id: String
    var sign: Sign
    var title: String
    var detail = ""
    /// What Return does with it. Only shown on the chosen row.
    var verb = ""
    /// Its own shortcut, if it has one.
    var keys = ""
    /// Production, where a slip costs more. Red, as everywhere.
    var isCareful = false
    var go: @MainActor (_ beside: Bool) -> Void
}

/// ⌘K: type a few letters of anything and press Return.
struct Palette: View {
    @Bindable var model: Model
    @Environment(\.theme) private var theme
    @FocusState private var isFocused: Bool
    static let rowHeight = 38.0

    var body: some View {
        let found = model.found
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(theme.muted.color)
                TextField("", text: $model.query).textFieldStyle(.plain).background(alignment: .leading) { if model.query.isEmpty { Prompt("Terminal, machine, table, chat or command") } }.accessibilityLabel("Terminal, machine, table, chat or command").font(.system(size: 16)).foregroundStyle(theme.text.color).focused($isFocused)
            }
            .padding(.horizontal, 16).frame(height: 48)
            theme.hairline.color.frame(height: 1)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(found.enumerated()), id: \.element.id) { i, d in
                            DestinationRow(model: model, destination: d, isChosen: i == model.chosen).id(i)
                                .onTapGesture { model.go(to: d, beside: NSEvent.modifierFlags.contains(.command)) }
                                .onHover { if $0, model.pointerMoved() { model.chosen = i } }
                        }
                    }
                    .padding(6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(Double(max(1, found.count)), 9) * Self.rowHeight + 12)
                .onChange(of: model.chosen) { _, i in scroll.scrollTo(i) }
            }
        }
        .frame(width: 580)
        .background(RoundedRectangle(cornerRadius: 12).fill(theme.raised.color).shadow(color: .black.opacity(theme.isDark ? 0.5 : 0.2), radius: 24, y: 10))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.hairline.color))
        .onAppear { isFocused = true }
    }
}

private struct DestinationRow: View {
    let model: Model, destination: Destination, isChosen: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 10) {
            switch destination.sign {
            case .mark(let t): Mark(t, isAway: model.away.contains(t.id)).frame(width: 18)
            case .symbol(let name): Image(systemName: name).font(.system(size: 12)).foregroundStyle(theme.muted.color).frame(width: 18)
            }
            Text(destination.title).font(.system(size: 13, weight: .medium)).foregroundStyle(destination.isCareful ? theme.error.color : theme.text.color).lineLimit(1).layoutPriority(1)
            Text(destination.detail).font(.system(size: 12)).foregroundStyle(theme.muted.color).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            Text(isChosen && !destination.verb.isEmpty ? destination.verb + "  ↩" : destination.keys).font(.system(size: 11)).foregroundStyle(theme.muted.color).fixedSize()
        }
        .padding(.horizontal, 10).frame(height: Palette.rowHeight)
        .background(RoundedRectangle(cornerRadius: 7).fill(theme.text.color.opacity(isChosen ? 0.1 : 0)))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine).accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }
}

extension Model {
    func showPalette() { if panel == .palette { putAway() } else { query = ""; chosen = 0; pointerPlace = NSEvent.mouseLocation; panel = .palette; find() } }

    /// Rows that appear under a resting pointer must not steal the choice.
    func pointerMoved() -> Bool { let p = NSEvent.mouseLocation; defer { pointerPlace = p }; return pointerPlace != p }

    func go(to d: Destination, beside: Bool = false) { putAway(); d.go(beside) }

    /// Everything that fits what was typed, best first.
    func find() {
        chosen = 0
        let typed = query.trimmingCharacters(in: .whitespaces)
        // "ssh aud" means the machine, as it would in a terminal.
        let wanted = typed.hasPrefix("ssh ") ? String(typed.dropFirst(4)) : typed
        var all = ranked(destinations(all: !typed.isEmpty), by: wanted) { [$0.title, $0.detail] }
        if !typed.isEmpty { all = Array(all.prefix(40)); all.append(Destination(id: "run", sign: .symbol("terminal"), title: typed, detail: "in a new terminal", verb: "Run") { [weak self] beside in self?.run(typed, beside: beside) }) }
        found = all
    }

    private func run(_ line: String, beside: Bool) {
        let words = line.split(separator: " ").map(String.init)
        if words.first == "ssh", let c = SSHCommand(typed: Array(words.dropFirst())) { open(.machine(c.machine), sshArguments: c.options, beside: beside) } else { open(.mac, folder: selected?.place == .mac ? selected?.folder : nil, run: [line], beside: beside) }
    }

    private func destinations(all: Bool) -> [Destination] {
        func terminal(_ t: TerminalRecord) -> Destination {
            Destination(id: t.id, sign: .mark(t), title: name(t), detail: (t.place == .mac ? "" : t.place.title + ", ") + sentence(t), verb: "Open", isCareful: databases.isCareful(t) || t.place.isCareful) { [weak self] beside in beside ? self?.showBeside(t.id) : self?.select(t.id) }
        }
        let waiting = attention.waiting(workspace), waits = Set(waiting.map(\.id))
        // The one you came from is first, so ⌘K Return goes back and forth.
        let others = workspace.inOrder.filter { !waits.contains($0.id) && $0.id != workspace.selected }
            .sorted { (recent.firstIndex(of: $0.id) ?? .max) < (recent.firstIndex(of: $1.id) ?? .max) }
        var list = (waiting + others).map(terminal)
        if all, let here = selected, !waits.contains(here.id) { list.append(terminal(here)) }
        let machines = all ? machineNames : Array(machineNames.prefix(4))
        list += machines.map { m in Destination(id: "ssh " + m, sign: .symbol("network"), title: m, verb: "Connect", isCareful: Place.machine(m).isCareful) { [weak self] beside in self?.openMachine(m, beside: beside) } }
        list += extraDestinations(all: all)
        list += actions.filter { all || $0.isCommon }.map { a in Destination(id: "do " + a.title, sign: .symbol(a.symbol), title: a.title, keys: a.keys) { _ in a.run() } }
        if all { list += workspace.closed.prefix(10).map { c in Destination(id: "closed " + c.record.id, sign: .symbol("arrow.uturn.backward"), title: c.record.name(home: home), detail: "closed \(shortTime(now.timeIntervalSince(c.at))) ago", verb: "Reopen") { [weak self] _ in self?.reopen(c.record.id) } } }
        return list
    }

    private struct Action { var title: String, symbol: String, keys = "", isCommon = false; var run: @MainActor () -> Void }
    private var actions: [Action] {
        let app = NSApp.delegate as? AppDelegate
        return [
            Action(title: "New Terminal Here", symbol: "plus", keys: "⌘T", isCommon: true) { app?.newTerminal() },
            Action(title: "New Terminal at Home", symbol: "house", keys: "⌘N") { app?.newAtHome() },
            Action(title: "New Terminal Beside", symbol: "rectangle.split.2x1", keys: "⌘D") { app?.newBeside() },
            Action(title: "Quick Terminal", symbol: "bolt", keys: "⌃⌥Space", isCommon: true) { app?.quickTerminal() },
            Action(title: "All Terminals at a Glance", symbol: "square.grid.2x2", keys: "⌘E", isCommon: true) { [weak self] in self?.showOverview() },
            Action(title: "Find Everywhere", symbol: "magnifyingglass", keys: "⇧⌘F", isCommon: true) { [weak self] in self?.showSeen() },
            Action(title: "Line Up a Message", symbol: "text.append", keys: "⌘L") { [weak self] in self?.compose() },
            Action(title: "Rename This Terminal", symbol: "pencil", keys: "⇧⌘R") { app?.renameTerminal() },
            Action(title: "Settings", symbol: "gearshape", keys: "⌘,") { app?.showSettings() },
        ] + Theme.all.map { t in Action(title: "Theme: \(t.name)", symbol: "circle.lefthalf.filled") { [weak self] in self?.settings.theme = t.id } }
    }
}
