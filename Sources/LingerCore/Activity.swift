import Foundation

/// What Claude says about itself.
public enum ChatStatus: Equatable, Sendable { case idle, working(String?), done, blocked(message: String?, isPermission: Bool) }

/// Anything that can change what a terminal is known to be doing.
public enum Signal: Sendable {
    case shell(ShellEvent)
    /// Nil when Claude has closed.
    case chat(ChatStatus?)
    case title(String)
    /// Read from a screen that has come to rest.
    case screen(ClaudeScreen)
    /// Nothing can be heard from it for now. It may well go on.
    case silent
    /// Back in a terminal that kept running meanwhile.
    case reattached
    /// The shell waits for a command. Seen on the screen, so it also tells of a command that ended while nobody listened.
    case prompt
    case gone
}

extension TerminalRecord {
    /// Commands shorter than this are no news when they end.
    static let newsAfter = 30.0
    /// Ended by hand: Ctrl-C, Ctrl-Z, a closed connection.
    private static let byHand: Set<Int> = [129, 130, 143, 146, 148]

    private mutating func become(_ new: Activity, _ now: Date) { activity = new; since = now }

    private mutating func finish(_ now: Date, isSeen: Bool) {
        if activity.isNews { return }
        become(isSeen ? .chatReady : .done(nil), now)
        isUnseen = !isSeen
    }

    private mutating func ask(_ question: Question, _ now: Date) {
        // The status comes first and the choices a moment later. That is still the same question.
        if let old = activity.question, old.isSame(as: question) || old.options.isEmpty { activity = .needsYou(question) } else { become(.needsYou(question), now) }
    }

    private mutating func leaveChat() { inChat = false; hasStatus = false; topic = nil; chat = nil }

    /// `isSeen`: someone is looking at this terminal right now.
    public mutating func take(_ signal: Signal, now: Date, isSeen: Bool) {
        switch signal {
        case .shell(.at(let folder, let branch, let jobs)):
            self.folder = folder; self.branch = branch; self.jobs = jobs
            leaveChat()
            if !activity.isNews { command = nil; if activity != .atPrompt { become(.atPrompt, now) } }

        case .shell(.started(let text)):
            leaveChat()
            (command, isCommandWhole) = presentable(text); isUnseen = false
            become(.running, now)

        case .shell(.startedMaybe(let text)): take(.shell(.started(text)), now: now, isSeen: isSeen)
        case .shell(.helperFails), .shell(.readOnly): break

        case .shell(.ended(let code)):
            let took = now.timeIntervalSince(since), wasChat = isChat
            if let command, !CommandName(command).isLookingAround { lastCommand = command; lastCommandEnded = now }
            leaveChat()
            if wasChat || isSeen || took < Self.newsAfter || Self.byHand.contains(code) { command = nil; become(.atPrompt, now) } else {
                become(code == 0 ? .done(duration(took)) : .failed("code \(code)"), now)
                isUnseen = true
            }

        case .shell(.connected(let link)):
            isKept = true
            if !link.home.isEmpty { remoteHome = link.home }
            if link.isNew, !link.folder.isEmpty { folder = link.folder; branch = nil }
        case .shell(.noHelper(_, let home)): isKept = false; if !home.isEmpty { remoteHome = home }
        case .shell(.ssh): break

        case .chat(nil):
            // Emptying the view takes back what was said before, but that is not Claude closing.
            guard hasStatus else { return }
            inChat = false; hasStatus = false
            become(command == nil ? .atPrompt : .running, now)

        case .chat(let status?):
            inChat = true; hasStatus = true
            switch status {
            case .idle: if activity.isNews && isUnseen { return }; if activity != .chatReady { become(.chatReady, now) }
            case .working(let what):
                let what = what.map { plain($0, limit: 120) }
                if case .working = activity { activity = .working(what) } else { become(.working(what), now) }
                isUnseen = false
            case .done: finish(now, isSeen: isSeen)
            case .blocked(let message, let isPermission): ask(Question(message: message, isPermission: isPermission), now)
            }

        case .title(let text):
            var name = plain(text, limit: 80), mark: Unicode.Scalar?
            if let first = name.unicodeScalars.first, first == "✳" || (0x2800...0x28ff).contains(first.value) { mark = first; name = String(name.dropFirst()).trimmingCharacters(in: .whitespaces) }
            guard isChat || mark != nil else { return }
            inChat = true
            if !name.isEmpty, name != "Claude Code", name.lowercased() != "claude" { topic = name }
            guard !hasStatus, let mark else { return }
            if mark == "✳" {
                if case .working = activity { finish(now, isSeen: isSeen) } else if !activity.isWaiting, !activity.isNews { become(.chatReady, now) }
            } else if case .working = activity {} else { become(.working(nil), now); isUnseen = false }

        case .screen(let screen):
            if hasStatus {
                if case .asks(let question) = screen, activity.isWaiting { ask(question, now) }
                return
            }
            switch screen {
            case .asks(let question): inChat = true; ask(question, now)
            case .working: inChat = true; if case .working = activity {} else { become(.working(nil), now); isUnseen = false }
            case .ready:
                inChat = true
                switch activity {
                case .working: finish(now, isSeen: isSeen)
                case .chatReady, .done, .failed: break
                default: become(.chatReady, now)
                }
            case .unknown: break
            }

        case .silent, .reattached: hasStatus = false

        case .prompt:
            if isChat { leaveChat(); command = nil; become(.atPrompt, now); return }
            guard activity == .running else { return }
            if let command, !CommandName(command).isLookingAround { lastCommand = command; lastCommandEnded = nil }
            if isSeen { command = nil; become(.atPrompt, now) } else { become(.done(nil), now); isUnseen = true }

        case .gone: leaveChat(); become(.ended, now)
        }
    }

    /// Someone looked at it, so it is no longer news.
    public mutating func look() {
        isUnseen = false
        if activity.isNews { if isChat { activity = .chatReady } else { activity = .atPrompt; command = nil } }
    }
}
