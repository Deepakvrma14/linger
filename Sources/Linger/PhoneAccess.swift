import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import LingerCore

/// Tailscale brings the phone to this Mac from anywhere, over its own secure connection. Linger runs it in a folder of its own,
/// for as long as phone access is on, unless it is running already.
@MainActor final class Tailscale {
    enum State: Equatable { case off, missing, starting, needsSignIn, stopped, running }
    private(set) var state: State = .off
    /// This Mac's name for the phone, such as linger.tail1234.ts.net.
    private(set) var name: String?
    private(set) var signInAddress: String?
    /// What the tailnet still lacks for the phone, while Tailscale runs. Until it has it, the phone's address isn't set up.
    private(set) var gap: TailnetGap?
    var onChange: () -> Void = {}
    let folder: URL
    /// The small program that runs the daemon. When Linger is gone, even after a crash, it takes the route away and stops the daemon.
    private var daemon: Process?, signingIn: Process?
    private var timer: Timer?
    private var isChecking = false
    /// Counts starts and stops: an answer that arrives after a stop changes nothing.
    private var generation = 0
    /// Linger listens: only then does the phone's address lead to it.
    var isServing = false { didSet { if isServing != oldValue, timer != nil { check() } } }

    init(folder: URL) { self.folder = folder }

    static let places = ["/opt/homebrew/bin", "/opt/homebrew/opt/tailscale/bin", "/usr/local/bin"]
    private static func find(_ program: String) -> String? { places.map { $0 + "/" + program }.first { FileManager.default.isExecutableFile(atPath: $0) } }
    var socket: String { folder.path + "/tailscaled.sock" }

    func start() {
        guard timer == nil else { return }
        guard Self.find("tailscale") != nil, Self.find("tailscaled") != nil else { set(.missing); return }
        generation += 1
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
    }

    /// The route goes at once, also from a daemon Linger didn't start. The daemon goes if Linger started it.
    func stop() {
        guard timer != nil || daemon != nil else { return }
        generation += 1
        timer?.invalidate(); timer = nil
        signingIn?.terminate(); signingIn = nil
        if FileManager.default.fileExists(atPath: socket) { Self.runNow(["--socket=" + socket, "serve", "reset"]) }
        daemon?.terminate(); daemon = nil
        gap = nil
        set(.off)
    }

    /// For a stop, which may be Linger quitting: waits, but never long.
    private static func runNow(_ arguments: [String]) {
        guard let program = find("tailscale") else { return }
        let p = Process(); p.executableURL = URL(fileURLWithPath: program); p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        let end = Date().addingTimeInterval(2)
        while p.isRunning, Date() < end { usleep(20_000) }
        if p.isRunning { p.terminate() }
    }

