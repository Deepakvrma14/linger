import AppKit
import LingerCore
@testable import SwiftTerm
import Testing
import Vision
@testable import Linger

/// All text fields of an app share one editor, so only one window at a time can be typed into. The tests with windows take turns.
@Suite(.serialized) enum Windows {}

/// The whole app without showing anything: a window that never comes on screen, real shells in the real keeper, and stand-ins for Claude and for a machine.
@MainActor final class Rig {
    let home: TestHome, model: Model, main: MainWindowController, keeper: Keeper
    private(set) static var beeps = 0
    /// In the app there is one model, and it lives as long as the app does.
    private static var alive: [Model] = []

    private static let app: NSApplication = {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        beep = { beeps += 1 }
        EngineView.findPasteboard = NSPasteboard(name: .init("linger-test-find")); EngineView.clipboard = NSPasteboard(name: .init("linger-test-copy"))
        return app
    }()

    /// `workspace`: what was saved when the app ended last time.
    init(_ workspace: Workspace? = nil, _ files: [String: String] = [:], ssh: String? = nil, change: (inout Preferences) -> Void = { _ in }) {
        _ = Self.app
        home = TestHome([".zshrc": "PS1='> '", "bin/claude": Self.claude, "bin/ssh": Self.ssh, "work/x": "", "far/.bash_profile": "PS1='far> '", "far/work/x": ""].merging(files) { $1 })
        let folders = Folders(home: home.url); keeper = Keeper.forTests(home)
        for f in ["dot/ssh", "support", "config"] { try! FileManager.default.createDirectory(at: home.url.appendingPathComponent(f), withIntermediateDirectories: true) }
        try! FileManager.default.copyItem(at: TestHome.resources.appendingPathComponent("shell"), to: home.url.appendingPathComponent("dot/shell"))
        if let workspace { try! JSONFile(folders.support.appendingPathComponent("terminals.json"), empty: Workspace()).save(workspace) }
        var settings = Preferences(); settings.showsInMenuBar = false; settings.notifies = false; settings.isWelcomed = true; change(&settings)
        try! JSONFile(folders.support.appendingPathComponent("settings.json"), empty: Preferences()).save(settings)
        model = Model(folders: folders, home: home.url.path, environment: home.environment, ssh: ssh ?? home.url.path + "/bin/ssh")
        // No test ever opens a window for a question. The ones that are about a question set their own answer.
        model.ask = { title, _, _, _, then in Issue.record("asked: \(title)"); then(false) }
        main = MainWindowController(model: model); Self.alive.append(model)
        // Every test begins with the same window, whatever the one before did to its own.
        main.window.setFrameAutosaveName(""); main.window.setContentSize(NSSize(width: 1180, height: 740))
        try! model.start(with: keeper)
    }

    /// The app is opened again after it has crashed.
    func openAgain() -> Model {
        for c in model.controllers.values { c.leave() }
        let new = Model(folders: model.folders, home: home.url.path, environment: home.environment, ssh: model.ssh); Self.alive.append(new)
        try! new.start(with: keeper)
        return new
    }

    /// Lets go of everything first, so that nothing is opened anew, then ends what runs.
    func end() {
        model.pulses.stop(); model.databases.leaveAll(); for c in model.controllers.values { c.leave() }
        for k in [keeper, Keeper(program: keeper.program, folder: home.url.path + "/far/.linger/sessions")] { for r in k.running() { k.end(r.id) } }
        home.remove()
    }

