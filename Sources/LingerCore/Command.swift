import Darwin
import Foundation

/// Runs a program and waits for it. Not for the main thread.
public enum Command {
    /// `status`: what the program ended with, 128 and more when a signal ended it, 124 when it took too long, 127 when it couldn't be started.
    public struct Result: Sendable { public let status: Int32; public let output: String; public let errors: String; public var worked: Bool { status == 0 } }

    @discardableResult
    public static func run(_ program: String, _ arguments: [String], environment: [String: String]? = nil, input: Data? = nil, folder: String? = nil, seconds: Double = 15) -> Result {
        guard let out = Ends(), let err = Ends(), let feed = Ends() else { return Result(status: 127, output: "", errors: "Too many files are open.") }
        var pid: pid_t = 0
        let problem = start(&pid, program, arguments, environment ?? ProcessInfo.processInfo.environment, folder, stdin: input == nil ? nil : feed.read.number, stdout: out.write.number, stderr: err.write.number)
        out.write.close(); err.write.close(); feed.read.close()
        guard problem == 0 else { return Result(status: 127, output: "", errors: String(cString: strerror(problem))) }
        if input == nil { feed.write.close() }
        // Writing to a program that has stopped reading must not end this one.
        _ = fcntl(feed.write.number, F_SETNOSIGPIPE, 1)
        for end in [out.read, err.read, feed.write] { _ = fcntl(end.number, F_SETFL, O_NONBLOCK) }

        // All in this one loop, because nobody else may be free to help.
        var printed = Data(), complained = Data(), rest = (input ?? Data())[...], buffer = [UInt8](repeating: 0, count: 65536)
        var status: Int32 = 0, endedAt: Double?, askedToStopAt: Double?, pause: Int32 = 1
        let began = now()
        while true {
            if endedAt == nil, waitpid(pid, &status, WNOHANG) == pid { endedAt = now() }
            if let endedAt, !(out.read.isOpen || err.read.isOpen) || now() - endedAt > 0.3 { break } // Something it left running can hold on to the pipes. Don't wait for that.
            if endedAt == nil {
                if let asked = askedToStopAt { if now() - asked > 1 { kill(pid, SIGKILL) } } else if now() - began > seconds { kill(pid, SIGTERM); askedToStopAt = now() }
            }
            guard out.read.isOpen || err.read.isOpen else { usleep(UInt32(pause) * 1000); pause = min(20, pause * 2); continue }
            var all = [pollfd(fd: out.read.number, events: Int16(POLLIN), revents: 0), pollfd(fd: err.read.number, events: Int16(POLLIN), revents: 0), pollfd(fd: feed.write.number, events: Int16(POLLOUT), revents: 0)]
            guard poll(&all, 3, endedAt == nil ? 50 : 10) > 0 else { continue }
            if all[0].revents != 0 { out.read.take(into: &printed, &buffer) }
            if all[1].revents != 0 { err.read.take(into: &complained, &buffer) }
            if all[2].revents != 0 { feed.write.give(&rest) }
        }
        let code = askedToStopAt != nil ? 124 : status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return Result(status: code, output: String(decoding: printed, as: UTF8.self), errors: String(decoding: complained, as: UTF8.self))
    }

    private static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

    private static func start(_ pid: inout pid_t, _ program: String, _ arguments: [String], _ environment: [String: String], _ folder: String?, stdin: Int32?, stdout: Int32, stderr: Int32) -> Int32 {
        var how: posix_spawnattr_t?, files: posix_spawn_file_actions_t?
        posix_spawnattr_init(&how); posix_spawn_file_actions_init(&files)
        defer { posix_spawnattr_destroy(&how); posix_spawn_file_actions_destroy(&files) }
        // It gets none of this app's files, and signals work for it as usual.
        var every = sigset_t(), none = sigset_t(); sigfillset(&every); sigemptyset(&none)
        posix_spawnattr_setsigdefault(&how, &every); posix_spawnattr_setsigmask(&how, &none)
        posix_spawnattr_setflags(&how, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        if let stdin { posix_spawn_file_actions_adddup2(&files, stdin, 0) } else { posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0) }
        posix_spawn_file_actions_adddup2(&files, stdout, 1); posix_spawn_file_actions_adddup2(&files, stderr, 2)
        if let folder { posix_spawn_file_actions_addchdir_np(&files, folder) }
        var words = ([program] + arguments).map { strdup($0) } + [nil], settings = environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { words.forEach { free($0) }; settings.forEach { free($0) } }
        return posix_spawn(&pid, program, &files, &how, &words, &settings)
    }

    /// Both ends of a pipe. Whatever is still open is closed when nobody needs it any more.
    private final class Ends {
        let read: End, write: End
        init?() {
            var two: [Int32] = [-1, -1]
            guard pipe(&two) == 0 else { return nil }
            for f in two { _ = fcntl(f, F_SETFD, FD_CLOEXEC) }
            read = End(two[0]); write = End(two[1])
        }
    }
    private final class End {
        /// -1 once it's closed, which `poll` skips.
        private(set) var number: Int32
        init(_ number: Int32) { self.number = number }
        deinit { close() }
        var isOpen: Bool { number >= 0 }
        func close() { if isOpen { Darwin.close(number); number = -1 } }

