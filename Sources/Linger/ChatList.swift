import LingerCore
import SwiftUI

/// The second tab: every past chat with Claude, one click away.
struct ChatList: View {
    let model: Model
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var chats = model.chats
        let found = chats.found, isSearching = !chats.query.trimmingCharacters(in: .whitespaces).isEmpty
        let order = found + chats.said.map(\.chat)
        VStack(spacing: 0) {
            SearchField(text: $chats.query, prompt: "Title, folder or words in it") { step in if !order.isEmpty { chats.chosen = (chats.chosen + step + order.count) % order.count } } go: { if order.indices.contains(chats.chosen) { chats.open(order[chats.chosen], beside: $0) } } leave: { model.focusTerminal() }
                .padding(.horizontal, 10).padding(.bottom, 6)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if isSearching {
                            ForEach(found) { ChatRow(model: model, chat: $0, isChosen: order.indices.contains(chats.chosen) && order[chats.chosen].id == $0.id) }
                            if !chats.said.isEmpty {
                                ListTitle("Said in a Chat")
                                ForEach(chats.said) { ChatRow(model: model, chat: $0.chat, said: $0.text, isChosen: order.indices.contains(chats.chosen) && order[chats.chosen].id == $0.id) }
                            }
                            if order.isEmpty, !chats.isSearching { EmptyNote("Nothing found.") }
                        } else if chats.all.isEmpty {
                            EmptyNote("Chats with Claude show up here, from this Mac and from machines you are connected to. One click continues them.")
                        } else {
                            ForEach(chatDays(chats.all, now: model.now), id: \.title) { day in
                                ListTitle(day.title)
                                ForEach(day.chats) { ChatRow(model: model, chat: $0) }
                            }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 12)
                }
                .onChange(of: chats.chosen) { _, i in if order.indices.contains(i) { scroll.scrollTo(order[i].id) } }
            }
        }
        .onAppear { chats.refresh() }
    }
}

private struct ChatRow: View {
    let model: Model, chat: PastChat
    var said: String?
    var isChosen = false
    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        let chats = model.chats, t = chats.terminal(chat), other = chats.elsewhere[chat.id]
        let isShown = t.map { $0.id == model.workspace.selected } ?? false
        let place = other.map { $0?.localizedName.map { "open in \($0)" } ?? "open somewhere else" }
        Button { chats.open(chat, beside: NSEvent.modifierFlags.contains(.command)) } label: {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.title).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.text.color).lineLimit(1).truncationMode(.tail).frame(height: 17)
                    Text(said ?? [chat.detail(home: home, now: model.now), place].compactMap(\.self).joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(theme.muted.color).lineLimit(said == nil ? 1 : 2).truncationMode(.tail)
                }
                Spacer(minLength: 0)
                if let t { Mark(t, isAway: model.away.contains(t.id)).frame(height: 17) }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.text.color.opacity(isShown || isChosen ? 0.11 : isHovered ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }
        .help((t == nil ? "Continue this chat in a new terminal.\n" : "Go to this chat.\n") + chat.first)
        .contextMenu {
            Button(t == nil ? "Continue" : "Go to It") { chats.open(chat) }
            Button("Continue Beside This One") { chats.open(chat, beside: true) }
            Button("Continue as a Copy") { chats.open(chat, asCopy: true) }
            Divider()
            Button("Copy the Command") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Chats.command(chat), forType: .string) }
        }
    }
    private var home: String { if case .machine(let name) = chat.place { model.workspace.terminals.first { $0.place == .machine(name) }?.remoteHome ?? "" } else { model.home } }
}

struct ListTitle: View {
    let title: String
    @Environment(\.theme) private var theme
    init(_ title: String) { self.title = title }
    var body: some View { Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.muted.color).lineLimit(1).padding(.leading, 8).frame(height: 26).padding(.top, 4) }
}

struct EmptyNote: View {
    let text: String
    @Environment(\.theme) private var theme
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12)).foregroundStyle(theme.muted.color).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.top, 10) }
}

struct SearchField: View {
    @Binding var text: String
    let prompt: String
    var step: (Int) -> Void = { _ in }, go: (_ beside: Bool) -> Void = { _ in }, leave: () -> Void = {}
    /// Gets the keyboard as soon as it is there.
    var isFirst = true
    @Environment(\.theme) private var theme
    @FocusState private var isFocused: Bool
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(theme.muted.color)
            TextField("", text: $text).textFieldStyle(.plain).background(alignment: .leading) { if text.isEmpty { Prompt(prompt) } }.accessibilityLabel(prompt).font(.system(size: 12)).foregroundStyle(theme.text.color).focused($isFocused)
                .onKeyPress(.downArrow) { step(1); return .handled }
                .onKeyPress(.upArrow) { step(-1); return .handled }
                .onKeyPress(.escape) { if text.isEmpty { leave() } else { text = "" }; return .handled }
                .onSubmit { go(NSEvent.modifierFlags.contains(.command)) }
            if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(theme.muted.color) }.buttonStyle(.plain) }
        }
        .padding(.horizontal, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(theme.text.color.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.working.color.opacity(isFocused ? 0.6 : 0)))
        .onAppear { if isFirst { DispatchQueue.main.async { isFocused = true } } }
    }
}
