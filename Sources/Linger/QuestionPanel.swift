import LingerCore
import SwiftUI

/// The whole question, hanging from the top line: what it is about, every answer, and room for your own words.
struct QuestionPanel: View {
    let model: Model, record: TerminalRecord, question: Question
    @Environment(\.theme) private var theme
    @FocusState private var isWriting: Bool
    private var text: Binding<String> { let key = model.wordsKey(record.id, question); return Binding { model.words[key] ?? "" } set: { model.words[key] = $0.isEmpty ? nil : $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !question.text.isEmpty { Text(question.text).font(.system(size: 14, weight: .medium)).foregroundStyle(theme.text.color).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            if let detail = question.detail { Detail(text: detail) }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { i, answer in
                    if model.writing == i { field(i, answer) } else { AnswerRow(model: model, answer: answer, hasTicks: question.isMultiple, number: i + 1, isPointed: model.pointed == i) { model.choose(i) } }
                }
            }
            .padding(.horizontal, -8)
            HStack(spacing: 8) {
                Button("Open Terminal") { model.select(record.id) }.buttonStyle(WordButton())
                Button("Later") { model.later(record.id) }.buttonStyle(WordButton()).help("It stays marked in the list")
                Spacer()
                if question.isMultiple { Button("Next") { model.goOn() }.buttonStyle(WordButton(weight: .attention)).help("Return") }
            }
        }
        .padding(16)
        .frame(maxWidth: 640, alignment: .leading)
        .background(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(theme.raised.color).shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.18), radius: 18, y: 8))
        .overlay(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).strokeBorder(theme.hairline.color))
        .onChange(of: model.writing) { _, now in if now != nil { isWriting = true } }
        .id(model.wordsKey(record.id, question))
    }

    private func field(_ i: Int, _ answer: Answer) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                TextField("", text: text, prompt: Text("Your own words"), axis: .vertical).textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...5).focused($isWriting)
                    .onSubmit(send).onExitCommand { model.writing = nil; model.focusTerminal() }.onAppear { isWriting = true }
                Button(model.isQuestionGone ? "Send as a Message" : "Send", action: send).buttonStyle(WordButton(weight: .attention)).disabled(text.wrappedValue.allSatisfy(\.isWhitespace))
            }
            .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.terminal.color)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.attention.color.opacity(0.7)))
            if model.isQuestionGone { Text(model.away.contains(record.id) ? "\(record.place.title) can’t be reached right now. Your words go off as a message once it can." : "Claude isn’t asking this any more. Your words can still go as a message.").font(.system(size: 12)).foregroundStyle(theme.muted.color).padding(.leading, 10) }
        }
        .padding(.horizontal, 2).padding(.vertical, 2)
    }

    private func send() { model.send(text.wrappedValue) }
}

/// A command, a change or a plan, as it is.
private struct Detail: View {
    let text: String
    @Environment(\.theme) private var theme
    var body: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line).foregroundStyle(ink(line)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: lines.count < 13)
        .background(RoundedRectangle(cornerRadius: 7).fill(theme.terminal.color)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.hairline.color))
    }
    /// Added and removed lines of a change, as "12 +text" and "12 -text".
    private func ink(_ line: Substring) -> Color {
        let rest = line.drop { $0 == " " || $0.isNumber }
        guard rest.startIndex != line.startIndex, let mark = rest.first else { return theme.text.color }
        return mark == "+" ? theme.done.color : mark == "-" ? theme.error.color : theme.text.color
    }
}

private struct AnswerRow: View {
    let model: Model, answer: Answer, hasTicks: Bool, number: Int, isPointed: Bool, choose: () -> Void
    @Environment(\.theme) private var theme
    var body: some View {
        Button(action: choose) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(number)").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(isPointed ? theme.onAttention.color : theme.muted.color)
                    .frame(width: 18, height: 18).background(RoundedRectangle(cornerRadius: 5).fill(isPointed ? theme.attentionFill.color : theme.text.color.opacity(0.09)))
                if hasTicks { Image(systemName: answer.isOn == true ? "checkmark.square.fill" : "square").font(.system(size: 13)).foregroundStyle(answer.isOn == true ? theme.attention.color : theme.muted.color).opacity(answer.isOn == nil ? 0 : 1) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(answer.label).font(.system(size: 13)).foregroundStyle(theme.text.color)
                    if let detail = answer.detail { Text(detail).font(.system(size: 12)).foregroundStyle(theme.muted.color) }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.text.color.opacity(isPointed ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { model.pointed = number - 1 } }
        .accessibilityAddTraits(isPointed ? .isSelected : [])
    }
}