        func take(into data: inout Data, _ buffer: inout [UInt8]) {
            let n = Darwin.read(number, &buffer, buffer.count)
            if n > 0 { data.append(contentsOf: buffer[0..<n]) } else if n == 0 || (errno != EAGAIN && errno != EINTR) { close() }
        }
        func give(_ data: inout Data.SubSequence) {
            let n = data.withUnsafeBytes { Darwin.write(number, $0.baseAddress, min($0.count, 65536)) }
            if n > 0 { data = data.dropFirst(n) } else if n < 0, errno != EAGAIN, errno != EINTR { data = data.suffix(0) }
            if data.isEmpty { close() }
        }
    }
}

extension Command {
    /// A program that goes on, with lines going both ways. It ends when nobody holds it any more.
    public final class Conversation: @unchecked Sendable {
        private let inside: Inside
        /// `onLine` also gets when the line arrived, in seconds of `uptime`. Both are called in the background.
        public init?(_ program: String, _ arguments: [String], environment: [String: String]? = nil, onLine: @escaping @Sendable (String, Double) -> Void, onEnd: @escaping @Sendable () -> Void) {
            guard let i = Inside(program, arguments, environment ?? ProcessInfo.processInfo.environment, onLine, onEnd) else { return nil }
            inside = i
        }
        deinit { inside.end() }
        public func say(_ line: String) { inside.say(line) }
        public func end() { inside.end() }
        /// Goes on evenly, whatever happens to the clock. It stands still while the Mac sleeps.
        public static var uptime: Double { now() }
    }

    /// Everything here happens in its queue.
    private final class Inside: @unchecked Sendable {
        private let queue = DispatchQueue(label: "linger.conversation", qos: .utility), feed: Ends, out: Ends, pid: pid_t
        private let onLine: @Sendable (String, Double) -> Void, onEnd: @Sendable () -> Void
        private var reader: (any DispatchSourceRead)?, watcher: (any DispatchSourceProcess)?, rest = Data(), isOver = false, hasAll = false

        init?(_ program: String, _ arguments: [String], _ environment: [String: String], _ onLine: @escaping @Sendable (String, Double) -> Void, _ onEnd: @escaping @Sendable () -> Void) {
            guard let feed = Ends(), let out = Ends() else { return nil }
            let nowhere = Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC); defer { if nowhere >= 0 { Darwin.close(nowhere) } }
            var pid: pid_t = 0
            guard nowhere >= 0, Command.start(&pid, program, arguments, environment, nil, stdin: feed.read.number, stdout: out.write.number, stderr: nowhere) == 0 else { return nil }
            feed.read.close(); out.write.close()
            _ = fcntl(feed.write.number, F_SETNOSIGPIPE, 1); for end in [feed.write, out.read] { _ = fcntl(end.number, F_SETFL, O_NONBLOCK) }
            self.feed = feed; self.out = out; self.pid = pid; self.onLine = onLine; self.onEnd = onEnd
            let r = DispatchSource.makeReadSource(fileDescriptor: out.read.number, queue: queue), w = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            reader = r; watcher = w
            // They hold this until the program has ended, so that it is always seen off.
            r.setEventHandler { self.read() }; r.setCancelHandler { self.out.read.close() }
            w.setEventHandler { self.gone() }
            r.resume(); w.resume()
        }

        func say(_ line: String) {
            queue.async { [self] in
                guard !isOver, feed.write.isOpen else { return }
                // A pipe that is full belongs to a program that doesn't listen. It misses this one.
                _ = Data((line + "\n").utf8).withUnsafeBytes { Darwin.write(feed.write.number, $0.baseAddress, $0.count) }
            }
        }

        func end() {
            queue.async { [self] in
                guard !isOver, feed.write.isOpen else { return }
                feed.write.close(); kill(pid, SIGTERM)
                queue.asyncAfter(deadline: .now() + 1) { [self] in if !isOver { kill(pid, SIGKILL) } }
            }
        }

        private func read() {
            var buffer = [UInt8](repeating: 0, count: 65536)
            let n = Darwin.read(out.read.number, &buffer, buffer.count)
            guard n > 0 else { if n == 0 || (errno != EAGAIN && errno != EINTR) { hasAll = true; reader?.cancel() }; return }
            let at = Command.now(); rest.append(contentsOf: buffer[0..<n])
            while let end = rest.firstIndex(of: 10) { let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self); rest = Data(rest[(end + 1)...]); if !feed.write.isOpen { continue }; onLine(line, at) }
            if rest.count > 65536 { rest = Data() }
        }

        private func gone() {
            guard !isOver else { return }
            // The Mac can tell of the end a moment before the program can be collected, and it tells only once.
            var status: Int32 = 0; if waitpid(pid, &status, WNOHANG) == 0 { queue.asyncAfter(deadline: .now() + 0.001) { [self] in gone() }; return }
            for _ in 0..<64 where !hasAll { var p = pollfd(fd: out.read.number, events: Int16(POLLIN), revents: 0); guard poll(&p, 1, 0) > 0 else { break }; read() }
            isOver = true; feed.write.close(); if !hasAll { reader?.cancel() }; watcher?.cancel(); reader = nil; watcher = nil; onEnd()
        }
    }
}
