#if DEBUG
import AppKit
import LingerCore
import SwiftTerm

/// Lets the tests drive a test copy of the app. The installed app is built without it.
@MainActor final class Control {
    private unowned let app: AppDelegate
    private var model: Model { app.model }
    private var links: [String] = [], held: HeldThing?

    init(_ path: String, app: AppDelegate) {
        self.app = app
        app.model.openLink = { [weak self] in self?.links.append($0.absoluteString) }
        unlink(path)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutablePointer(to: &address.sun_path) { $0.withMemoryRebound(to: CChar.self, capacity: 104) { strlcpy($0, path, 104) } }
        let ok = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0, listen(listener, 8) == 0 else { NSLog("control: can't open \(path)"); return }
        chmod(path, 0o600)
        let respond: @MainActor @Sendable (Data) -> Data = { [weak self] in self?.answer($0) ?? Data() }
        Thread.detachNewThread {
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { continue }
                var all = Data(), buffer = [UInt8](repeating: 0, count: 65536)
                while true { let n = read(client, &buffer, buffer.count); if n <= 0 { break }; all.append(contentsOf: buffer[0..<n]); if buffer[n - 1] == 10 { break } }
                let request = all, answer = DispatchQueue.main.sync { MainActor.assumeIsolated { respond(request) } }
                answer.withUnsafeBytes { _ = write(client, $0.baseAddress, $0.count) }
                shutdown(client, SHUT_RDWR); close(client)
            }
        }
    }

    private func answer(_ data: Data) -> Data {
        let request = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        func text(_ key: String) -> String { request[key] as? String ?? "" }
        let id = request["id"] as? String ?? model.workspace.selected ?? ""
        var reply: [String: Any] = [:]
        switch text("do") {
        case "type": model.controllers[id]?.wasUsed = true; model.controllers[id]?.view.send(txt: text("text"))
        case "select": model.select(id)
        case "new": reply["id"] = model.open(.mac, folder: request["folder"] as? String, name: request["name"] as? String, beside: request["beside"] as? Bool ?? false)
        case "close": model.close(id)
        case "machine": model.openMachine(text("name"))
        case "question": model.toggleQuestion()
        case "panel": model.panel = ["palette": .palette, "composer": .composer, "overview": .overview, "welcome": .welcome][text("name")]
        case "seen": if model.panel != .seen { model.showSeen() }; model.memory.query = text("text"); if let n = request["chosen"] as? Int { model.memory.chosen = n }
        case "drop", "paste":
            let board = NSPasteboard(name: NSPasteboard.Name("linger-test")); board.clearContents()
            if let paths = request["paths"] as? [String] { board.writeObjects(paths.map { NSURL(fileURLWithPath: $0) }) }
            if let picture = request["picture"] as? String { let i = NSPasteboardItem(); i.setData(NSImage(contentsOfFile: picture)!.tiffRepresentation!, forType: .tiff); board.writeObjects([i]) }
            if let words = request["words"] as? String { board.setString(words, forType: .string) }
            reply["welcome"] = model.controllers[id]?.welcomes(board) ?? "no"
            if text("do") == "paste" { reply["special"] = model.controllers[id]?.paste(from: board) } else if request["only"] == nil, let i = Incoming(board) { model.controllers[id]?.take(i) }
        case "hold":
            let board = NSPasteboard(name: NSPasteboard.Name("linger-test"))
            held = request["away"] == nil ? HeldThing(board) : nil
            if let held { reply["allowed"] = model.controllers[id]?.view.draggingEntered(held) == .copy } else { model.controllers[id]?.view.draggingExited(nil) }
        case "letGo": if let held { reply["taken"] = model.controllers[id]?.view.performDragOperation(held) }; held = nil
        case "link": reply["taken"] = model.controllers[id]?.open(TerminalLinkRequest(link: text("text"), params: [:], isExplicit: false))
        case "links": reply["links"] = links
        case "beside": model.go(beside: request["step"] as? Int ?? 1)
        case "selectAll": model.controllers[id]?.view.selectAll(nil)
        case "mark": reply["marked"] = model.controllers[id]?.mark(text("text")) ?? false
        case "settingsEnd":
            func scroller(_ v: NSView) -> NSScrollView? { (v as? NSScrollView) ?? v.subviews.lazy.compactMap(scroller).first }
            if let w = NSApp.windows.first(where: { $0.title == "Settings" }), let c = w.contentView, let s = scroller(c), let d = s.documentView { d.scroll(NSPoint(x: 0, y: d.isFlipped ? d.frame.height : 0)); reply["height"] = d.frame.height }
        case "quickLife": QuickTerminal.lifetime = request["seconds"] as? Double ?? 600
        case "scroll": if let v = model.controllers[id]?.view { v.scrollUp(lines: request["lines"] as? Int ?? 0); reply["atBottom"] = v.isAtBottom }
        case "size": app.main.window.setContentSize(NSSize(width: request["w"] as? Double ?? 1180, height: request["h"] as? Double ?? 740))
        case "bar":
            let w = app.main.window, b = w.standardWindowButton(.closeButton)
            reply["bar"] = "insets \(w.contentView!.safeAreaInsets.top) layout \(w.contentLayoutRect) window \(w.frame) buttons in \(b?.window.map { "\(type(of: $0)) \($0.frame) alpha \($0.alphaValue) visible \($0.isVisible) opaque \($0.isOpaque)" } ?? "none") holder \(b?.superview?.superview.map { "\(type(of: $0)) \($0.frame) hidden \($0.isHidden) alpha \($0.alphaValue)" } ?? "none")"
        case "dot":
            let b = model.alerts?.item?.button
            reply["dot"] = b.map { "\($0.window?.windowNumber ?? -1) \($0.window?.frame ?? .zero) title '\($0.title)' visible \(model.alerts?.item?.isVisible ?? false)" } ?? "none"
            if let menu = model.alerts?.item?.menu { model.alerts?.menuNeedsUpdate(menu); reply["menu"] = menu.items.map(\.title) }
        case "isSeeking": reply["seeking"] = model.memory.isSearching; reply["chatSeeking"] = model.chats.isSearching
        case "seenRows": reply["rows"] = model.memory.groups.flatMap { g in g.rows.map { "\(g.title): \($0.title) | \($0.line) | \(model.memory.verb($0))" } }
        case "query": model.query = text("text")
        case "chats": if let q = request["text"] as? String { model.chats.query = q }; reply["chats"] = model.chats.found.map { "\($0.id.prefix(8)) | \($0.title) | \($0.detail(home: model.home, now: Date()))" }; reply["said"] = model.chats.said.map { "\($0.id.prefix(8)) | \($0.chat.title) | \($0.text)" }
        case "databases": reply["databases"] = model.databases.all.map { "\($0.name) | \($0.detail) | careful \($0.isCareful)" }; reply["problems"] = model.databases.file.problems.map { "\($0.line): \($0.text)" }
        case "connect": if let d = model.databases[text("name")] { model.databases.open(d, beside: request["beside"] as? Bool ?? false, another: request["another"] as? Bool ?? false) } else { reply["error"] = "no such database" }
        case "button": if let sheet = app.main.window.attachedSheet, let b = Self.buttons(sheet.contentView).first(where: { $0.title == text("name") }) { b.performClick(nil) } else { reply["error"] = "no such button" }
        case "later": if case .needsYou(let t, _, _, _) = model.line { model.later(t.id) }
        case "allow": model.databases.allowChanges(id, request["on"] as? Bool ?? true)
        case "continue": if let c = model.chats.all.first(where: { $0.id.hasPrefix(text("text")) }) { model.chats.open(c) } else { reply["error"] = "no such chat" }
        case "lineup": model.lineUp(text("text"), in: id)
        case "compose": model.compose(for: id)
        case "quick": app.quick.toggle()
        case "settings": app.showSettings(); reply["settings"] = NSApp.windows.first { $0.title == "Settings" }?.windowNumber
        case "welcomed": model.settings.isWelcomed = true; model.putAway()
        case "tab": model.tab = Model.Tab(rawValue: text("name")) ?? .terminals
        case "choose": model.choose(request["number"] as? Int ?? 0)
        case "write": if model.writing != nil { model.send(text("text")) } else { reply["error"] = "not writing" }
        case "refuse": if let n = model.notices[id] { model.refuse(n, in: id) }
        case "rename": model.rename(id, to: text("name"))
        case "theme": model.settings.theme = text("name")
        case "key": press(text("key"))
        case "answer": if let q = model.workspace[id]?.activity.question, let a = q.options.first(where: { $0.label == text("label") }) { model.answer(a, to: q, in: id) } else { reply["error"] = "no such answer" }
        case "notice": if let n = model.notices[id] { model.act(on: n, in: id) }
        case "quit": DispatchQueue.main.async { NSApp.terminate(nil) }
        case "state": break
        default: reply["error"] = "unknown"
        }
        reply["selected"] = model.workspace.selected; reply["panes"] = model.panes; reply["tab"] = model.tab.rawValue; reply["panel"] = model.panel.map { "\($0)" } ?? ""
        reply["window"] = app.main.window.windowNumber
        reply["focus"] = (app.main.window.firstResponder as? EngineView)?.controller?.id ?? app.main.window.firstResponder.map { String(describing: type(of: $0)) } ?? "nobody"
        reply["line"] = line; reply["suggestions"] = model.suggestions.description
        reply["quick"] = model.workspace.quick.map { describe($0) } ?? [:]; reply["quickWindow"] = app.quick?.panel.windowNumber ?? 0; reply["quickVisible"] = app.quick?.panel.isVisible ?? false
        if model.panel == .palette { reply["found"] = model.found.map { "\($0.title) | \($0.detail) | \($0.verb)\($0.keys)" }; reply["chosen"] = model.chosen }
        reply["terminals"] = model.workspace.inOrder.map(describe)
        if request["screen"] != nil || text("do") == "state" { reply["screen"] = model.controllers[id]?.view.rows.joined(separator: "\n") ?? "" }
        return ((try? JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys])) ?? Data()) + Data([10])
    }

    private var line: String {
        switch model.line {
        case .calm: "calm"
        case .needsYou(let t, let q, _, let n): "needs \(t.id) \(n) \(q.phrase)"
        case .finished(let t): "finished \(t.id)"
        }
    }

    private func describe(_ t: TerminalRecord) -> [String: Any] {
        var d: [String: Any] = ["id": t.id, "place": t.place.title, "folder": t.folder ?? "", "branch": t.branch ?? "", "chat": t.chat ?? "", "unseen": t.isUnseen]
        d["name"] = model.name(t); d["sentence"] = model.sentence(t)
        d["linedUp"] = t.linedUp.map { ($0.isForClaude ? "Claude: " : "shell: ") + $0.text }; d["waits"] = model.controllers[t.id].map { "\($0.whenReady) atPrompt \($0.isAtPrompt) fresh \($0.isFresh)" } ?? ""
        d["away"] = model.away.contains(t.id); d["connection"] = model.controllers[t.id]?.connection.map { "\($0.state)" } ?? ""
        d["activity"] = String("\(t.activity)".prefix(80)); d["notice"] = model.notices[t.id]?.text ?? ""
        if let view = model.controllers[t.id]?.view {
            d["size"] = "\(view.terminalDimensions.cols)x\(view.terminalDimensions.rows)"
            d["typed"] = view.promptInput()?.text ?? NSNull()
        }
        return d
    }

    /// Presses a key such as "cmd+shift+t" or "escape" inside this app only.
    private static func buttons(_ v: NSView?) -> [NSButton] { (v?.subviews ?? []).flatMap { ($0 as? NSButton).map { [$0] } ?? buttons($0) } }

    private func press(_ description: String) {
        var parts = description.split(separator: "+").map(String.init)
        let name = parts.popLast() ?? ""
        var flags: NSEvent.ModifierFlags = []
        for p in parts { switch p { case "cmd": flags.insert(.command); case "shift": flags.insert(.shift); case "ctrl": flags.insert(.control); case "opt": flags.insert(.option); default: break } }
        let special: [String: UInt16] = ["return": 36, "tab": 48, "escape": 53, "delete": 51, "space": 49, "left": 123, "right": 124, "down": 125, "up": 126]
        let letters = Array("asdfhgzxcv\u{0}bqweryt123465=97-80]ou[ip\u{0}lj'k;\\,/nm.")
        let code = special[name] ?? UInt16(letters.firstIndex(of: name.first ?? "a") ?? 0)
        if code >= 123 { flags.insert([.function, .numericPad]) }
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            // Made the way the keyboard does it, because the menu looks at more than the letter.
            guard let key = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: kind == .keyDown) else { continue }
            key.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
            guard let e = NSEvent(cgEvent: key) else { continue }
            if kind == .keyDown, flags.contains(.command) || flags.contains(.control), NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return }
            (app.quick.panel.isKeyWindow ? app.quick.panel : app.main.window.attachedSheet ?? app.main.window).sendEvent(e)
        }
    }
}

/// Something that is being dragged.
@MainActor private final class HeldThing: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(_ board: NSPasteboard) { draggingPasteboard = board; super.init() }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
#endif
