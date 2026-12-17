import Foundation
import LingerCore

extension Keeper {
    /// The real session keeper, unpacked once from Vendor, working inside a throw-away home folder.
    static func forTests(_ home: TestHome) -> Keeper {
        let folder = home.url.appendingPathComponent("s").path
        try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        return Keeper(program: unpacked, folder: folder)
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