    var here: String { model.workspace.selected! }
    var window: LingerWindow { main.window }
    /// Stand-ins for one that is gone, so that a test fails instead of ending all of them.
    func record(_ id: String) -> TerminalRecord { model.record(id) ?? TerminalRecord(id: "gone", place: .mac) }
    func controller(_ id: String) -> TerminalController { model.controllers[id] ?? TerminalController(id: "gone", model: model, size: NSSize(width: 100, height: 100)) }
    func screen(_ id: String) -> String { model.controllers[id]?.view.rows.filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n") ?? "(gone)" }

    /// Waits until something is true, and lets the app go on meanwhile.
    func wait(_ seconds: Double = 8, _ what: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if what() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
        return what()
    }
    func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    func ready(_ id: String) async -> Bool { await wait { model.controllers[id].map { $0.isAtPrompt && $0.view.promptInput() != nil } ?? false } }
    /// Runs a command and waits for the next prompt.
    func run(_ line: String, in id: String) async { let before = record(id).since; type(line + "\r", in: id); _ = await wait { record(id).since > before && !record(id).activity.isBusy }; _ = await ready(id) }
    func type(_ text: String, in id: String) { controller(id).view.send(txt: text) }

    /// A key as the window gets it from the Mac.
    func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false, to other: NSWindow? = nil) {
        let w = other ?? window, e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code)!
        w.sendEvent(e)
    }
    func press(_ text: String, to other: NSWindow? = nil) async { for c in text { key(String(c), c == "\r" ? 36 : c == "1" ? 18 : c == "2" ? 19 : 3, to: other); await pause(0.01) } }
    /// Where the keyboard is.
    var focus: String { if let v = window.firstResponder as? EngineView { v.controller?.id ?? "?" } else { window.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "nothing" } }

    /// The line with the selection.
    func marked(_ id: String) -> String? {
        let v = controller(id).view
        return v.withTerminal { t in v.selection.active ? t.displayBuffer.lines[min(v.selection.start.row, v.selection.end.row)].translateToString(trimRight: true) : nil }
    }

    /// The last line in view, wherever someone has scrolled to.
    func lastVisible(_ id: String) -> String { controller(id).view.withTerminal { t in t.displayBuffer.lines[t.displayBuffer.yDisp + t.rows - 1].translateToString(trimRight: true) } }

    /// Everything that can be read in a part of the window, taken from a picture of it.
    func words(in view: NSView) -> [String] { read(view).map(\.text) }
    /// Where a text is, counted from the top left.
    func place(of text: String, in view: NSView) -> CGRect? { read(view).first { $0.text.contains(text) }?.box }
    private func read(_ view: NSView) -> [(text: String, box: CGRect)] {
        view.layoutSubtreeIfNeeded()
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return [] }
        image.size = view.bounds.size; view.cacheDisplay(in: view.bounds, to: image)
        if let file = ProcessInfo.processInfo.environment["LINGER_PICTURES"] { try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file + "/\(Int(view.bounds.width)).png")) }
        // In pieces, because small text in a very wide picture isn't recognised.
        return stride(from: 0, to: max(1, view.bounds.width - 200), by: 700).flatMap { x -> [(text: String, box: CGRect)] in
            let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
            guard let piece = image.cgImage?.cropping(to: CGRect(x: x * 2, y: 0, width: 1800, height: Double(image.pixelsHigh))) else { return [] }
            try? VNImageRequestHandler(cgImage: piece).perform([request])
            let width = Double(piece.width) / 2, height = Double(piece.height) / 2
            return (request.results ?? []).compactMap { r in r.topCandidates(1).first.map { ($0.string, CGRect(x: x + r.boundingBox.minX * width, y: (1 - r.boundingBox.maxY) * height, width: r.boundingBox.width * width, height: r.boundingBox.height * height)) } }
        }
    }

    // MARK: Claude

    /// Opens a chat that does these things, one after the other. Waits until it has begun.
    func chat(_ name: String, in id: String, _ play: String) async {
        home.write("play-\(name).json", play); type("claude \(name)\r", in: id)
        _ = await wait { record(id).hasStatus }
    }
    /// Waits until the chat asks, with all its answers.
    func asks(_ id: String, _ text: String = "") async -> Bool { await wait { record(id).activity.question.map { !$0.options.isEmpty && (text.isEmpty || $0.text.contains(text) || $0.detail?.contains(text) == true || $0.phrase.contains(text)) } ?? false } }
    /// What the stand-in wrote down: every key it got, and what it took them for.
    func log(_ name: String) -> String { home.read("log-\(name).txt") ?? "" }

    static let claude = #"""
    #!/usr/bin/python3 -I
    # Stands in for Claude Code. Draws what recordings of the real one show, and writes down every key it gets.
    import sys, os, time, tty, termios, select, base64, json
    home = os.environ['HOME']; name = [a for a in sys.argv[1:] if not a.startswith('-')][-1]
    log = open(f'{home}/log-{name}.txt', 'a', buffering=1)
    try: play = json.load(open(f'{home}/play-{name}.json'))
    except OSError: play = [{'do': 'ready'}]
    def note(*a): log.write(' '.join(str(x) for x in a) + '\n')
    def out(s): sys.stdout.write(s); sys.stdout.flush()
    def status(state, kind=None, msg=None, who=None):
        out('\x1b]7501;state=' + state + ':app=claude-code' + (f':id={who}' if who else '') + (f':kind={kind}' if kind else '') + (':msg=' + base64.b64encode(msg.encode()).decode() if msg else '') + '\x07')
    W = os.get_terminal_size().columns; rule = '─' * W; dash = '╌' * W
    def draw(rows): out('\x1b[?2026h\x1b[2J\x1b[H' + '\r\n'.join(rows) + '\x1b[?2026l')
    old = termios.tcgetattr(0); tty.setraw(0); out('\x1b[?1049h\x1b[?2004h')
    def keys(t):
        r, _, _ = select.select([0], [], [], max(0, t))
        return os.read(0, 4096).decode('utf8', 'replace') if r else None
    head = [' Claude Code', ' ', '❯ do something', ' ']
    def ask(top, text, options, foot, kind, msg, helper):
        at = 0; told = False; began = time.time(); typed = None
        if helper: status('working', who='ac8f975c48505638b')
        while True:
            draw(head + [rule] + top + [' ' + text] + [(' ❯ ' if i == at else '   ') + f'{i+1}. {o}' for i, o in enumerate(options)] + [' ' + foot] + ([' > ' + typed] if typed is not None else []))
            if not told: status('blocked', kind, msg); told = True; note('ASKS', msg)
            k = None
            while k is None:
                k = keys(0.05)
                if helper and time.time() - began > helper: helper = 0; note('HELPER'); status('clear', who='ac8f975c48505638b')
            note('key', repr(k))
            if typed is not None:
                for c in k:
                    if c == '\r': return 'own words: ' + typed
                    if c >= ' ': typed += c
                continue
            if k in ('\x1b[A', '\x1bOA'): at = (at - 1) % len(options); continue
            if k in ('\x1b[B', '\x1bOB'): at = (at + 1) % len(options); continue
            if k.startswith('\x1b['): continue
            for c in k:
                if c == '\r': return options[at]
                if c == '\x1b': return 'Esc'
                if c.isdigit() and 1 <= int(c) <= len(options):
                    if options[int(c) - 1].startswith('Type'): typed = ''; break
                    return options[int(c) - 1]
    def ready():
        typed = ''
        while True:
            draw(head + [rule, '❯ ' + typed, rule, '  ? for shortcuts'])
            k = None
            while k is None: k = keys(1)
            note('key', repr(k))
            for c in k.replace('\x1b[200~', '').replace('\x1b[201~', ''):
                if c == '\r': note('MESSAGE', typed); return
                if c == '\x7f': typed = typed[:-1]
                elif c >= ' ': typed += c
    try:
        for s in play:
            do = s['do']
            if do == 'work':
                status('working'); draw(head + ['✻ Herding… (3s · ↓ 25 tokens)', rule, '❯ ', rule, '  esc to interrupt'])
                end = time.time() + s['s']
                while time.time() < end:
                    k = keys(end - time.time())
                    if k: note('key while working', repr(k))
            elif do == 'ask':
                note('ANSWERED', s['cmd'], '->', ask([' Bash command', ' Do it', dash, ' ' + s['cmd'], dash], 'Do you want to proceed?', ['Yes', "Yes, and don't ask again for this", 'No'], 'esc to cancel · tab to amend', 'permission', 'approve Bash: ' + s['cmd'], s.get('helper', 0)))
            elif do == 'question':
                note('ANSWERED', s['text'], '->', ask([' ☐ Ask', ''], s['text'], s['options'] + ['Type something.'], 'Enter to select · ↑/↓ to navigate · Esc to cancel', 'question', 'answer: ' + s['text'], s.get('helper', 0)))
            elif do == 'ready': status(s.get('as', 'idle')); ready()
            elif do == 'exit': break
    finally:
        note('GONE'); status('clear'); out('\x1b[?2004l\x1b[?1049l'); termios.tcsetattr(0, termios.TCSADRAIN, old)
    """#

    // MARK: A machine

    /// `far` in the home folder is the home folder there. While the file `down` is there, it can't be reached, and what is open breaks off. With `asks`, it wants a password. `cut` breaks off a connection, `silent` lets nothing through any more.
    static let ssh = #"""
    #!/bin/sh
    # Stands in for ssh: runs the command here, as if it were on a machine.
    H="$HOME"; [ -e "$H/down" ] && { echo "ssh: connect to host far port 22: Connection refused" >&2; exit 255; }
    for last; do :; done; tty=; case " $* " in *" -tt "*|*" -t "*) tty=1;; *" -O "*) exit 0;; esac
    [ -e "$H/slow" ] && sleep "$(cat "$H/slow")"
    [ -n "$tty" ] && [ -e "$H/asks" ] && { stty -echo; printf "me@far's password: "; read -r word; stty echo; echo; echo "$word" >> "$H/password"; }
    case "$last" in *.claude/projects*) echo asked >> "$H/asked-chats"; [ -e "$H/asking" ] && echo x > "$H/too-many-at-once"; touch "$H/asking"; [ -e "$H/slow-chats" ] && sleep "$(cat "$H/slow-chats")"; rm -f "$H/asking";; esac
    case "$last" in *pressure*) echo >> "$H/asked-pulse"; [ -e "$H/deaf" ] && exit 1;; esac
    cd "$H/far"; env -i HOME="$H/far" SHELL=/bin/bash BASH_SILENCE_DEPRECATION_WARNING=1 PATH="$H/bin:/usr/bin:/bin:/usr/sbin:/sbin" TERM="$TERM" LANG=en_US.UTF-8 TMPDIR="$TMPDIR" /bin/sh -c "$last" <&0 &
    # A connection breaks off without a farewell from the other side.
    P=$!; trap 'exit 255' TERM; [ -n "$tty" ] && { while kill -0 $P 2>/dev/null; do
    [ -e "$H/silent" ] && { rm "$H/silent"; D=1; kill -STOP $P; }; [ -e "$H/cut" ] && { rm "$H/cut"; [ -n "$D" ] && kill -KILL $P; kill -TERM $$; break; }; sleep 0.05; done & }
    exec 2>/dev/null; wait $P; exit $?
    """#
    /// The helper, put there as the app would do it.
    func helperOnTheMachine() {
        let p = try! HelperPayload(resources: TestHome.resources, program: Data(contentsOf: URL(fileURLWithPath: keeper.program)))
        let r = Command.run("/bin/sh", ["-c", p.script], environment: home.environment.merging(["HOME": home.url.path + "/far"]) { $1 }, input: p.input); #expect(r.worked, "\(r)")
        model.settings.machines["far"] = MachineSettings(keepsWork: true)
    }
}
