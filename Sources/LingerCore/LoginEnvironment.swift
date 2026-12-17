import CryptoKit
import Foundation

/// The variables a shell starts with: those of a fresh login, not whatever the app itself was started with.
public func loginEnvironment(from app: [String: String], language: String?, region: String?, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: "/usr/share/locale/\($0)") }) -> [String: String] {
    var e = app.filter { ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING"].contains($0.key) }
    e["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    let own = "\(language ?? "en")_\(region ?? "US").UTF-8"
    e["LANG"] = exists(own) ? own : "en_US.UTF-8"
    e["TERM"] = "xterm-256color"; e["COLORTERM"] = "truecolor"
    e["TERM_PROGRAM"] = "Linger"; e["TERM_PROGRAM_VERSION"] = "1.0"; e["LINGER"] = "1"
    return e
}

/// Gives each terminal its own secret word. Only messages that carry it are believed. It can be worked out again after a restart.
public struct Secret: Sendable {
    private let key: Data
    public init(_ key: Data) { self.key = key }

    public static func kept(in file: URL) -> Secret {
        if let key = try? Data(contentsOf: file), key.count == 32 { return Secret(key) }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try? writePrivately(key, to: file)
        return Secret(key)
    }

    public func token(for id: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(id.utf8), using: SymmetricKey(data: key)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
