import AppKit
import CryptoKit
import LingerCore
import SwiftTerm

/// What is kept about phones: who may come in, their Face ID passkeys, where their notifications go, and the Mac's key for those.
struct PhoneBook: Codable, Sendable {
    var phones = PairedPhones()
    var passkeys: [String: Passkey] = [:]
    /// Phones that go without Face ID, because their owner said so.
    var withoutFaceID: Set<String> = []
    var subscriptions: [String: WebPush.Subscription] = [:]
    /// What notifications are signed with.
    var pushKey: Data?
}

/// Lets paired phones see and use what runs here, the same as on the Mac and at the same time.
@MainActor final class PhoneHub {
    unowned let model: Model
    private let file: JSONFile<PhoneBook>
    private(set) var book: PhoneBook
    private(set) var server: PhoneServer?
    /// Shown on the Mac, while it is good.
    private(set) var code: PairingCode?
    /// Counts changes, for the phone page on the Mac to follow.
    let changes = Changes()
    func onChange() { changes.count &+= 1 }
    let awake = StayAwake()
    let tailscale: Tailscale
    private let files: URL
    /// How long Face ID on the phone lasts after the app was last used.
    static var unlockLasts: TimeInterval = 300
    /// The terminal on the phone shows this much of what came before.
    static let scrollback = 1000
    /// Tests listen on any free port, and leave Tailscale alone.
    static var port = PhoneServer.port, usesTailscale = true
    /// The Mac's name for the phone, when it isn't Tailscale's: in tests.
    static var name: String?
    /// The phone app's own files, when they aren't in the app.
    static var files: URL?
    /// Where it listens, once it does.
    private(set) var port: UInt16?

    private final class Visitor {
        let link: PhoneLink
        var phone: String?
        var isIn = false, isNew = false, isShown = true
        /// When the app on the phone went out of sight.
        var hiddenSince: Date?
        var challenge: String?
        var watching: String?, number: UInt32 = 0
        var cols = 0, rows = 0
        /// The size of the last copy it got.
        var size: TerminalDimensions?
        var sent: PhoneState?
        init(_ link: PhoneLink) { self.link = link }
    }
    private var visitors: [Int: Visitor] = [:]
    /// The terminals shown on a phone, and to whom their output goes.
    private var fanouts: [String: Fanout] = [:]
    /// Whose size a terminal has borrowed.
    private var pinnedFor: [String: Int] = [:]
    private var nextNumber: UInt32 = 0
    /// Face ID was used a moment ago, by phone: what the phone shows to come back, hashed, and when it was last there.
    private var unlocked: [String: (hash: String, last: Date)] = [:]
    private var pushed: [String: Question] = [:], pushedNews: [String: Date] = [:]
    private var isSending = false, looksLater = false
    /// Terminals whose size changed on the Mac, for a fresh copy once it has settled.
    private var resized: Set<String> = []
    private var timer: Timer?

