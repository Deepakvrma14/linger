import Foundation

/// Notices when output pauses. Called from the thread that reads the output, so it has to be quick.
public final class Rest: @unchecked Sendable {
    private let lock = NSLock()
    private var last: UInt64 = 0, isPlanned = false
    private let pause: UInt64
    /// Set once, before any output.
    nonisolated(unsafe) public var onRest: @MainActor () -> Void = {}

    /// `after`: how many seconds without output make a pause.
    public init(after seconds: Double = 0.08) { pause = UInt64(seconds * 1e9) }

    /// Seconds since the last output.
    public var quiet: Double { Double(lock.withLock { silence }) / 1e9 }

    /// Only with the lock held. Output can come in at any moment, and a clock read before that would be behind it.
    private var silence: UInt64 { let now = DispatchTime.now().uptimeNanoseconds; return now > last ? now - last : 0 }

    public func touch() {
        let plan = lock.withLock { last = DispatchTime.now().uptimeNanoseconds; defer { isPlanned = true }; return !isPlanned }
        if plan { check(after: pause) }
    }

    public func again(after seconds: Double) {
        if lock.withLock({ defer { isPlanned = true }; return !isPlanned }) { check(after: UInt64(seconds * 1e9)) }
    }

    private func check(after nanoseconds: UInt64) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .nanoseconds(Int(nanoseconds))) { [weak self] in
            guard let self else { return }
            let left = lock.withLock { () -> UInt64 in let quiet = silence; if quiet >= pause { isPlanned = false; return 0 }; return pause - quiet }
            if left > 0 { check(after: left) } else { MainActor.assumeIsolated { onRest() } }
        }
    }
}
