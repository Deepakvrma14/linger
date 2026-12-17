import Foundation
import LingerCore

/// What tests have started stays when they are stopped in the middle. The next ones clear it away.
enum Leftover {
    static let name = "linger-tests-"
    static func isGone(_ pid: pid_t) -> Bool { kill(pid, 0) != 0 && errno == ESRCH }
}

extension Keeper {
    /// The real session keeper, unpacked once from Vendor, working inside a throw-away home folder.
    static func forTests(_ home: TestHome) -> Keeper {
        let folder = home.url.appendingPathComponent("s").path
        try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        return Keeper(program: ours, folder: folder)
    }
    /// The same program under a name with the number of these tests in it, so that everything they start can be told from the rest.
    private static let ours: String = {
        endSessions { $0 != getpid() && Leftover.isGone($0) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(Leftover.name)\(getpid())"), link = folder.appendingPathComponent("zmx").path
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); try? FileManager.default.removeItem(atPath: link); try! FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: unpacked)
        atexit { Keeper.endSessions { $0 == getpid() }; try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("\(Leftover.name)\(getpid())")) }
        return link
    }()
    /// Those that were started by tests with such a number.
    private static func endSessions(_ isMeant: (pid_t) -> Bool) {
        for line in Command.run("/bin/ps", ["-axo", "pid=,command="]).output.split(separator: "\n") where line.contains("/zmx attach ") {
            guard let at = line.range(of: "/" + Leftover.name), let tests = pid_t(line[at.upperBound...].prefix(while: \.isNumber)), isMeant(tests), let pid = pid_t(line.drop { $0 == " " }.prefix(while: \.isNumber)) else { continue }
            kill(pid, SIGTERM)
        }
    }
    static let unpacked: String = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("linger-test-zmx-1.0.2")
        let program = folder.appendingPathComponent("zmx").path
        if !FileManager.default.isExecutableFile(atPath: program) {
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            #if arch(arm64)
            let name = "zmx-1.0.2-macos-aarch64.tar.gz"
            #else
            let name = "zmx-1.0.2-macos-x86_64.tar.gz"
            #endif
            _ = Command.run("/usr/bin/tar", ["-xzf", TestHome.project.appendingPathComponent("Vendor/zmx/\(name)").path, "-C", folder.path])
        }
        return program
    }()
}
