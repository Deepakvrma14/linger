import Foundation

/// What a phone may say. Anything else, or anything of the wrong kind, is not read at all.
public enum FromPhone: Equatable, Sendable {
    /// Before anything else, from a phone that isn't known yet: the code shown on the Mac.
    case pair(code: String, name: String)
    /// At the start of every connection, from a known phone. `unlock` says Face ID was used a moment ago.
    case hello(phone: String, key: String, unlock: String?)
    /// Shows this terminal on the phone, at the phone's size.
    case watch(id: String, cols: Int, rows: Int)
    /// The phone's size has changed, for example because the keyboard came up.
    case size(cols: Int, rows: Int)
    case unwatch
    /// Into the terminal being watched, as if typed there.
    case keys(String)
    /// The terminal being watched takes the phone's size again, after the Mac took it back.
    case fit
    /// A finger moved over the terminal being watched: `lines` rows, more than zero towards what came before, over the cell at `column` and `row`.
    /// Only for a program that takes the mouse or fills the screen; otherwise the phone scrolls its own copy.
    case scroll(lines: Int, column: Int, row: Int)
    /// Looked at on the phone, so what is new there isn't new any more.
    case seen(id: String)
    /// A new terminal on this Mac, or on a machine.
    case open(machine: String?)
    /// `force`: even though something runs there. The phone has asked first.
    case close(id: String, force: Bool)
    /// One of the plain answers to a question a chat is asking, chosen by its place in the list.
    case answer(id: String, question: String, choice: Int)
    /// Words from the phone's own field, all at once, the way a paste arrives.
    case paste(String)
    /// The app is on the phone's screen, or not any more. Notifications are only for when it isn't.
    case shown(Bool)
    /// Face ID was used, and the phone's passkey signed the challenge.
    case unlock(credential: String, authenticator: Data, client: Data, signature: Data)
    /// Right after pairing: the passkey the phone has just made.
    case passkey(credential: String, publicKey: Data, authenticator: Data, client: Data)
    /// Right after pairing: this phone goes without Face ID.
    case noPasskey
    /// Where notifications for this phone go: Apple's push service.
    case push(WebPush.Subscription)

    /// More than anyone pastes at once.
    public static let mostKeys = 256 * 1024
    public static let columns = 20...400, rows = 5...200

