import Foundation

/// What is known about one machine.
public struct MachineSettings: Codable, Equatable, Sendable {
    /// Yes or no to the helper that keeps work running. Nil: not asked yet.
    public var keepsWork: Bool?
    public init(keepsWork: Bool? = nil) { self.keepsWork = keepsWork }
}

public struct Preferences: Codable, Equatable, Sendable {
    public var theme = "dusk"
    public var followsMac = false
    public var fontSize = 13.0
    /// Notifications when Linger isn't in front.
    public var notifies = true
    public var suggests = true
    public var savesOutput = true
    public var showsInMenuBar = true
    public var quickShortcut = true
    public var sidebarWidth = 252.0
    public var hidesSidebar = false
    public var machines: [String: MachineSettings] = [:]
    public var isWelcomed = false
    /// Paired phones may use the terminals, by way of Tailscale.
    public var usesPhone = false

    public init() {}

    public var usableFontSize: Double { min(28, max(9, fontSize)) }

    public func theme(macIsDark: Bool) -> Theme {
        let chosen = Theme.named(theme)
        guard followsMac, chosen.isDark != macIsDark else { return chosen }
        return Theme.named(macIsDark ? "dusk" : "day")
    }

    enum CodingKeys: String, CodingKey { case theme, followsMac, fontSize, notifies, suggests, savesOutput, showsInMenuBar, quickShortcut, sidebarWidth, hidesSidebar, machines, isWelcomed, usesPhone }

    /// A value that is missing or makes no sense is replaced by the usual one, alone.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) { if let v = try? c.decode(T.self, forKey: key) { value = v } }
        read(.theme, &theme); read(.followsMac, &followsMac); read(.fontSize, &fontSize); read(.notifies, &notifies); read(.suggests, &suggests)
        read(.savesOutput, &savesOutput); read(.showsInMenuBar, &showsInMenuBar); read(.quickShortcut, &quickShortcut)
        read(.sidebarWidth, &sidebarWidth); read(.hidesSidebar, &hidesSidebar); read(.isWelcomed, &isWelcomed); read(.usesPhone, &usesPhone)
        machines = ((try? c.decode([String: Lossy<MachineSettings>].self, forKey: .machines)) ?? [:]).compactMapValues(\.value)
    }
}
