import AppKit
import LingerCore
import UserNotifications

/// Reaches you when Linger isn't in front: a dot in the menu bar, the Dock, and notifications if you allow them.
@MainActor final class Alerts: NSObject, UNUserNotificationCenterDelegate {
    private unowned let model: Model
    private(set) var item: NSStatusItem?
    private var told: [String: Question] = [:], toldDone: [String: Date] = [:]
    /// Which question each notification is about, and since when it has been there.
    private var posted: [String: (question: Question, tag: String, at: Date)] = [:]
    private var waiting: [TerminalRecord] = []
    /// Notifications need a real app around them, which the tests don't have.
    private let center: UNUserNotificationCenter? = Bundle.main.bundleIdentifier == nil ? nil : .current()
    private(set) var isAllowed: Bool?

    init(model: Model) {
        self.model = model
        super.init()
        center?.delegate = self
        refreshPermission()
    }

    func refreshPermission(then: @escaping () -> Void = {}) {
        center?.getNotificationSettings { [weak self] s in
            let allowed: Bool? = switch s.authorizationStatus { case .authorized, .provisional: true; case .denied: false; default: nil }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.isAllowed = allowed; then() } }
        }
    }

    /// Shows the Mac's own question. Only after a click on something that says so.
    func ask(then: @escaping () -> Void) { center?.requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshPermission(then: then) } } } }

    /// Called after every change.
    func look(_ w: Workspace, waiting: [TerminalRecord]) {
        self.waiting = waiting
        showItem(waiting.count)
        // The quick terminal can be in front while another app is the active one.
        let inFront = model.isQuickInFront() ? w.quick?.id : nil
        func isAway(_ t: TerminalRecord) -> Bool { !NSApp.isActive && t.id != inFront }
        for (id, question) in told where w[id]?.activity.question.map({ $0.isSame(as: question) }) != true { told[id] = nil; withdraw(id) }
        for t in waiting {
            guard let q = t.activity.question, told[t.id].map({ !$0.isSame(as: q) }) ?? true else { continue }
            // The choices arrive a moment after the question. Wait for them, so that the buttons are right.
            if q.options.isEmpty, Date().timeIntervalSince(t.since) < 2.5 { DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in self?.model.refreshLine() }; continue }
            told[t.id] = q
            if isAway(t) { NSApp.requestUserAttention(.informationalRequest); if model.settings.notifies { notify(t, q) } }
        }
        for t in w.terminals + [w.quick].compactMap(\.self) where t.activity.isNews && t.isUnseen && toldDone[t.id] != t.since {
            toldDone[t.id] = t.since
            guard isAway(t), model.settings.notifies, Date().timeIntervalSince(t.since) < 5 else { continue }
            let news = t.news(name: model.name(t))
            post(id: t.id, title: news.who, body: news.what.prefix(1).uppercased() + news.what.dropFirst(), category: nil, about: nil)
        }
    }

    // MARK: Menu bar

    private func showItem(_ count: Int) {
        guard count > 0, model.settings.showsInMenuBar else { if let item { NSStatusBar.system.removeStatusItem(item); self.item = nil }; return }
        let item = self.item ?? {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let menu = NSMenu(); menu.delegate = self; i.menu = menu
            self.item = i
            return i
        }()
        let dot = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { _ in NSColor(srgbRed: 0.95, green: 0.70, blue: 0.25, alpha: 1).setFill(); NSBezierPath(ovalIn: NSRect(x: 1.5, y: 1.5, width: 9, height: 9)).fill(); return true }
        item.button?.image = dot; item.button?.imagePosition = .imageLeading
        item.button?.title = count > 1 ? " \(count)" : ""
        item.button?.setAccessibilityLabel("\(count) waiting in Linger")
    }

    // MARK: Notifications

    private func notify(_ t: TerminalRecord, _ q: Question) {
        let quick = Array(q.quick.prefix(3)), category = "q-" + quick.map(\.label).joined(separator: "|")
        if !quick.isEmpty {
            let actions = quick.enumerated().map { UNNotificationAction(identifier: "answer-\($0)", title: String($1.label.prefix(40))) }
            center?.getNotificationCategories { [center] old in center?.setNotificationCategories(old.union([UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: [])])) }
        }
        post(id: t.id, title: model.name(t), body: q.phrase.prefix(1).uppercased() + q.phrase.dropFirst(), category: quick.isEmpty ? nil : category, about: q)
    }

    private func post(id: String, title: String, body: String, category: String?, about question: Question?) {
        guard isAllowed == true else { return }
        let content = UNMutableNotificationContent()
        if let question { let tag = UUID().uuidString; posted[id] = (question, tag, Date()); content.userInfo = ["question": tag] } else { posted[id] = nil }
        content.title = title; content.body = body; content.sound = .default; content.threadIdentifier = id
        if let category { content.categoryIdentifier = category }
        center?.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    private func withdraw(_ id: String) { center?.removeDeliveredNotifications(withIdentifiers: [id]) }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier, action = response.actionIdentifier, tag = response.notification.request.content.userInfo["question"] as? String
        await MainActor.run {
            // The answer counts only for the question it stood next to, and only when there was time to read it.
            if action.hasPrefix("answer-"), let i = Int(action.dropFirst(7)), let p = posted[id], p.tag == tag, Date().timeIntervalSince(p.at) > 0.6, model.workspace[id]?.activity.question?.isSame(as: p.question) == true, p.question.quick.indices.contains(i) { model.answer(p.question.quick[i], to: p.question, in: id) }
            else if action != UNNotificationDismissActionIdentifier { model.comeForward(to: id) }
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [] }
}

extension Alerts: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for t in waiting {
            let i = NSMenuItem(title: "\(model.name(t)) \(t.activity.question?.phrase ?? "")".prefix(90).description, action: #selector(open(_:)), keyEquivalent: ""); i.target = self; i.representedObject = t.id
            menu.addItem(i)
        }
    }
    @objc private func open(_ item: NSMenuItem) { model.comeForward(to: item.representedObject as? String) }
}
