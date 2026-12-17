import AppKit
import ImageIO
import LingerCore
import SwiftTerm

/// What someone drops on a terminal or pastes into it.
enum Incoming: Equatable {
    /// A picture is always PNG or JPEG, which everything can read.
    case files([URL]), picture(Data), words(String)

    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + pictures + [.string]
    /// The Mac offers every picture as TIFF as well, but that makes a photo ten times as big.
    private static let heic = NSPasteboard.PasteboardType("public.heic"), pictures: [NSPasteboard.PasteboardType] = [.png, .init("public.jpeg"), heic, .tiff]

    /// Files come with their names as text, and pictures from a web page with their address. The thing itself is what's meant then, but text that comes with a picture of itself is text.
    init?(_ board: NSPasteboard) {
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty { self = .files(files); return }
        let words = board.string(forType: .string) ?? "", kind = board.availableType(from: Self.pictures)
        if !words.isEmpty, kind == nil || OwnAddress.isLink(words) == false { self = .words(words); return }
        guard let kind, let data = board.data(forType: kind), let picture = kind == .tiff ? Self.turned(data, into: "public.png") : kind == Self.heic ? Self.turned(data, into: "public.jpeg") : data else { return nil }
        self = .picture(picture)
    }

    private static func turned(_ picture: Data, into type: String) -> Data? {
        let new = NSMutableData()
        guard let from = CGImageSourceCreateWithData(picture as CFData, nil), let to = CGImageDestinationCreateWithData(new, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(to, from, 0, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(to) ? new as Data : nil
    }

    func sentence(_ place: Place) -> String {
        if case .words = self { return "Drop to type it here" }
        return place == .mac || place == .databases ? "Drop to type where it is" : "Drop to copy it to \(place.title)"
    }
}

extension TerminalController {
    /// What would happen with it, or nil when this terminal can't take anything now.
    func welcomes(_ board: NSPasteboard) -> String? {
        guard let record = model.record(id), !model.away.contains(id), takesKeys, let incoming = Incoming(board) else { return nil }
        return incoming.sentence(record.place)
    }

    /// Files become their paths. On a machine they are copied there first, so that Claude and everything else there can read them.
    func take(_ incoming: Incoming) {
        guard takesKeys, let record = model.record(id) else { return }
        wasUsed = true
        if case .words(let words) = incoming { view.pasteText(words); return }
        guard case .machine(let name) = record.place else {
            switch incoming {
            case .files(let files): view.pasteText(files.map { escapedPath($0.path) + " " }.joined())
            case .picture(let data): if let file = keep(data) { view.pasteText(escapedPath(file.path) + " ") }
            case .words: break
            }
            return
        }
        let meanwhile = meanwhile ?? Meanwhile(); self.meanwhile = meanwhile
        // Not for long, or a slow connection would feel like a broken keyboard.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.letGo(meanwhile) }
        let files: [(name: String, read: @Sendable () throws -> Data)] = switch incoming {
        case .files(let all): all.map { url in (url.lastPathComponent, { @Sendable in try Self.contents(url) }) }
        case .picture(let data): [(Self.name(for: data), { @Sendable in data })]
        case .words: []
        }
        Task {
            // What is pasted goes out one turn later than what is typed.
            defer { DispatchQueue.main.async { self.letGo(meanwhile) } }
            var paths: [String] = []
            for file in files {
                model.notices[id] = Notice("Copying \(plain(file.name, limit: 60)) to \(name)…")
                let problem: String
                switch await Task.detached(operation: { Result { try file.read() } }).value {
                case .failure(let e): problem = (e as? Problem)?.text ?? "It can't be read."
                case .success(let data):
                    let r = await model.machines.run(record, MachineScript.receive(fileNameForMachine(file.name)), input: data, seconds: 60 + Double(data.count) / 200_000)
                    if r.worked, let path = r.output.split(separator: "\n").last, path.hasPrefix("/") { paths.append(String(path)); continue }
                    problem = plain(r.errors.split(separator: "\n").last.map(String.init) ?? "The connection broke off.", limit: 120)
                }
                model.notices[id] = Notice("\(plain(file.name, limit: 60)) wasn't copied to \(name). \(problem)"); return
            }
            model.notices[id] = nil
            if !paths.isEmpty { view.pasteText(paths.map { escapedPath($0) + " " }.joined()) }
        }
    }

    struct Problem: Error { let text: String }

    /// What is typed while something is on its way to a machine. It comes after it, the way it was meant.
    @MainActor final class Meanwhile { var keys: [NSEvent] = [] }

    /// True when the key has to wait.
    func waits(_ event: NSEvent) -> Bool {
        guard let meanwhile, !event.modifierFlags.contains(.command) else { return false }
        meanwhile.keys.append(event); return true
    }

    private func letGo(_ m: Meanwhile) {
        guard meanwhile === m else { return }
        meanwhile = nil
        // One of these can be the next thing to bring along. Then the rest waits again.
        for key in m.keys where !waits(key) && takesKeys && !model.suggestionKey(key, in: self) && !editingKey(key) { view.keyDown(with: key) }
    }

    private nonisolated static func contents(_ url: URL) throws -> Data {
        let v = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if v.isDirectory == true { throw Problem(text: "It's a folder. Compress it first, then take the .zip.") }
        if (v.fileSize ?? 0) > 200_000_000 { throw Problem(text: "It's bigger than 200 MB. Use scp for that one.") }
        return try Data(contentsOf: url)
    }

    private static func name(for picture: Data) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HH.mm.ss"
        return "picture-\(f.string(from: Date())).\(picture.starts(with: [0xFF, 0xD8]) ? "jpg" : "png")"
    }

    /// A picture that isn't a file yet.
    private func keep(_ data: Data) -> URL? {
        let folder = model.folders.pictures, file = folder.appendingPathComponent(Self.name(for: data))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) ? file : nil
    }

