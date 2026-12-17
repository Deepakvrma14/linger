import LingerCore
import SwiftUI
import UniformTypeIdentifiers

struct Sidebar: View {
    @Bindable var model: Model

    var body: some View {
        let theme = model.theme
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                if model.isFullScreen { LeaveFullScreen().padding(.leading, 10) }
                WindowHandle()
                Button { model.newHere() } label: { Image(systemName: "plus").font(.system(size: 14)) }.buttonStyle(QuietButton()).help("New terminal (⌘T)")
            }
            .padding(.trailing, 8).frame(height: Size.topLine)
            Tabs(selection: $model.tab).padding(.horizontal, 10).padding(.bottom, 8)
            switch model.tab {
            case .terminals: TerminalList(model: model)
            case .chats: ChatList(model: model)
            case .databases: DatabaseList(model: model)
            }
            Footer(model: model)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.sidebar.color)
        .environment(\.theme, theme)
    }
}

private struct Tabs: View {
    @Binding var selection: Model.Tab
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Model.Tab.allCases, id: \.self) { tab in
                Button { selection = tab } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 12, weight: selection == tab ? .medium : .regular))
                        .foregroundStyle(selection == tab ? theme.text.color : theme.muted.color)
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(selection == tab ? theme.text.color.opacity(0.09) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Always in reach, whatever the list above shows.
private struct Footer: View {
    let model: Model
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        HStack(spacing: 4) {
            Button { (NSApp.delegate as? AppDelegate)?.quickTerminal() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "bolt").font(.system(size: 12)).frame(width: 14)
                    Text("Quick Terminal").font(.system(size: 12)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("⌃⌥Space").font(.system(size: 11)).foregroundStyle(theme.muted.color).fixedSize()
                }
                .foregroundStyle(isHovered ? theme.text.color : theme.muted.color)
                .padding(.horizontal, 8).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(theme.text.color.opacity(isHovered ? 0.07 : 0)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { isHovered = $0 }.help("One command in a small window over any app. Esc throws it away.")
            Button { (NSApp.delegate as? AppDelegate)?.showSettings() } label: { Image(systemName: "gearshape") }.buttonStyle(QuietButton()).help("Settings (⌘,)")
        }
        .padding(.horizontal, 8).frame(height: 40)
        .overlay(alignment: .top) { theme.hairline.color.frame(height: 1) }
    }
}

private struct TerminalList: View {
    let model: Model
    var body: some View {
        ScrollViewReader { list in
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                let numbers = Dictionary(uniqueKeysWithValues: model.workspace.inOrder.enumerated().map { ($1.id, $0 + 1) })
                ForEach(model.workspace.groups, id: \.place) { group in
                    GroupTitle(title: group.place.title, isCareful: group.place.isCareful, help: group.place == .mac ? "New terminal on this Mac (⌘N)" : group.place == .databases ? "Connect to another one" : "New terminal on \(group.place.title)") {
                        switch group.place { case .machine(let name): model.openMachine(name); case .databases: model.tab = .databases; case .mac: model.open(.mac) }
                    }
                    ForEach(group.terminals) { t in TerminalRow(model: model, record: t, number: numbers[t.id] ?? 0) }
                }
                let idle = model.machineNames.filter { name in !model.workspace.terminals.contains { $0.place == .machine(name) } }
                if !idle.isEmpty {
                    // A new one takes nobody's place.
                    let new = idle.filter(model.newMachines.contains), few = new.prefix(Machines.mostNew) + idle.filter { !new.contains($0) }.prefix(5), showsAll = model.showsAllMachines
                    ConnectTitle(model: model)
                    ForEach(showsAll ? idle : Array(few), id: \.self) { name in MachineRow(model: model, name: name, isNew: new.contains(name)) }
                    if idle.count > few.count { MoreRow(title: showsAll ? "Fewer" : "All \(idle.count) machines", isOpen: showsAll) { model.machines.showAll(!showsAll) } }
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 12)
        }
        .scrollIndicators(.automatic)
        // Wherever you came from, the one you are in can be seen.
        .onAppear { if let id = model.workspace.selected { list.scrollTo(id) } }
        .onChange(of: model.workspace.selected) { if let id = model.workspace.selected { list.scrollTo(id) } }
        }
    }
}

private struct GroupTitle: View {
    let title: String
    var isCareful = false
    let help: String
    var add: (() -> Void)?
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(isCareful ? theme.error.color : theme.muted.color).lineLimit(1)
            Spacer(minLength: 4)
            if let add { Button(action: add) { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }.buttonStyle(QuietButton()).opacity(isHovered ? 1 : 0).help(help) }
        }
        .padding(.leading, 8).frame(height: 26).padding(.top, 4)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

/// Above the machines from your SSH settings. They are read again by themselves when something changes there. The button is for whoever wants to be sure.
private struct ConnectTitle: View {
    let model: Model
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @State private var turns = 0.0
    var body: some View {
        HStack(spacing: 4) {
            Text("Connect").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.muted.color).lineLimit(1)
            Spacer(minLength: 4)
            Button { withAnimation(isCalm ? nil : .easeInOut(duration: 0.6)) { turns += 1 }; model.machines.sync() } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold)).rotationEffect(.degrees(turns * 360))
            }
            .buttonStyle(QuietButton()).help("Read your SSH settings again").accessibilityLabel("Read your SSH settings again")
        }
        .padding(.leading, 8).frame(height: 26).padding(.top, 4)
    }
}

