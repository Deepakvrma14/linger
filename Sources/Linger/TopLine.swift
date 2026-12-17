import LingerCore
import SwiftUI

/// The line above the terminals. Usually it says where you are. When someone needs you, it says who and what for.
struct TopLine: View {
    let model: Model

    var body: some View {
        let theme = model.theme
        ZStack {
            WindowHandle()
            switch model.line {
            case .needsYou(let t, let q, _, let count): NeedsYou(model: model, record: t, question: q, count: count)
            case .finished(let t): Finished(model: model, record: t).id(t.id)
            case .calm: if model.showsDatabase, let b = model.databases.shown { BrowserLine(model: model, browser: b) } else if let t = model.selected { if let notice = model.notices[t.id] { NoticeLine(model: model, record: t, notice: notice) } else if t.database != nil { DatabaseLine(model: model, record: t) } else { Calm(model: model, record: t) } }
            }
        }
        .overlay(alignment: .trailing) { if let id = model.hasCopied, model.showsDatabase ? id == "browser" : model.panes.contains(id) { Copied(theme: theme, ground: background) } }
        .padding(.leading, !model.settings.hidesSidebar ? 0 : model.isFullScreen ? 38 : 78)
        .overlay(alignment: .leading) { if model.isFullScreen, model.settings.hidesSidebar { LeaveFullScreen().padding(.leading, 10) } }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background)
        .overlay(alignment: .bottom) { theme.hairline.color.frame(height: 1) }
        .environment(\.theme, theme)
    }

    private var background: SwiftUI.Color {
        switch model.line {
        case .needsYou: model.theme.terminal.mixed(with: model.theme.attentionFill, model.theme.isDark ? 0.2 : 0.34).color
        case .finished(let t): model.theme.terminal.mixed(with: t.hasFailed ? model.theme.error : model.theme.done, 0.14).color
        case .calm: if model.showsDatabase { (model.databases.shown?.isCareful == true ? model.theme.terminal.mixed(with: model.theme.error, 0.13) : model.theme.terminal).color } else if let t = model.selected, model.databases.isCareful(t) { model.theme.terminal.mixed(with: model.theme.error, model.databases.allowsChanges(t) ? 0.34 : 0.13).color } else { model.theme.terminal.color }
        }
    }
}

/// Claude on a machine can't reach this Mac's clipboard itself and asks the terminal to do it. This says that it has worked.
private struct Copied: View {
    let theme: Theme, ground: SwiftUI.Color
    var body: some View {
        HStack(spacing: 5) { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)); Text("Copied").font(.system(size: 12, weight: .medium)) }
            .foregroundStyle(theme.done.color).padding(.horizontal, 14).frame(maxHeight: .infinity).background(ground)
            .allowsHitTesting(false).transition(.opacity)
    }
}

private struct Calm: View {
    let model: Model, record: TerminalRecord
    @Environment(\.theme) private var theme
    var body: some View { GeometryReader { line($0.size.width).frame(maxHeight: .infinity) } }