    /// Pasting only pictures and files is special. Claude on this Mac takes a picture from the clipboard itself.
    func paste(from board: NSPasteboard) -> Bool {
        switch Incoming(board) {
        case .files(let files)?: take(.files(files)); return true
        case .picture(let data)?:
            guard let record = model.record(id) else { return false }
            if case .machine = record.place { take(.picture(data)); return true }
            if record.isChat { wasUsed = true; view.send(txt: "\u{16}"); return true }
            take(.picture(data)); return true
        default: return false
        }
    }

    /// Claude takes a picture from the clipboard when ⌃V is pressed. On a machine that means the machine's clipboard, where nothing ever is, so what was copied here is brought along instead.
    /// Everywhere else the key belongs to the program: vim marks a block with it, and Claude on this Mac finds the picture itself.
    func pasteForClaude(_ event: NSEvent) -> Bool {
        guard let record = model.record(id), record.isChat, case .machine = record.place else { return false }
        if event.isARepeat { return true }
        if EngineView.clipboard.availableType(from: Incoming.types) != nil { view.paste(self) } else { model.show(Notice("There is nothing to paste. Copy a picture, a file or text on this Mac first."), in: id, seconds: 6) }
        return true
    }

    // MARK: Links

    /// A machine's own pages open here, by way of a port on this Mac. Everything else goes the usual way.
    func open(_ request: TerminalLinkRequest) -> Bool {
        let address = OwnAddress(request.link)
        guard case .machine(let name)? = model.record(id)?.place else {
            // Programs on this Mac sometimes name themselves in ways a browser doesn't understand.
            guard let address else { return false }
            model.openLink(address.url(local: address.port)); return true
        }
        guard let address else { return !request.link.contains("://") && !request.link.hasPrefix("mailto:") }
        let id = id, model = model, way = Way(machine: name, host: "localhost", port: address.port)
        model.notices[id] = Notice("Opening port \(address.port) of \(name)…")
        Task {
            // Ports below 1024 are not for everyone.
            switch await model.tunnels.open(way, for: Tunnels.links, wish: address.port < 1024 ? address.port + 8000 : address.port) {
            case .open(let port):
                model.openLink(address.url(local: port))
                model.show(Notice("localhost:\(port) on this Mac now leads to \(name), until you quit Linger.", .closeWay(way)), in: id, seconds: 15)
            case .failed(let why): model.notices[id] = Notice("Port \(address.port) of \(name) can't be opened here. \(why)")
            }
        }
        return true
    }
}

/// Shows where something will go while it is held over a terminal.
final class DropHint: NSView {
    private let label = NSTextField(labelWithString: ""), pill = NSView()
    init(_ text: String, theme: Theme) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 2; layer?.cornerRadius = 8; layer?.borderColor = theme.working.ns.cgColor; layer?.backgroundColor = theme.working.ns.withAlphaComponent(0.08).cgColor
        pill.wantsLayer = true; pill.layer?.cornerRadius = 17; pill.layer?.backgroundColor = theme.working.ns.cgColor
        label.stringValue = text; label.font = .systemFont(ofSize: 13, weight: .semibold); label.textColor = (theme.isDark ? theme.terminal : theme.raised).ns; label.alignment = .center
        addSubview(pill); pill.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        let s = label.intrinsicContentSize, w = min(bounds.width - 24, s.width.rounded(.up) + 36)
        pill.frame = NSRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - 34) / 2).rounded(), width: w, height: 34)
        label.frame = NSRect(x: 12, y: ((34 - s.height) / 2).rounded(), width: w - 24, height: s.height)
    }
}