    init(model: Model, folders: Folders, files: URL) {
        self.model = model; self.files = files
        file = JSONFile(folders.support.appendingPathComponent("phones.json"), empty: PhoneBook())
        book = file.load()
        tailscale = Tailscale(folder: folders.support.appendingPathComponent("Tailscale"))
        tailscale.onChange = { [weak self] in self?.tailscaleChanged() }
        awake.onChange = { [weak self] in self?.changed(); self?.onChange() }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.goodbye(.sleep) } }
    }

    var isOn: Bool { model.settings.usesPhone }
    var phones: [PairedPhone] { book.phones.phones }
    func isConnected(_ phone: String) -> Bool { visitors.values.contains { $0.isIn && $0.phone == phone } }
    /// The app is open on that phone right now, and in.
    private func isInSight(_ phone: String) -> Bool { visitors.values.contains { $0.isIn && $0.isShown && $0.phone == phone } }
    func hasFaceID(_ phone: String) -> Bool { book.passkeys[phone] != nil }
    /// The address the phone opens, once Tailscale has said it.
    var address: String? { tailscale.name.map { "https://\($0)/" } }

    // MARK: On and off

    func start() {
        guard isOn else { return }
        awake.start()
        if Self.usesTailscale { tailscale.start() }
        if server == nil { listen() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        update()
    }

    func turn(on: Bool) {
        model.settings.usesPhone = on
        // Turned off, phones stay paired: they say so, and come back in once it is on again.
        if on { start() } else { stop(.off) }
        onChange()
    }

    /// `why`: what the phones are told.
    func stop(_ why: ToPhone.Bye) {
        for v in visitors.values { leave(v); v.link.close(why) }
        visitors = [:]
        // The way in closes before the door: nobody else can stand in for Linger behind the phone's address.
        tailscale.isServing = false
        tailscale.stop()
        server?.stop(); server = nil; port = nil
        timer?.invalidate(); timer = nil
        awake.isWanted = false
        updateOnPhone()
    }

    /// Before the Mac sleeps or Linger quits: the phones say so instead of waiting for nothing.
    func goodbye(_ why: ToPhone.Bye) { for v in visitors.values where v.isIn { v.link.send(.bye(why)) } }

    private func listen() {
        // Only links that came through the server of now count. One from an earlier one is closed.
        let server = PhoneServer(files: files, onLink: { [weak self] link in
                                    guard let self, link.isFrom(self.server) else { link.close(); return }
                                    visitors[link.id] = Visitor(link) },
                                 onMessage: { [weak self] link, said in guard let self, link.isFrom(self.server) else { return }; heard(said, from: link) },
                                 onClose: { [weak self] link in self?.gone(link) })
        server.host = Self.name ?? tailscale.name
        self.server = server
        problem = nil
        Task { [weak self] in
            do {
                let port = try await server.start(port: Self.port)
                guard let self, self.server === server else { return }
                self.port = port
                // Only now does the phone's address lead here.
                tailscale.isServing = true
                onChange()
            } catch {
                guard let self, self.server === server else { return }
                self.server = nil; tailscale.isServing = false
                problem = "Another program uses the port Linger needs for your iPhone (\(PhoneServer.port))."; onChange()
            }
        }
    }

    /// In plain words, for the panel.
    private(set) var problem: String?

    private func tailscaleChanged() { server?.host = Self.name ?? tailscale.name; onChange() }

    // MARK: Pairing, on the Mac

    /// A new code, for the panel to show.
    func newCode() { code = PairingCode(now: Date()); onChange() }
    func forgetCode() { code = nil; onChange() }
    /// A code nobody used is renewed when it gets old. One that was used, or tried wrongly too often, waits for New Code on the Mac.
    func renewCode(now: Date) {
        if let c = code, !c.isSpent, now.timeIntervalSince(c.made) >= PairingCode.lifetime { code = PairingCode(now: now); onChange() }
    }

    func remove(_ phone: String) {
        for v in visitors.values where v.phone == phone { leave(v); v.link.close(.removed); visitors[v.link.id] = nil }
        book.phones.remove(phone); book.passkeys[phone] = nil; book.withoutFaceID.remove(phone); book.subscriptions[phone] = nil; unlocked[phone] = nil
        save(); update()
    }

    func rename(_ phone: String, to name: String) { book.phones.rename(phone, to: name); save(); onChange() }

    private func save() { try? file.save(book) }

    // MARK: What a phone says

    private func heard(_ said: FromPhone, from link: PhoneLink) {
        guard let v = visitors[link.id], v.link === link, !link.isOver else { return }
        // Face ID lasts a few minutes after the app was last in sight.
        if v.isIn, v.isShown, let phone = v.phone { unlocked[phone]?.last = Date() }
        switch said {
        case .pair(let typed, let name): pair(v, typed, name)
        case .hello(let phone, let key, let token): hello(v, phone, key, token)
        case .passkey(let credential, let key, let authenticator, let client):
            guard v.isNew, let phone = v.phone, let challenge = v.challenge else { return }
            do {
                book.passkeys[phone] = try Passkey.made(credential: credential, publicKey: key, authenticator: authenticator, client: client, challenge: challenge, origin: "https://" + link.host, place: link.host)
                book.withoutFaceID.remove(phone); save(); letIn(v)
            } catch { link.send(.refused("Face ID didn’t work out. Try again.")) }
        case .noPasskey:
            guard v.isNew, let phone = v.phone else { return }
            book.withoutFaceID.insert(phone); save(); letIn(v)
        case .unlock(let credential, let authenticator, let client, let signature):
            guard !v.isIn, let phone = v.phone, let challenge = v.challenge, let passkey = book.passkeys[phone], passkey.credential == credential else { return }
            do {
                try passkey.check(authenticator: authenticator, client: client, signature: signature, challenge: challenge, origin: "https://" + link.host, place: link.host)
                letIn(v)
            } catch { link.send(.refused("That wasn’t the Face ID this Mac knows. Try again.")) }
        default:
            guard v.isIn else {
                // Someone who hasn't even said which phone they are has nothing else to say.
                if v.phone == nil { link.close() }
                return
            }
            act(said, v)
        }
    }

    private func pair(_ v: Visitor, _ typed: String, _ name: String) {
        guard !v.isIn, v.phone == nil else { return }
        guard var c = code, c.isGood(now: Date()) else { v.link.send(.refused("There’s no code on your Mac right now. Open Linger’s iPhone page there to get one.")); return }
        let isRight = c.check(typed, now: Date()); code = c
        guard isRight else {
            v.link.send(.refused(c.isGood(now: Date()) ? "That code isn’t right. Check the code on your Mac." : "That code doesn’t work any more. Make a new one on your Mac."))
            onChange(); return
        }
        let clean = String(name.filter { !$0.isNewline }.prefix(40)).trimmingCharacters(in: .whitespaces)
        let (phone, key) = book.phones.add(name: clean.isEmpty ? "iPhone" : clean, now: Date())
        save()
        v.phone = phone.id; v.isNew = true; v.challenge = randomText(32)
        v.link.send(.welcome(phone: phone.id, key: key, challenge: v.challenge!))
        onChange()
    }

    private func hello(_ v: Visitor, _ phone: String, _ key: String, _ token: String?) {
        guard !v.isIn, v.phone == nil else { return }
        guard book.phones.phone(phone, key: key) != nil else { v.link.close(.removed); return }
        v.phone = phone
        book.phones.seen(phone, at: Date())
        if let token, let u = unlocked[phone], same(Array(Self.hash(token).utf8), Array(u.hash.utf8)), isInSight(phone) || Date().timeIntervalSince(u.last) < Self.unlockLasts {
            letIn(v, token: token)
        } else if let passkey = book.passkeys[phone] {
            v.challenge = randomText(32); v.link.send(.locked(challenge: v.challenge!, credential: passkey.credential))
        } else if book.withoutFaceID.contains(phone) {
            letIn(v)
        } else {
            // Paired, but the app was closed before Face ID was set up.
            v.isNew = true; v.challenge = randomText(32); v.link.send(.welcome(phone: phone, key: key, challenge: v.challenge!))
        }
    }

    private func letIn(_ v: Visitor, token: String? = nil) {
        guard let phone = v.phone else { return }
        v.isIn = true; v.isNew = false; v.challenge = nil
        let token = token ?? randomText(32)
        unlocked[phone] = (Self.hash(token), Date())
        book.phones.seen(phone, at: Date()); save()
        v.link.send(.unlocked(token: token, pushKey: pushKey().publicKey.x963Representation.base64URL))
        sendState(to: v)
        update()
    }

    private func act(_ said: FromPhone, _ v: Visitor) {
        switch said {
        case .watch(let id, let cols, let rows): v.cols = cols; v.rows = rows; watch(id, v)
        case .size(let cols, let rows):
            guard cols != v.cols || rows != v.rows else { return }
            v.cols = cols; v.rows = rows
            if let id = v.watching, pinnedFor[id] == v.link.id { pin(id, to: v) }
        case .unwatch: leave(v); updateOnPhone()
        case .fit: if let id = v.watching { pin(id, to: v) }
        case .scroll(let lines, let column, let row):
            // Not typing: the size stays where it is, and nothing is refused out loud.
            guard let id = v.watching, let c = model.controllers[id], c.takesKeys, !model.away.contains(id) else { return }
            c.view.scrollFromPhone(lines: lines, column: column, row: row)
        case .keys(let text), .paste(let text):
            guard let id = v.watching, let c = model.controllers[id] else { return }
            guard c.takesKeys, !model.away.contains(id) else { v.link.send(.refused("This terminal isn’t connected right now, so nothing was sent.")); return }
            // Whoever types gets the size, on the phone as on the Mac.
            if pinnedFor[id] != v.link.id { pin(id, to: v) }
            c.wasUsed = true
            if case .paste = said { c.view.pasteText(text) } else { c.view.send(txt: text) }
        case .seen(let id): model.lookedAt(id)
        case .open(let machine):
            let id: String
            if let machine {
                guard model.machineNames.contains(machine) || model.workspace.terminals.contains(where: { $0.place == .machine(machine) }) else { v.link.send(.refused("There’s no machine called \(machine) in your SSH settings.")); return }
                id = model.open(.machine(machine), sshArguments: model.workspace.terminals.first { $0.place == .machine(machine) }?.sshArguments ?? [], select: false)
            } else { id = model.open(.mac, select: false) }
            sendState(to: v)
            v.link.send(.opened(id: id))
        case .close(let id, let force):
            guard let t = model.record(id), !model.isQuick(id) else { return }
            if !force, let why = model.lostByClosing(t) { v.link.send(.closeAsks(id: id, why: why)); return }
            model.close(id)
        case .answer(let id, let text, let choice):
            guard let t = model.record(id), let q = t.activity.question, Self.words(of: q) == text, q.quick.indices.contains(choice) else {
                v.link.send(.refused("That question has changed in the meantime.")); sendState(to: v); return
            }
            if !model.answer(q.quick[choice], to: q, in: id) { v.link.send(.refused("That question has changed in the meantime.")) }
        case .push(let subscription): if let phone = v.phone { book.subscriptions[phone] = subscription; save() }
        case .shown(let isShown):
            if isShown, let since = v.hiddenSince, Date().timeIntervalSince(since) >= Self.unlockLasts, let phone = v.phone, let passkey = book.passkeys[phone] {
                // Away for long enough, even if the connection lasted: Face ID again, as when the app is opened.
                leave(v)
                v.isIn = false; v.isShown = true; v.hiddenSince = nil; v.sent = nil
                unlocked[phone] = nil
                v.challenge = randomText(32); v.link.send(.locked(challenge: v.challenge!, credential: passkey.credential))
                update(); return
            }
            v.hiddenSince = isShown ? nil : v.hiddenSince ?? Date()
            v.isShown = isShown; updateOnPhone()
        case .pair, .hello, .passkey, .noPasskey, .unlock: break
        }
    }

    private func gone(_ link: PhoneLink) {
        guard let v = visitors[link.id], v.link === link else { return }
        visitors[link.id] = nil
        leave(v)
        // Out of sight before it went: the time it went out of sight counts.
        if v.isIn, v.isShown, let phone = v.phone { unlocked[phone]?.last = Date() }
        update()
    }

    // MARK: Watching a terminal

    private func watch(_ id: String, _ v: Visitor) {
        guard let c = model.controllers[id], model.record(id) != nil, !model.isQuick(id) else { v.link.send(.refused("That terminal isn’t there any more.")); sendState(to: v); return }
        if v.watching != id { leave(v) }
        v.watching = id
        if fanouts[id] == nil {
            let fanout = Fanout(); fanouts[id] = fanout
            _ = c.view.mirror(scrollback: 0) { bytes in fanout.send(bytes) }
        }
        if Date().timeIntervalSince(c.usedOnMac) < Self.macInUse, pinnedFor[id] == nil { copy(id, for: v) } else { pin(id, to: v) }
        updateOnPhone()
    }

    /// The terminal takes this phone's size. Everyone watching it gets a fresh copy at the new size.
    private func pin(_ id: String, to v: Visitor) {
        guard let c = model.controllers[id], v.cols > 0, v.rows > 0 else { return }
        pinnedFor[id] = v.link.id
        let size = TerminalDimensions(cols: v.cols, rows: v.rows)
        if c.view.pinnedSize != size { c.view.pinnedSize = size }
        copyAgain(id)
    }

    /// Someone typed or clicked on the Mac: the terminal takes the Mac's size again.
    func macUsed(_ id: String) {
        guard pinnedFor[id] != nil, let c = model.controllers[id] else { return }
        pinnedFor[id] = nil
        c.view.pinnedSize = nil
        copyAgain(id)
    }

    private func copyAgain(_ id: String) {
        for v in visitors.values where v.watching == id { copy(id, for: v) }
    }

    /// A fresh copy for one phone, at the size the terminal has now.
    private func copy(_ id: String, for v: Visitor) {
        guard let c = model.controllers[id], let fanout = fanouts[id] else { return }
        let size = c.view.terminalDimensions
        nextNumber &+= 1
        let number = nextNumber, link = v.link, isPhoneSize = size.cols == v.cols && size.rows == v.rows
        v.number = number; v.size = size
        c.view.copy(scrollback: Self.scrollback) { replay in
            link.send(.watching(id: id, number: Int(number), cols: size.cols, rows: size.rows, isPhoneSize: isPhoneSize))
            link.sendScreen(number, replay)
            fanout.set(link, number)
        }
    }

    /// The terminal got another size on the Mac: a window was resized, split, or the text size changed. Phones that show it at the Mac's size get a fresh copy once it has settled.
    func sizeChanged(_ id: String) {
        guard fanouts[id] != nil, pinnedFor[id] == nil, !resized.contains(id) else { return }
        resized.insert(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            resized.remove(id)
            guard let c = model.controllers[id], pinnedFor[id] == nil else { return }
            let size = c.view.terminalDimensions
            for v in visitors.values where v.watching == id && v.size != size { copy(id, for: v) }
        }
    }

    /// Typing or clicking on the Mac this recently means someone is using it there: a phone that only looks doesn't take its size.
    static let macInUse: TimeInterval = 60

    private func leave(_ v: Visitor) {
        guard let id = v.watching else { return }
        v.watching = nil
        let fanout = fanouts[id]
        let isEmpty = fanout?.remove(v.link) ?? true
        let c = model.controllers[id]
        if isEmpty {
            fanouts[id] = nil
            _ = c?.view.mirror(scrollback: 0, tap: nil)
        }
        if pinnedFor[id] == v.link.id {
            pinnedFor[id] = nil
            if let other = visitors.values.first(where: { $0 !== v && $0.watching == id }) { pin(id, to: other) } else { c?.view.pinnedSize = nil }
        }
    }

    /// A terminal that was closed is gone for the phones that watched it.
    private func dropGone() {
        for (id, _) in fanouts where model.controllers[id] == nil {
            for v in visitors.values where v.watching == id { v.watching = nil }
            fanouts[id] = nil; pinnedFor[id] = nil
        }
    }

    private func updateOnPhone() {
        let now = Set(visitors.values.filter { $0.isIn && $0.isShown }.compactMap(\.watching))
        if model.onPhone != now { model.onPhone = now }
    }

    // MARK: The list

    /// After every change in the model.
    func changed() {
        guard isOn, !visitors.isEmpty || !book.subscriptions.isEmpty, !isSending else { return }
        isSending = true
        // Many changes at once go as one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            isSending = false
            dropGone()
            let state = state()
            for v in visitors.values where v.isIn && v.sent != state { v.sent = state; v.link.send(.state(state)) }
            lookForNews()
        }
    }

    private func sendState(to v: Visitor) { let s = state(); v.sent = s; v.link.send(.state(s)) }

    private func tick() {
        // Times like "for 5 minutes" go on by themselves. The phone hears something at least this often, so that it notices when the Mac is gone.
        changed()
        for v in visitors.values where v.isIn { v.link.send(.tick) }
        // A code only gets old by itself. One used up by wrong tries waits for someone at the Mac.
        renewCode(now: Date())
    }

    func state() -> PhoneState {
        var items: [PhoneState.Item] = []
        for group in model.workspace.groups {
            for t in group.terminals {
                let isAway = model.away.contains(t.id)
                items.append(PhoneState.Item(id: t.id, name: model.name(t), sentence: isAway ? "not connected" : model.sentence(t), mark: isAway ? .away : Self.mark(t.activity),
                                             group: group.place.title, isCareful: group.place.isCareful || model.databases.isCareful(t), isUnseen: t.isUnseen,
                                             question: t.activity.question.map { PhoneState.Question(text: Self.words(of: $0), detail: $0.detail, answers: $0.quick.map(\.label)) }))
            }
        }
        return PhoneState(items: items, machines: model.machineNames, front: model.front, theme: PhoneState.Colors(model.theme), staysAwake: awake.isOn)
    }

    static func words(of q: Question) -> String { q.text.isEmpty ? q.phrase.prefix(1).uppercased() + q.phrase.dropFirst() : q.text }

    static func mark(_ a: Activity) -> PhoneState.Mark {
        switch a {
        case .atPrompt: .resting
        case .chatReady: .ready
        case .running: .running
        case .working: .working
        case .needsYou: .waiting
        case .done: .done
        case .failed: .failed
        case .ended: .ended
        }
    }

    private func update() {
        awake.isWanted = isOn && !book.phones.phones.isEmpty
        updateOnPhone()
        onChange()
    }

    // MARK: Notifications

    private func pushKey() -> P256.Signing.PrivateKey {
        if let raw = book.pushKey, let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) { return key }
        let key = P256.Signing.PrivateKey(); book.pushKey = key.rawRepresentation; save()
        return key
    }

    /// Only for what happens while nobody is at the Mac, and only to phones that don't show Linger right now.
    private func lookForNews() {
        guard !book.subscriptions.isEmpty else { return }
        let isAway = Self.macIdle() >= 60
        var later = false
        for t in model.workspace.terminals {
            if let q = t.activity.question {
                if pushed[t.id].map({ $0.isSame(as: q) }) == true { continue }
                // The choices arrive a moment after the question.
                if q.options.isEmpty, Date().timeIntervalSince(t.since) < 2.5 { later = true; continue }
                guard isAway else { later = true; continue }
                pushed[t.id] = q
                notify(title: model.name(t), body: q.phrase.prefix(1).uppercased() + q.phrase.dropFirst(), about: t.id)
            } else { pushed[t.id] = nil }
            if t.activity.isNews, t.isUnseen, pushedNews[t.id] != t.since, Date().timeIntervalSince(t.since) < 600 {
                guard isAway else { later = true; continue }
                pushedNews[t.id] = t.since
                let news = t.news(name: model.name(t))
                notify(title: news.who, body: news.what.prefix(1).uppercased() + news.what.dropFirst(), about: t.id)
            }
        }
        // One look later, however often the list changed meanwhile.
        if later, !looksLater {
            looksLater = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.looksLater = false; self?.lookForNews() }
        }
    }

    private func notify(title: String, body: String, about id: String) {
        let looking = Set(visitors.values.filter { $0.isIn && $0.isShown }.compactMap(\.phone))
        let key = pushKey()
        guard let message = try? JSONSerialization.data(withJSONObject: ["title": title, "body": body, "id": id]) else { return }
        for (phone, subscription) in book.subscriptions where !looking.contains(phone) {
            Task { [weak self] in
                let gone = await Pusher.send(message, to: subscription, key: key, topic: id)
                if gone { self?.book.subscriptions[phone] = nil; self?.save() }
            }
        }
    }

    /// Seconds since the last key press or mouse move on the Mac.
    static func macIdle() -> Double { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) }

    static func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
}

