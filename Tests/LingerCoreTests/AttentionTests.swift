import Foundation
import Testing
@testable import LingerCore

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

@Suite struct AttentionTests {
    private let q = Question(kind: .question, text: "Deploy now?", options: [Answer(label: "Yes", keys: "1")])
    private func workspace(_ states: [(String, Activity, Double)]) -> Workspace {
        var w = Workspace()
        for (id, activity, since) in states { w.add(TerminalRecord(id: id, place: .mac, created: start)); w.change(id) { $0.activity = activity; $0.since = at(since); if case .done = activity { $0.isUnseen = true } } }
        return w
    }

    @Test func calmWhenNobodyWaits() {
        #expect(Attention().line(workspace([("a", .atPrompt, 0), ("b", .working(nil), 0)]), visible: ["a"], now: at(1)) == .calm)
    }

    @Test func longestWaitingFirstAndCounted() {
        let w = workspace([("a", .atPrompt, 0), ("b", .needsYou(q), 20), ("c", .needsYou(q), 10)])
        guard case .needsYou(let t, let question, let place, let count) = Attention().line(w, visible: ["a"], now: at(30)) else { Issue.record(); return }
        #expect(t.id == "c" && question == q && place == 1 && count == 2)
    }

    @Test func theOneYouLookAtNeedsNoLine() {
        let w = workspace([("a", .needsYou(q), 0)])
        #expect(Attention().line(w, visible: ["a"], now: at(1)) == .calm)
        #expect(Attention().waiting(w).map(\.id) == ["a"], "it still counts for the Dock")
    }

    @Test func nobodyIsAskedWhatCantBeAnsweredNow() {
        // The connection to its machine is gone, so a click on an answer would lead nowhere.
        var a = Attention(); let w = workspace([("a", .atPrompt, 0), ("b", .needsYou(q), 5)])
        a.away = ["b"]; #expect(a.line(w, visible: ["a"], now: at(10)) == .calm && a.waiting(w).isEmpty && a.jump(w, from: "a") == nil)
        a.away = []; guard case .needsYou(let t, _, _, _) = a.line(w, visible: ["a"], now: at(11)) else { Issue.record("back again"); return }
        #expect(t.id == "b")
    }

    @Test func laterHidesOneQuestionOnly() {
        var a = Attention(); var w = workspace([("a", .atPrompt, 0), ("b", .needsYou(q), 5), ("c", .needsYou(q), 9)])
        a.later(w["b"]!)
        guard case .needsYou(let t, _, _, let count) = a.line(w, visible: ["a"], now: at(10)) else { Issue.record(); return }
        #expect(t.id == "c" && count == 1)
        a.later(w["c"]!); #expect(a.line(w, visible: ["a"], now: at(10)) == .calm)
        w.change("b") { $0.activity = .needsYou(Question(kind: .question, text: "And tests?")); $0.since = at(9.5) }
        guard case .needsYou(let again, _, _, _) = a.line(w, visible: ["a"], now: at(10)) else { Issue.record("a new question shows again"); return }
        #expect(again.id == "b")
    }

    @Test func laterIsForThisTimeOnly() {
        // The same command may want to run again an hour later. That is a new question, even if it reads the same.
        var a = Attention(); var w = workspace([("a", .atPrompt, 0), ("b", .needsYou(q), 5)])
        a.later(w["b"]!); #expect(a.line(w, visible: ["a"], now: at(6)) == .calm)
        w.change("b") { $0.activity = .working(nil); $0.since = at(7) }; #expect(a.line(w, visible: ["a"], now: at(8)) == .calm)
        w.change("b") { $0.activity = .needsYou(q); $0.since = at(9) }
        guard case .needsYou = a.line(w, visible: ["a"], now: at(10)) else { Issue.record("asked again"); return }
    }

    @Test func aChatInTheQuickTerminalCountsToo() {
        // It can be out of sight while its chat waits.
        var w = workspace([("a", .atPrompt, 0)]); var quick = TerminalRecord(id: "q", place: .mac, created: start); quick.activity = .needsYou(q); quick.since = at(3); w.quick = quick
        #expect(Attention().waiting(w).map(\.id) == ["q"])
        guard case .needsYou(let t, _, _, _) = Attention().line(w, visible: ["a"], now: at(4)) else { Issue.record(); return }
        #expect(t.id == "q" && Attention().line(w, visible: ["a", "q"], now: at(4)) == .calm, "but not while it is in front of you")
        var b = Attention(); #expect(b.jump(w, from: "a") == "q")
        w.quick?.activity = .done(nil); w.quick?.isUnseen = true; guard case .finished(let done) = Attention().line(w, visible: ["a"], now: at(4)) else { Issue.record(); return }
        #expect(done.id == "q")
    }

    @Test func finishedIsShownForAWhile() {
        let w = workspace([("a", .atPrompt, 0), ("b", .done(nil), 100)])
        guard case .finished(let t) = Attention().line(w, visible: ["a"], now: at(105)) else { Issue.record(); return }
        #expect(t.id == "b")
        #expect(Attention().line(w, visible: ["a"], now: at(113)) == .calm)
        var a = Attention(); a.seen(w["b"]!); #expect(a.line(w, visible: ["a"], now: at(105)) == .calm)
        #expect(Attention().nextChange(w, visible: ["a"], now: at(105)) == at(112), "when the app has to look again")
    }

    @Test func someoneWaitingBeatsNews() {
        let w = workspace([("a", .atPrompt, 0), ("b", .done(nil), 100), ("c", .needsYou(q), 50)])
        guard case .needsYou = Attention().line(w, visible: ["a"], now: at(101)) else { Issue.record(); return }
    }

    @Test func jumpingGoesRoundAndBack() {
        var a = Attention(); let w = workspace([("home", .atPrompt, 0), ("b", .needsYou(q), 20), ("c", .needsYou(q), 10), ("d", .done(nil), 5)])
        #expect(a.jump(w, from: "home") == "c")
        #expect(a.jump(w, from: "c") == "b")
        #expect(a.jump(w, from: "b") == "d", "then what finished")
        var calm = w; for id in ["b", "c", "d"] { calm.change(id) { $0.activity = .chatReady; $0.isUnseen = false } }
        #expect(a.jump(calm, from: "d") == "home", "back to where you were")
        #expect(a.jump(calm, from: "home") == nil)
    }
}
