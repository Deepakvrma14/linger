import Foundation

/// What a tailnet still lacks before a phone can reach Linger, read from `tailscale status --json`.
/// Without it, everything on the Mac looks ready, and the phone only says that the server can't be found.
public enum TailnetGap: Equatable, Sendable {
    /// Names like linger.tail1234.ts.net only exist with MagicDNS.
    case magicDNS
    /// The phone's address needs a certificate, which Tailscale only hands out with HTTPS turned on.
    case https

    /// Where both are turned on.
    public static let page = URL(string: "https://login.tailscale.com/admin/dns")!

    public var words: String {
        switch self {
        case .magicDNS: "Your iPhone can't find this Mac by its name yet. In Tailscale's admin console, under DNS, turn on MagicDNS."
        case .https: "This Mac has no secure address for your iPhone yet. In Tailscale's admin console, under DNS, turn on HTTPS Certificates."
        }
    }

    /// Nil when nothing is missing. Meant for a Tailscale that runs and is signed in.
    public static func find(inStatus status: [String: Any]) -> TailnetGap? {
        if let tailnet = status["CurrentTailnet"] as? [String: Any], tailnet["MagicDNSEnabled"] as? Bool == false { return .magicDNS }
        if ((status["CertDomains"] as? [String]) ?? []).isEmpty { return .https }
        return nil
    }
}