    private func line(_ width: Double) -> some View {
        // Why it is slow right now matters more than where it is. In a small window, there is only room for one of them.
        let slow = model.slow.flatMap { $0.place == record.place ? $0.why : nil }, isTight = slow != nil && width < 620
        return HStack(spacing: 10) {
            HStack(spacing: 7) {
                Mark(record)
                Text(model.name(record)).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text.color).lineLimit(1).truncationMode(.middle)
                    .onTapGesture(count: 2) { model.startRenaming(record.id) }
            }
            .layoutPriority(2)
            if isTight {} else if let folder = record.folder { Fitting(shorterPaths(shortPath(folder, home: record.place == .mac ? model.home : record.remoteHome ?? ""))) { Text($0) }.layoutPriority(1) }
            else if record.place != .mac, !record.wasConnected { Text("connecting…") }
            if !isTight, let branch = record.branch { Fitting([CGFloat?.none, 88]) { width in HStack(spacing: 4) { Image(systemName: "arrow.triangle.branch").font(.system(size: 10)); Text(branch).lineLimit(1).truncationMode(.middle).frame(maxWidth: width) } } }
            if record.place != .mac, record.place.isCareful || !isTight && record.place.title != model.name(record) { Text(record.place.title).fontWeight(record.place.isCareful ? .semibold : nil).foregroundStyle(record.place.isCareful ? theme.error.color : theme.muted.color).lineLimit(1).layoutPriority(1.5) }
            if !record.linedUp.isEmpty { Button { model.compose(for: record.id) } label: { HStack(spacing: 4) { Image(systemName: "clock").font(.system(size: 10)); Text(record.linedUp.count == 1 ? "1 message lined up" : "\(record.linedUp.count) messages lined up") } }.buttonStyle(.plain).help("See or change them (⌘L)") }
            Spacer(minLength: 8)
            if let slow {
                ViewThatFits(in: .horizontal) { hint(slow.words); hint(slow.short); hint("") }
                    .foregroundStyle(theme.text.color).help(slow.words + ". " + slow.more(on: record.place.title)).layoutPriority(1.5)
            }
            HStack(spacing: 0) {
                Button { model.newBeside() } label: { Image(systemName: "rectangle.split.2x1") }.buttonStyle(QuietButton(isOn: model.panes.count > 1)).help("New terminal beside this one (⌘D)")
            }
        }
        .font(.system(size: 12)).foregroundStyle(theme.muted.color)
        .padding(.leading, 14).padding(.trailing, 8)
    }
    private func hint(_ words: String) -> some View { HStack(spacing: 5) { Image(systemName: "hourglass").font(.system(size: 10.5)); if !words.isEmpty { Text(words).lineLimit(1) } }.fixedSize().contentShape(Rectangle()) }
}

/// The first of these for which there is room, or nothing. What is cut off at any place only looks untidy.
private struct Fitting<Choice: Hashable, Content: View>: View {
    let choices: [Choice], content: (Choice) -> Content
    init(_ choices: [Choice], @ViewBuilder content: @escaping (Choice) -> Content) { self.choices = choices; self.content = content }
    var body: some View { ViewThatFits(in: .horizontal) { ForEach(choices, id: \.self) { content($0).lineLimit(1).fixedSize() }; SwiftUI.Color.clear.frame(width: 0, height: 1) } }
}

/// Which database this is. One that needs care is red, and says whether it can be changed.
private struct DatabaseLine: View {
    let model: Model, record: TerminalRecord
    @Environment(\.theme) private var theme
    var body: some View {
        let d = model.databases[record.database], isCareful = model.databases.isCareful(record), isOpen = model.databases.allowsChanges(record)
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: !isCareful ? "cylinder.split.1x2" : isOpen ? "lock.open" : "lock").font(.system(size: 11)).foregroundStyle(isCareful ? theme.error.color : theme.muted.color).frame(width: 14)
                Text(model.name(record)).font(.system(size: 13, weight: .semibold)).foregroundStyle(isCareful ? theme.error.color : theme.text.color).lineLimit(1)
            }
            .layoutPriority(2)
            Group {
                Text(d?.detail ?? "Not in your file any more").lineLimit(1).truncationMode(.middle)
                if isCareful { Text(isOpen ? "Changes are allowed" : "Read-only").fontWeight(isOpen ? .semibold : .regular).foregroundStyle(isOpen ? theme.text.color : theme.muted.color).lineLimit(1).layoutPriority(1) }
            }
            Spacer(minLength: 8)
            if let d { Button { model.databases.browse(d.name) } label: { HStack(spacing: 5) { Image(systemName: "tablecells").font(.system(size: 11)); Text("Tables") } }.buttonStyle(WordButton()).fixedSize().help("Look at \(d.name) without writing anything (⇧⌘D)") }
            if isCareful { Button(isOpen ? "Make Read-Only Again" : "Allow Changes…") { model.databases.allowChanges(record.id, !isOpen) }.buttonStyle(WordButton()).fixedSize() }
            Button { model.newBeside() } label: { Image(systemName: "rectangle.split.2x1") }.buttonStyle(QuietButton(isOn: model.panes.count > 1)).help("Connect once more, beside this one (⌘D)")
        }
        .font(.system(size: 12)).foregroundStyle(theme.muted.color)
        .padding(.leading, 14).padding(.trailing, 8)
    }
}

