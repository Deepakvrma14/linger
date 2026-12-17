import LingerCore
import SwiftUI

/// Write now, send later: the message goes off as soon as the terminal can take it.
struct Composer: View {
    let model: Model, record: TerminalRecord
    @Environment(\.theme) private var theme
    @FocusState private var isFocused: Bool
    /// Kept with the terminal, so that putting it away loses nothing.
    private var draft: Binding<String> { let id = record.id; return Binding { model.record(id)?.draft?.text ?? "" } set: { text in model.change(id) { $0.write(text) } } }
    /// Claude can close while someone writes to it. The words are still for Claude then.
    private var isForClaude: Bool { record.draft?.isForClaude ?? record.isChat }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            (Text("To ") + Text(model.name(record)).fontWeight(.semibold)).font(.system(size: 13)).foregroundStyle(theme.text.color).lineLimit(1)
            if !record.linedUp.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(record.linedUp.enumerated()), id: \.offset) { i, message in
                        HStack(spacing: 8) {
                            Image(systemName: "clock").font(.system(size: 10)).foregroundStyle(theme.muted.color)
                            Text(message.text).font(.system(size: 12)).foregroundStyle(theme.text.color).lineLimit(2)
                            Spacer(minLength: 4)
                            Button { model.unline(i, in: record.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }.buttonStyle(QuietButton()).help("Don't send it")
                        }
                    }
                }
            }
            TextField("", text: draft, axis: .vertical)
                .textFieldStyle(.plain).background(alignment: .topLeading) { if draft.wrappedValue.isEmpty { Prompt(isForClaude ? "Message for Claude" : "Command") } }.accessibilityLabel(isForClaude ? "Message for Claude" : "Command").font(.system(size: 13, design: isForClaude ? .default : .monospaced)).foregroundStyle(theme.text.color).lineLimit(1...8).focused($isFocused).onSubmit(send)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 7).fill(theme.terminal.color)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.hairline.color))
            HStack(spacing: 8) {
                Text(hint).font(.system(size: 12)).foregroundStyle(theme.muted.color).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(isFree ? "Send" : "Line Up", action: send).buttonStyle(WordButton(weight: .strong)).disabled(draft.wrappedValue.allSatisfy(\.isWhitespace))
            }
        }
        .padding(16)
        .frame(maxWidth: 560, alignment: .leading)
        .background(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(theme.raised.color).shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.18), radius: 18, y: 8))
        .overlay(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).strokeBorder(theme.hairline.color))
        .onAppear { isFocused = true }
    }

    private var isFree: Bool { isForClaude == record.isChat && !record.linedUp.contains { $0.isForClaude == isForClaude } && !record.activity.isBusy && !model.away.contains(record.id) && !model.isHeldBack(record.id) }
    private var hint: String {
        if model.away.contains(record.id) { return "Sent when \(record.place.title) is connected again." }
        if isForClaude != record.isChat { return isForClaude ? "You wrote this for Claude, which isn’t open here now. Sent once it is." : "You wrote this as a command. Runs once Claude has closed." }
        if model.isHeldBack(record.id) { return record.isChat ? "Something half-written is in Claude’s box. Sent once that has gone." : "Something half-written is at the prompt. Runs once that has gone." }
        if isFree { return record.isChat ? "Claude is free, so it goes off right away." : "Runs right away." }
        return record.isChat ? "Sent when Claude has finished what it's doing." : "Runs when the current command has ended."
    }
    private func send() {
        if let draft = model.record(record.id)?.draft { model.change(record.id) { $0.draft = nil }; model.lineUp(draft.text, in: record.id, isForClaude: draft.isForClaude) }
        if model.notices[record.id]?.action == .seeDraft { model.notices[record.id] = nil }
        model.putAway()
    }
}

extension Model {
    func compose(for id: String? = nil) {
        guard let id = id ?? workspace.selected else { return }
        composing = id; panel = .composer
    }

    /// `isForClaude`: nil means whatever is open there now. `isFirst`: before the ones that wait already.
    func lineUp(_ text: String, in id: String, isForClaude: Bool? = nil, isFirst: Bool = false) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        change(id) { $0.linedUp.insert(LinedUp(text, isForClaude: isForClaude ?? $0.isChat), at: isFirst ? 0 : $0.linedUp.count) }
        deliver(id)
    }
    /// Nothing runs there, but something half-written is in the way of a message.
    func isHeldBack(_ id: String) -> Bool {
        guard let t = workspace[id], !t.activity.isBusy, !t.activity.isWaiting, !away.contains(id), let c = controllers[id] else { return false }
        return !c.takesMessage
    }
    /// The connection broke before anything came back. It isn't sent again by itself, because it may have arrived all the same.
    func mayBeLost(_ message: LinedUp, in id: String) {
        change(id) { $0.draft = LinedUp([message.text, $0.draft?.text].compactMap(\.self).joined(separator: "\n"), isForClaude: message.isForClaude) }
        if notices[id] == nil { notices[id] = Notice("“\(plain(message.text, limit: 40))” may not have arrived, because the connection broke right then.", .seeDraft) }
    }
    func unline(_ i: Int, in id: String) { change(id) { if $0.linedUp.indices.contains(i) { $0.linedUp.remove(at: i) } } }

    /// Sends the next lined-up message if the terminal is free and nothing half-written is in the way.
    func deliver(_ id: String) {
        guard let t = workspace[id], let i = t.nextLinedUp, !away.contains(id), controllers[id]?.takesMessage == true, !delivering.contains(id) else { return }
        delivering.insert(id)
        change(id) { $0.linedUp.remove(at: i) }
        controllers[id]?.say(t.linedUp[i])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.delivering.remove(id); self?.deliver(id) }
    }
}