/// A machine from your SSH settings, one click away.
private struct MachineRow: View {
    let model: Model, name: String, isNew: Bool
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        Button { model.openMachine(name) } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(theme.muted.color.opacity(isHovered ? 1 : 0.6)).frame(width: 14)
                Text(name).font(.system(size: 13)).foregroundStyle(isHovered || isNew ? theme.text.color : theme.muted.color).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if isNew { Text("new").font(.system(size: 11)).foregroundStyle(theme.muted.color).fixedSize() }
            }
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.text.color.opacity(isHovered ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }
        .help("Connect to \(name)")
    }
}

private struct MoreRow: View {
    let title: String, isOpen: Bool, action: () -> Void
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold)).frame(width: 14)
                Text(title).font(.system(size: 12))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovered ? theme.text.color : theme.muted.color)
            .padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }
    }
}

struct TerminalRow: View {
    let model: Model, record: TerminalRecord, number: Int
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    @State private var isTarget = false

    var body: some View {
        let isSelected = model.workspace.selected == record.id, isShown = model.panes.contains(record.id), isWaiting = record.activity.isWaiting
        HStack(alignment: .top, spacing: 8) {
            ZStack {
                if model.showsNumbers, number < 10 { Text("\(number)").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(theme.muted.color) } else { Mark(record, isAway: model.away.contains(record.id)) }
            }
            .frame(width: 14, height: 17)
            VStack(alignment: .leading, spacing: 2) {
                if model.renaming == record.id { NameField(model: model, record: record) } else {
                    Text(model.name(record)).font(.system(size: 13, weight: record.isUnseen || isWaiting ? .semibold : .medium)).foregroundStyle(model.databases.isCareful(record) ? theme.error.color : theme.text.color).lineLimit(1).truncationMode(.tail).frame(height: 17)
                }
                Text(model.away.contains(record.id) ? "not connected" : model.sentence(record)).font(.system(size: 11)).foregroundStyle(isWaiting ? theme.attention.color : theme.muted.color).lineLimit(1).truncationMode(.tail).frame(height: 14)
            }
            Spacer(minLength: 0)
            if isHovered, model.renaming != record.id {
                Button { model.askToClose(record.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }.buttonStyle(QuietButton()).help("Close").frame(height: 33)
            } else if !record.linedUp.isEmpty {
                HStack(spacing: 3) { Image(systemName: "clock").font(.system(size: 9, weight: .medium)); Text("\(record.linedUp.count)").font(.system(size: 11)).monospacedDigit() }
                    .foregroundStyle(theme.muted.color).frame(height: 17).padding(.trailing, 4).help("Waiting to be sent: \(record.linedUp[0].text)")
            }
        }
        .padding(.leading, 8).padding(.trailing, 4).padding(.vertical, 6)
        .frame(height: Size.row, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 7).fill(isSelected ? theme.text.color.opacity(0.11) : isShown ? theme.text.color.opacity(0.06) : isHovered ? theme.text.color.opacity(0.05) : .clear))
        .overlay(alignment: .top) { if isTarget { Capsule().fill(theme.working.color).frame(height: 2).offset(y: -1) } }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) { model.startRenaming(record.id) }
        .simultaneousGesture(TapGesture().onEnded { if model.renaming != record.id { model.select(record.id) } })
        .draggable(RowID(id: record.id)) { Text(model.name(record)).font(.system(size: 13, weight: .medium)).padding(6) }
        .dropDestination(for: RowID.self) { rows, _ in rows.first.map { model.move($0.id, before: record.id) }; return true } isTargeted: { isTarget = $0 }
        .contextMenu {
            Button("Rename…") { model.startRenaming(record.id) }
            Button("Line Up a Message…") { model.compose(for: record.id) }
            if !isShown { Button("Show Beside This One") { model.showBeside(record.id) } }
            if let folder = record.folder { Button("Copy Folder Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(folder, forType: .string) } }
            Divider()
            Button("Close Terminal") { model.askToClose(record.id) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model.name(record)), \(model.sentence(record))")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct NameField: View {
    let model: Model, record: TerminalRecord
    @State private var text = ""
    @FocusState private var isFocused: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        TextField("", text: $text, prompt: Text("Name"))
            .textFieldStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.text.color).frame(height: 17)
            .focused($isFocused)
            .onAppear { text = record.ownName ?? model.name(record); isFocused = true }
            .onSubmit { model.rename(record.id, to: text) }
            .onExitCommand { model.renaming = nil; model.focusTerminal() }
            .onChange(of: isFocused) { _, now in if !now, model.renaming == record.id { model.rename(record.id, to: text == model.name(record) ? record.ownName ?? "" : text) } }
    }
}

/// A row of the list while it is dragged. It has a kind of its own, so nothing else takes it for text.
struct RowID: Codable, Transferable {
    let id: String
    static let kind = UTType(exportedAs: "local.linger.terminal")
    static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: kind) }
    var item: NSItemProvider { let p = NSItemProvider(); p.register(self); return p }
}