/// The databases side by side. The same table in another one is a click away.
private struct BrowserLine: View {
    let model: Model, browser: Browser
    @Environment(\.theme) private var theme
    var body: some View {
        let all = model.databases.all, entry = browser.entry, isListed = all.contains { $0.name == entry }
        HStack(spacing: 10) {
            // With the list at the side, one name is enough.
            if !model.settings.hidesSidebar { title } else { ViewThatFits(in: .horizontal) {
                HStack(spacing: 2) { ForEach(all) { d in name(d.name, d.isCareful) }; if !isListed { name(entry, browser.isCareful) } }.fixedSize()
                Menu(entry) { ForEach(all) { d in Button(d.name) { model.databases.browse(d.name) } } }.menuStyle(.button).buttonStyle(WordButton()).fixedSize()
            }
            .layoutPriority(2) }
            if browser.hasSeveral, let names = browser.catalog?.databases {
                Menu { ForEach(names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { n in Button { model.databases.browse(entry + "/" + n) } label: { if n == browser.databaseName { Image(systemName: "checkmark") }; Text(n) } } } label: {
                    HStack(spacing: 6) { Text(browser.databaseName ?? "Choose a database").lineLimit(1); Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(theme.muted.color) }
                }
                    .menuStyle(.button).buttonStyle(WordButton()).fixedSize().help("Open another database on \(entry)").layoutPriority(1)
            }
            Text(browser.database.map { browser.hasSeveral ? $0.place : $0.detail } ?? "Not in your file any more").lineLimit(1).truncationMode(.middle)
            if browser.isCareful { Text("Read-only").foregroundStyle(theme.text.color).fixedSize().help("Nothing can be changed here. The server itself makes sure of that.") }
            Spacer(minLength: 8)
            if let d = browser.database { Button { model.databases.open(d) } label: { HStack(spacing: 5) { Image(systemName: "terminal").font(.system(size: 11)); Text("Terminal") } }.buttonStyle(WordButton()).fixedSize().help("Write to \(browser.name) in psql") }
        }
        .font(.system(size: 12)).foregroundStyle(theme.muted.color)
        .padding(.leading, model.settings.hidesSidebar ? 6 : 14).padding(.trailing, 8)
    }
    private var title: some View {
        HStack(spacing: 7) {
            Image(systemName: browser.isCareful ? "lock" : "cylinder.split.1x2").font(.system(size: 11)).foregroundStyle(browser.isCareful ? theme.error.color : theme.muted.color).frame(width: 14)
            Text(browser.entry).font(.system(size: 13, weight: .semibold)).foregroundStyle(browser.isCareful ? theme.error.color : theme.text.color).lineLimit(1)
        }
        .layoutPriority(2)
    }
    private func name(_ n: String, _ isCareful: Bool) -> some View {
        let isOn = n == browser.entry
        return Button { if !isOn { model.databases.browse(n) } } label: {
            Text(n).font(.system(size: 13, weight: isOn ? .semibold : .regular)).foregroundStyle(isCareful ? theme.error.color.opacity(isOn ? 1 : 0.8) : isOn ? theme.text.color : theme.muted.color).lineLimit(1)
                .padding(.horizontal, 9).frame(height: 25).background(RoundedRectangle(cornerRadius: 6).fill(isOn ? (isCareful ? theme.error.color.opacity(0.16) : theme.text.color.opacity(0.1)) : .clear)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Amber: the only thing in the app that has this colour.
private struct NeedsYou: View {
    let model: Model, record: TerminalRecord, question: Question, count: Int
    @Environment(\.theme) private var theme

    var body: some View { GeometryReader { line($0.size.width).frame(maxHeight: .infinity) } }

    private func line(_ width: Double) -> some View {
        HStack(spacing: 10) {
            Button { model.toggleQuestion() } label: {
                HStack(spacing: 8) {
                    Mark(.waiting)
                    (Text(model.name(record)).fontWeight(.semibold) + Text("  \(question.phrase)")).font(.system(size: 13)).foregroundStyle(theme.text.color).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(theme.attention.color).rotationEffect(.degrees(model.panel == .question ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Show the whole question (⇧⌘J)")
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                // What is asked matters more than the answers. They are in the panel below as well, so they only stand here while more than a third is left for the question.
                AtMost(width: width * 0.62 - 60) { ViewThatFits(in: .horizontal) { answers(question.quick); answers([]) } }
                if count > 1 { Text("1 of \(count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(theme.attention.color) }
                Button { model.later(record.id) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }.buttonStyle(QuietButton()).help("Later. It stays marked in the list.")
            }
            .layoutPriority(1)
        }
        .padding(.leading, 14).padding(.trailing, 8)
    }

    private func answers(_ all: [Answer]) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(all.enumerated()), id: \.offset) { i, answer in
                Button(answer.label.count > 26 ? answer.label.prefix(25) + "…" : answer.label) { model.press(answer, of: question, in: record.id) }
                    .buttonStyle(WordButton(weight: i == 0 ? .attention : .plain)).help((answer.detail ?? answer.label) + " (⌥⌘\(i + 1))").disabled(!model.isArmed || model.answered != nil)
            }
            Button("Open") { model.select(record.id) }.buttonStyle(WordButton(weight: all.isEmpty ? .attention : .plain)).help("Go to this terminal (⌘J)")
        }
        .fixedSize()
    }
}

/// Takes the room its content needs, up to a limit.
private struct AtMost: Layout {
    let width: Double
    private func proposal(_ p: ProposedViewSize) -> ProposedViewSize { ProposedViewSize(width: max(0, min(p.width ?? width, width)), height: p.height) }
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { subviews[0].sizeThatFits(proposal(p)) }
    func placeSubviews(in bounds: CGRect, proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) { subviews[0].place(at: bounds.origin, proposal: proposal(ProposedViewSize(bounds.size))) }
}

private struct Finished: View {
    let model: Model, record: TerminalRecord
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 8) {
            Mark(record)
            let news = record.news(name: model.name(record))
            (Text(news.who).fontWeight(.semibold) + Text("  \(news.what)")).font(.system(size: 13)).foregroundStyle(theme.text.color).lineLimit(1)
            Spacer(minLength: 8)
            if record.isChat { Button("Reply") { model.compose(for: record.id) }.buttonStyle(WordButton()).help("Write back without leaving this terminal") }
            Button("Open") { model.select(record.id) }.buttonStyle(WordButton())
            Button { model.dismissFinished(record) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }.buttonStyle(QuietButton()).help("Hide")
        }
        .padding(.leading, 14).padding(.trailing, 8)
    }
}

private struct NoticeLine: View {
    let model: Model, record: TerminalRecord, notice: Notice
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 8) {
            Text(notice.text).font(.system(size: 13)).foregroundStyle(theme.text.color).lineLimit(1).truncationMode(.middle).help(notice.detail ?? notice.text)
            Spacer(minLength: 8)
            if let refusal = notice.refusal { Button(refusal) { model.refuse(notice, in: record.id) }.buttonStyle(WordButton()) }
            if let button = notice.button { Button(button) { model.act(on: notice, in: record.id) }.buttonStyle(WordButton(weight: notice.isOffer ? .strong : .plain)) }
            Button { model.notices[record.id] = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }.buttonStyle(QuietButton()).help("Hide")
        }
        .padding(.leading, 14).padding(.trailing, 8)
    }
}
