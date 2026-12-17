import Foundation

extension TerminalRecord {
    /// What would be lost by closing it, in words for a person. Nil when it can just be closed.
    public var closingEnds: String? {
        var all: [String] = []
        if activity.isBusy { all.append(isChat ? "Claude is in the middle of something. The chat is saved, so you can resume it later." : "\(plain(command ?? "A command", limit: 80)) is still running and will be stopped.") }
        else if jobs > 0 { all.append(jobs == 1 ? "Something still runs in the background here and will be stopped." : "\(jobs) things still run in the background here and will be stopped.") }
        if !linedUp.isEmpty { all.append(linedUp.count == 1 ? "A message is still waiting to be sent." : "\(linedUp.count) messages are still waiting to be sent.") }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }
    /// Not to be thrown away without asking.
    public var isWorthKeeping: Bool { activity.isBusy || isChat || jobs > 0 || !linedUp.isEmpty }
}

/// Whether a row ends like a shell that waits for a command. Only for logins that don't tell. When in doubt, no.
public func looksLikePrompt(_ row: String) -> Bool {
    let text = row.trimmingCharacters(in: .whitespaces)
    guard let last = text.last else { return false }
    // "80%" is a program at work.
    return last == "%" ? text.dropLast().last { $0 != " " }?.isNumber == false : "$#>❯➜λ»".contains(last)
}
