import AppKit
import LingerCore

/// Why the machine in front is slow right now.
struct Slow: Equatable { let place: Place, why: Pulse.Trouble }

/// Keeps an ear on the machine whose terminal is in front, over the connection that is there anyway. When things there take long, the line at the top says why.
@MainActor final class Pulses {
    private unowned let model: Model
    /// Seconds between two questions.
    var every = 5.0 { didSet { start() } }
    /// Where a machine keeps its numbers. The tests have a folder of their own.
    var proc = "/proc"
    private var timer: Timer?, talk: Command.Conversation?, place: Place?, turn = 0, pulse = Pulse()
    private var number = 0, asked: (what: String, at: Double)?, hasAnswered = false, restsUntil = 0.0

    init(model: Model) { self.model = model }

    func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = every / 5; RunLoop.main.add(t, forMode: .common); timer = t
    }

    func stop() {
        talk?.end(); talk = nil; place = nil; asked = nil; turn += 1; pulse = Pulse()
        show()
    }

    /// The terminal someone is looking at, if it is on a machine.
    private var inFront: TerminalRecord? {
        guard model.isWindowInFront(), !model.showsDatabase, let t = model.selected, case .machine = t.place else { return nil }
        return t
    }

    private func tick() {
        let now = Command.Conversation.uptime
        guard let t = inFront else { if talk != nil { stop() }; return }
        if talk != nil, t.place != place { stop() }
        if talk == nil { guard now > restsUntil, model.controllers[t.id]?.connection?.isUp == true else { return }; begin(t) }
        // One question at a time. To find out who it is takes a moment longer.
        if let asked { pulse.waits(now - asked.at - (asked.what.hasPrefix("who") ? 2 : 0)); show(); return }
        number += 1; ask("\(number)")
    }

    private func begin(_ t: TerminalRecord) {
        turn += 1; let mine = turn
        place = t.place; pulse = Pulse(); asked = nil; hasAnswered = false
        talk = Command.Conversation(model.ssh, model.machines.listenArguments(t, MachineScript.pulse(proc: proc)), environment: model.environment,
                                    onLine: { [weak self] line, at in DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.turn == mine { self.heard(line, at) } } } },
                                    onEnd: { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.turn == mine { self.ended() } } } })
        if talk == nil { ended() }
    }

    private func ask(_ what: String) { asked = (what, Command.Conversation.uptime); talk?.say(what) }

    private func heard(_ line: String, _ at: Double) {
        // A shell there may say something of its own first.
        guard let a = asked, line.split(separator: " ").first == a.what.split(separator: " ").first else { return }
        asked = nil; hasAnswered = true
        if let next = pulse.heard(line, after: at - a.at) { ask(next) }
        show()
    }

    /// It ended by itself. Either the connection is gone and will be back, or nothing may be started there beside the terminals. Then asking again and again wouldn't help.
    private func ended() { restsUntil = hasAnswered ? 0 : Command.Conversation.uptime + every * 12; stop() }

    private func show() {
        let new = pulse.trouble.flatMap { why in place.map { Slow(place: $0, why: why) } }
        if new != model.slow { model.slow = new }
    }
}