    public static func read(_ text: String) -> FromPhone? {
        guard text.utf8.count <= mostKeys + 1024, let data = text.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let t = o["t"] as? String else { return nil }
        func string(_ key: String, limit: Int = 4096) -> String? { (o[key] as? String).flatMap { $0.isEmpty || $0.utf8.count > limit ? nil : $0 } }
        func number(_ key: String) -> Int? {
            guard let n = o[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return Int(max(-1e6, min(1e6, n.doubleValue)).rounded(.down))
        }
        func flag(_ key: String) -> Bool? {
            guard let value = o[key] else { return false }
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
            return n.boolValue
        }
        func bytes(_ key: String) -> Data? { string(key, limit: 16 * 1024).flatMap { Data(base64URL: $0) } }
        func size() -> (Int, Int)? {
            guard let c = number("cols"), let r = number("rows") else { return nil }
            return (min(max(c, columns.lowerBound), columns.upperBound), min(max(r, rows.lowerBound), rows.upperBound))
        }
        switch t {
        case "pair": guard let code = string("code", limit: 32), let name = string("name", limit: 64) else { return nil }; return .pair(code: code, name: name)
        case "hello":
            guard let phone = string("phone", limit: 64), let key = string("key", limit: 128) else { return nil }
            if o["unlock"] != nil, string("unlock", limit: 128) == nil { return nil }
            return .hello(phone: phone, key: key, unlock: string("unlock", limit: 128))
        case "watch": guard let id = string("id", limit: 64), let s = size() else { return nil }; return .watch(id: id, cols: s.0, rows: s.1)
        case "size": guard let s = size() else { return nil }; return .size(cols: s.0, rows: s.1)
        case "unwatch": return .unwatch
        case "keys": guard let text = string("text", limit: mostKeys) else { return nil }; return .keys(text)
        case "fit": return .fit
        case "scroll":
            guard let lines = number("lines"), lines != 0, let column = number("column"), let row = number("row") else { return nil }
            return .scroll(lines: min(max(lines, -rows.upperBound), rows.upperBound), column: min(max(column, 0), columns.upperBound - 1), row: min(max(row, 0), rows.upperBound - 1))
        case "seen": guard let id = string("id", limit: 64) else { return nil }; return .seen(id: id)
        case "open":
            if o["machine"] == nil { return .open(machine: nil) }
            guard let machine = string("machine", limit: 256) else { return nil }
            return .open(machine: machine)
        case "close": guard let id = string("id", limit: 64), let force = flag("force") else { return nil }; return .close(id: id, force: force)
        case "answer":
            guard let id = string("id", limit: 64), let question = o["question"] as? String, question.utf8.count <= 4096, let choice = number("choice"), choice >= 0 else { return nil }
            return .answer(id: id, question: question, choice: choice)
        case "paste": guard let text = string("text", limit: mostKeys) else { return nil }; return .paste(text)
        case "shown": guard let n = o["is"] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }; return .shown(n.boolValue)
        case "unlock":
            guard let credential = string("credential", limit: 1024), let a = bytes("authenticator"), let c = bytes("client"), let s = bytes("signature") else { return nil }
            return .unlock(credential: credential, authenticator: a, client: c, signature: s)
        case "passkey":
            guard let credential = string("credential", limit: 1024), let key = bytes("publicKey"), let a = bytes("authenticator"), let c = bytes("client") else { return nil }
            return .passkey(credential: credential, publicKey: key, authenticator: a, client: c)
        case "noPasskey": return .noPasskey
        case "push":
            // Only ever to Apple, never to anything else a page could name.
            guard let endpoint = string("endpoint", limit: 2048), let url = URL(string: endpoint), url.scheme == "https", url.user == nil, url.port == nil,
                  let host = url.host?.lowercased(), host == "push.apple.com" || host.hasSuffix(".push.apple.com"),
                  let key = string("p256dh", limit: 256), let auth = string("auth", limit: 256) else { return nil }
            return .push(WebPush.Subscription(endpoint: endpoint, p256dh: key, auth: auth))
        default: return nil
        }
    }
}

/// Everything the phone's list shows. Sent whole whenever something in it changes.
public struct PhoneState: Equatable, Sendable, Encodable {
    /// As the marks in the Mac's list.
    public enum Mark: String, Sendable, Encodable { case resting, ready, running, working, waiting, done, failed, away, ended }

    public struct Question: Equatable, Sendable, Encodable {
        public var text: String, detail: String?
        /// The plain answers, the ones the Mac's top line offers too.
        public var answers: [String]
        public init(text: String, detail: String?, answers: [String]) { self.text = text; self.detail = detail; self.answers = answers }
    }

    public struct Item: Equatable, Sendable, Encodable {
        public var id, name, sentence: String
        public var mark: Mark
        /// "This Mac", the name of a machine, or "Databases".
        public var group: String
        /// Red on the Mac: prod.
        public var isCareful: Bool
        public var isUnseen: Bool
        public var question: Question?
        public init(id: String, name: String, sentence: String, mark: Mark, group: String, isCareful: Bool, isUnseen: Bool, question: Question?) {
            self.id = id; self.name = name; self.sentence = sentence; self.mark = mark; self.group = group; self.isCareful = isCareful; self.isUnseen = isUnseen; self.question = question
        }
    }

    /// The Mac's colours, so the phone looks the same.
    public struct Colors: Equatable, Sendable, Encodable {
        public var isDark: Bool
        public var terminal, sidebar, raised, hairline, text, muted, attention, onAttention, working, done, error, selection, cursor: String
        public var ansi: [String]
        public init(_ t: Theme) {
            isDark = t.isDark
            terminal = t.terminal.hex; sidebar = t.sidebar.hex; raised = t.raised.hex; hairline = t.hairline.hex; text = t.text.hex; muted = t.muted.hex
            attention = t.attention.hex; onAttention = t.onAttention.hex; working = t.working.hex; done = t.done.hex; error = t.error.hex
            selection = t.selection.hex; cursor = t.cursor.hex; ansi = t.ansi.map(\.hex)
        }
    }