    /// Opens Tailscale's sign-in page in the browser.
    func signIn() {
        if let address = signInAddress, let url = URL(string: address) { NSWorkspace.shared.open(url); return }
        guard signingIn == nil, let program = Self.find("tailscale") else { return }
        let p = Process(); p.executableURL = URL(fileURLWithPath: program)
        p.arguments = ["--socket=" + socket, "up", "--hostname=linger", "--timeout=600s"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { _ in DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.signingIn = nil; self?.check() } } }
        try? p.run(); signingIn = p
        // The page to go to comes a moment later.
        Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, timer != nil else { return }
                await self.checkNow()
                if let address = self.signInAddress, let url = URL(string: address) { NSWorkspace.shared.open(url); return }
            }
        }
    }

    func connect() { run(["up"]) { [weak self] _, _ in self?.check() } }

    private func set(_ new: State) { if state != new { state = new; onChange() } }

    private func check() { Task { await checkNow() } }

    private func checkNow() async {
        guard !isChecking, timer != nil else { return }
        isChecking = true; defer { isChecking = false }
        let g = generation
        let (output, status) = await run(["status", "--json"])
        guard g == generation else { return }
        guard status == 0, let o = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else {
            if daemon == nil || daemon?.isRunning == false { startDaemon() }
            set(.starting); return
        }
        let me = o["Self"] as? [String: Any]
        let dns = (me?["DNSName"] as? String).map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
        if dns != name, dns?.isEmpty == false { name = dns; onChange() }
        signInAddress = (o["AuthURL"] as? String).flatMap { $0.hasPrefix("https://") ? $0 : nil }
        switch o["BackendState"] as? String {
        case "Running":
            set(.running)
            let found = TailnetGap.find(inStatus: o)
            if found != gap { gap = found; onChange() }
            // Without it, setting up the address would only wait for someone to turn it on.
            if found == nil { await ensureServe() }
        case "NeedsLogin", "NeedsMachineAuth": set(.needsSignIn)
        case "Stopped": set(.stopped)
        default: set(.starting)
        }
    }

    /// The phone's https address leads to Linger, and only to Linger, and only while it listens.
    private func ensureServe() async {
        let g = generation
        let (output, status) = await run(["serve", "status", "--json"])
        guard g == generation, status == 0 else { return }
        let target = "http://127.0.0.1:\(PhoneServer.port)"
        let o = (try? JSONSerialization.jsonObject(with: output) as? [String: Any]) ?? [:]
        let routes = ((o["Web"] as? [String: Any]) ?? [:]).values.flatMap { (($0 as? [String: Any])?["Handlers"] as? [String: Any] ?? [:]).values.compactMap { ($0 as? [String: Any])?["Proxy"] as? String } }
        if isServing {
            if routes != [target] || o["TCP"] == nil { if !routes.isEmpty { _ = await run(["serve", "reset"]) }; guard g == generation, isServing else { return }; _ = await run(["serve", "--bg", "--https=443", target]) }
        } else if !o.isEmpty {
            _ = await run(["serve", "reset"])
        }
    }

    private func startDaemon() {
        guard let program = Self.find("tailscaled"), let tailscale = Self.find("tailscale") else { set(.missing); return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let log = folder.appendingPathComponent("tailscaled.log")
        FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", Self.keeper, "linger-tailscale", program, tailscale, folder.path, socket, log.path, String(getpid())]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run(); daemon = p } catch { set(.missing) }
    }

    /// Runs the daemon for as long as Linger runs. Stopped, or once Linger is gone, it takes the phone's route away first, so that
    /// nobody else can answer in Linger's place, and stops the daemon. It ends too when the daemon ends, so that Linger can start a new one.
    static let keeper = """
    "$1" --tun=userspace-networking --statedir="$3" --socket="$4" --no-logs-no-support >>"$5" 2>&1 </dev/null &
    d=$!
    over() { "$2" --socket="$4" serve reset >/dev/null 2>&1; kill "$d" 2>/dev/null; wait "$d" 2>/dev/null; exit 0; }
    trap over TERM INT HUP
    while kill -0 "$6" 2>/dev/null && kill -0 "$d" 2>/dev/null; do sleep 1; done
    over
    """

    private func run(_ arguments: [String], then: @escaping @MainActor (Data, Int32) -> Void) { Task { let (o, s) = await run(arguments); then(o, s) } }

    private func run(_ arguments: [String]) async -> (Data, Int32) {
        guard let program = Self.find("tailscale") else { return (Data(), -1) }
        let socket = socket
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let p = Process(); p.executableURL = URL(fileURLWithPath: program)
                p.arguments = ["--socket=" + socket] + arguments
                let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { done.resume(returning: (Data(), -1)); return }
                // Never waits forever for a daemon that doesn't answer.
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: killer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit(); killer.cancel()
                done.resume(returning: (data, p.terminationStatus))
            }
        }
    }
}

/// While a phone may use this Mac and the Mac is charging, it doesn't go to sleep by itself. The screen still goes dark, and closing the lid still puts it to sleep.
@MainActor final class StayAwake {
    var isWanted = false { didSet { if isWanted != oldValue { update() } } }
    private(set) var isOn = false
    var onChange: () -> Void = {}
    private var assertion: IOPMAssertionID = 0
    private var source: CFRunLoopSource?

    func start() {
        guard source == nil else { return }
        let me = Unmanaged.passUnretained(self).toOpaque()
        if let s = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let awake = Unmanaged<StayAwake>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { awake.update() }
        }, me)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), s, .defaultMode); source = s
        }
        update()
    }

    static var isCharging: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return (type as String) == kIOPMACPowerKey
    }

    private func update() {
        let should = isWanted && Self.isCharging
        guard should != isOn else { return }
        if should {
            var id: IOPMAssertionID = 0
            guard IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Your iPhone can reach Linger on this Mac" as CFString, &id) == kIOReturnSuccess else { return }
            assertion = id; isOn = true
        } else {
            IOPMAssertionRelease(assertion); isOn = false
        }
        onChange()
    }
}
