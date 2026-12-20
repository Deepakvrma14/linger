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
    var onChange: () -> Void = {}
    let folder: URL
    private var daemon: Process?, signingIn: Process?
    private var timer: Timer?
    private var isChecking = false

    init(folder: URL) { self.folder = folder }

    static let places = ["/opt/homebrew/bin", "/opt/homebrew/opt/tailscale/bin", "/usr/local/bin"]
    private static func find(_ program: String) -> String? { places.map { $0 + "/" + program }.first { FileManager.default.isExecutableFile(atPath: $0) } }
    var socket: String { folder.path + "/tailscaled.sock" }

    func start() {
        guard timer == nil else { return }
        guard Self.find("tailscale") != nil, Self.find("tailscaled") != nil else { set(.missing); return }
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
    }

    /// Only what Linger started itself is stopped.
    func stop() {
        timer?.invalidate(); timer = nil
        signingIn?.terminate(); signingIn = nil
        daemon?.terminate(); daemon = nil
        set(.off)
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
                guard let self else { return }
                await self.checkNow()
                if let address = self.signInAddress, let url = URL(string: address) { NSWorkspace.shared.open(url); return }
            }
        }
    }

    func connect() { run(["up"]) { [weak self] _, _ in self?.check() } }

    private func set(_ new: State) { if state != new { state = new; onChange() } }

    private func check() { Task { await checkNow() } }

    private func checkNow() async {
        guard !isChecking else { return }
        isChecking = true; defer { isChecking = false }
        let (output, status) = await run(["status", "--json"])
        guard status == 0, let o = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else {
            if daemon == nil || daemon?.isRunning == false { startDaemon() }
            set(.starting); return
        }
        let me = o["Self"] as? [String: Any]
        let dns = (me?["DNSName"] as? String).map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
        if dns != name, dns?.isEmpty == false { name = dns; onChange() }
        signInAddress = (o["AuthURL"] as? String).flatMap { $0.hasPrefix("https://") ? $0 : nil }
        switch o["BackendState"] as? String {
        case "Running": set(.running); await ensureServe()
        case "NeedsLogin", "NeedsMachineAuth": set(.needsSignIn)
        case "Stopped": set(.stopped)
        default: set(.starting)
        }
    }

    /// The phone's https address leads to Linger, and only to Linger.
    private func ensureServe() async {
        let (output, status) = await run(["serve", "status", "--json"])
        let target = "http://127.0.0.1:\(PhoneServer.port)"
        if status == 0, let o = try? JSONSerialization.jsonObject(with: output) as? [String: Any], let web = o["Web"] as? [String: Any],
           web.values.contains(where: { (($0 as? [String: Any])?["Handlers"] as? [String: Any])?["/"].flatMap { ($0 as? [String: Any])?["Proxy"] as? String } == target }) { return }
        _ = await run(["serve", "--bg", "--https=443", target])
    }

    private func startDaemon() {
        guard let program = Self.find("tailscaled") else { set(.missing); return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let p = Process(); p.executableURL = URL(fileURLWithPath: program)
        p.arguments = ["--tun=userspace-networking", "--statedir=" + folder.path, "--socket=" + socket, "--no-logs-no-support"]
        let log = folder.appendingPathComponent("tailscaled.log")
        FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        p.standardOutput = try? FileHandle(forWritingTo: log); p.standardError = p.standardOutput
        do { try p.run(); daemon = p } catch { set(.missing) }
    }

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