    public var items: [Item]
    /// Machines from the SSH settings, for a new terminal there.
    public var machines: [String]
    /// What is in front on the Mac.
    public var front: String?
    public var theme: Colors
    /// The Mac doesn't go to sleep by itself right now.
    public var staysAwake: Bool
    public init(items: [Item], machines: [String], front: String?, theme: Colors, staysAwake: Bool) {
        self.items = items; self.machines = machines; self.front = front; self.theme = theme; self.staysAwake = staysAwake
    }
}

/// What the Mac says to a phone.
public enum ToPhone: Equatable, Sendable {
    /// `off`: phone access was turned off on the Mac. The phone stays paired.
    public enum Bye: String, Sendable, Encodable { case sleep, quit, removed, off }
    /// After pairing: what the phone shows from now on, to be known, and the challenge for making a passkey.
    case welcome(phone: String, key: String, challenge: String)
    /// Face ID first, with this passkey, over this challenge.
    case locked(challenge: String, credential: String)
    /// In. `token` lets the phone back in without Face ID for a few minutes, `pushKey` is what notifications are signed with.
    case unlocked(token: String, pushKey: String)
    /// The terminal opened from the phone.
    case opened(id: String)
    case state(PhoneState)
    /// What follows in pieces of screen with this number belongs to this terminal. `isPhoneSize`: false while the Mac has taken its size back.
    case watching(id: String, number: Int, cols: Int, rows: Int, isPhoneSize: Bool)
    /// Closing would stop something. The phone asks, and says so with `force`.
    case closeAsks(id: String, why: String)
    /// Plain words about something that didn't work.
    case refused(String)
    /// The connection ends on purpose.
    case bye(Bye)
    /// Nothing new, but the Mac is still there.
    case tick

    public var text: String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data: Data? = switch self {
        case .welcome(let phone, let key, let challenge): try? encoder.encode(["t": "welcome", "phone": phone, "key": key, "challenge": challenge])
        case .locked(let challenge, let credential): try? encoder.encode(["t": "locked", "challenge": challenge, "credential": credential])
        case .unlocked(let token, let pushKey): try? encoder.encode(["t": "unlocked", "token": token, "pushKey": pushKey])
        case .opened(let id): try? encoder.encode(["t": "opened", "id": id])
        case .state(let state): try? encoder.encode(Tagged(t: "state", body: state))
        case .watching(let id, let number, let cols, let rows, let isPhoneSize): try? encoder.encode(Watching(id: id, number: number, cols: cols, rows: rows, isPhoneSize: isPhoneSize))
        case .closeAsks(let id, let why): try? encoder.encode(["t": "closeAsks", "id": id, "why": why])
        case .refused(let words): try? encoder.encode(["t": "refused", "words": words])
        case .bye(let why): try? encoder.encode(["t": "bye", "why": why.rawValue])
        case .tick: try? encoder.encode(["t": "tick"])
        }
        return data.map { String(decoding: $0, as: UTF8.self) } ?? #"{"t":"refused","words":"Something went wrong on the Mac."}"#
    }

    private struct Watching: Encodable { var t = "watching", id: String, number: Int, cols: Int, rows: Int, isPhoneSize: Bool }
    /// The body's own fields, with the kind beside them.
    private struct Tagged<Body: Encodable>: Encodable {
        let t: String, body: Body
        func encode(to encoder: any Encoder) throws {
            try body.encode(to: encoder)
            var c = encoder.container(keyedBy: Key.self); try c.encode(t, forKey: .t)
        }
        enum Key: String, CodingKey { case t }
    }
}

/// A piece of a terminal's screen: the number of the `watching` it belongs to, then the bytes.
public enum PhoneFrame {
    public static func encode(number: UInt32, _ bytes: [UInt8]) -> [UInt8] {
        [UInt8(number >> 24), UInt8(number >> 16 & 0xff), UInt8(number >> 8 & 0xff), UInt8(number & 0xff)] + bytes
    }
}