@Observable final class Changes { var count = 0 }

/// To all phones that watch one terminal, each with the number of the copy it has. Called under the terminal's lock.
final class Fanout: @unchecked Sendable {
    private let lock = NSLock()
    private var to: [(link: PhoneLink, number: UInt32)] = []
    func set(_ link: PhoneLink, _ number: UInt32) { lock.withLock { to.removeAll { $0.link === link }; to.append((link, number)) } }
    /// True when nobody is left.
    func remove(_ link: PhoneLink) -> Bool { lock.withLock { to.removeAll { $0.link === link }; return to.isEmpty } }
    func send(_ bytes: [UInt8]) { for t in lock.withLock({ to }) { t.link.sendScreen(t.number, bytes) } }
}

/// Hands notifications to Apple's push service.
enum Pusher {
    /// Says who sends them. Apple wants something here, and nothing about you needs to be in it.
    static let contact = "mailto:linger@example.com"

    /// True when the phone doesn't want them any more.
    static func send(_ message: Data, to s: WebPush.Subscription, key: P256.Signing.PrivateKey, topic: String) async -> Bool {
        guard let url = URL(string: s.endpoint), let body = try? WebPush.seal(message, for: s) else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue(WebPush.authorization(for: s.endpoint, key: key, contact: contact), forHTTPHeaderField: "Authorization")
        request.setValue("aes128gcm", forHTTPHeaderField: "Content-Encoding")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("3600", forHTTPHeaderField: "TTL")
        request.setValue("high", forHTTPHeaderField: "Urgency")
        // A newer one about the same terminal takes the place of the older.
        request.setValue(String(Data(SHA256.hash(data: Data(topic.utf8))).base64URL.prefix(32)), forHTTPHeaderField: "Topic")
        guard let (_, response) = try? await URLSession.shared.data(for: request), let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return status == 404 || status == 410
    }
}
