import LingerCore
import SwiftUI

/// ⌘E: every terminal with its last lines, to see in one look how things stand.
struct Overview: View {
    let model: Model
    @Environment(\.theme) private var theme
    @State private var lines: [String: [String]] = [:]

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 420), spacing: 12)], spacing: 12) {
                    ForEach(model.workspace.inOrder) { t in Card(model: model, record: t, lines: lines[t.id] ?? [], isPointed: model.card == t.id) }
                }
                .padding(16)
            }
            .onChange(of: model.card) { _, now in scroll.scrollTo(now) }
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { model.columns = max(1, Int(($0 - 32 + 12) / (270 + 12))) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.terminal.color)
        .task { while !Task.isCancelled { lines = model.lastLines(7); try? await Task.sleep(for: .seconds(1)) } }
    }

    private struct Card: View {
        let model: Model, record: TerminalRecord, lines: [String], isPointed: Bool
        @Environment(\.theme) private var theme
        var body: some View {
            let isWaiting = record.activity.isWaiting
            Button { model.putAway(); model.select(record.id) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 7) {
                        Mark(record, isAway: model.away.contains(record.id))
                        Text(model.name(record)).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text.color).lineLimit(1)
                        Spacer(minLength: 6)
                        if record.place != .mac { Text(record.place.title).font(.system(size: 11)).foregroundStyle(theme.muted.color).lineLimit(1) }
                    }
                    Text(model.sentence(record)).font(.system(size: 11)).foregroundStyle(isWaiting ? theme.attention.color : theme.muted.color).lineLimit(1).padding(.leading, 21).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 1) { ForEach(Array(lines.enumerated()), id: \.offset) { _, line in Text(line.isEmpty ? " " : line).lineLimit(1).truncationMode(.tail) } }
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.text.color.opacity(0.75))
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 97, alignment: .bottom).clipped().padding(.top, 8)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 9).fill(isPointed ? theme.raised.color : theme.sidebar.color))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isWaiting ? theme.attention.color.opacity(0.8) : isPointed ? theme.muted.color : theme.hairline.color, lineWidth: isPointed ? 1.5 : 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { if $0, model.pointerMoved() { model.card = record.id } }
            .accessibilityAddTraits(isPointed ? .isSelected : [])
        }
    }
}

extension Model {
    func showOverview() { if panel == .overview { putAway() } else { card = workspace.selected; pointerPlace = NSEvent.mouseLocation; panel = .overview } }
    func lastLines(_ count: Int) -> [String: [String]] {
        controllers.mapValues { c in Array(c.view.rows.reversed().drop { $0.allSatisfy(\.isWhitespace) }.prefix(count).reversed()) }
    }
}
