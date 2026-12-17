import Foundation

/// The process that started this one, or nil when there is none worth naming.
public func parentProcess(of pid: Int32) -> Int32? {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_eproc.e_ppid > 0 else { return nil }
    return info.kp_eproc.e_ppid
}

/// A conversation that is open in Claude right now, from the note Claude keeps about itself.
public struct OpenChat: Equatable, Sendable {
    public let pid: Int32
    public let id: String
    public let folder: String
    public init(pid: Int32, id: String, folder: String) { self.pid = pid; self.id = id; self.folder = folder }

    /// Ids are typed into a shell, so nothing else may pass.
    static func isID(_ text: String) -> Bool { UUID(uuidString: text) != nil }

    init?(note data: Data) {
        struct Note: Decodable { var pid: Int32; var sessionId: String; var cwd: String? }
        guard let note = try? JSONDecoder().decode(Note.self, from: data), Self.isID(note.sessionId) else { return nil }
        self.init(pid: note.pid, id: note.sessionId, folder: note.cwd ?? "")
    }

    public static func all(in folder: URL) -> [OpenChat] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { (try? Data(contentsOf: $0)).flatMap(OpenChat.init(note:)) }
    }

    /// `shells`: the process every terminal runs. A chat belongs to the first one above it.
    public static func byTerminal(_ chats: [OpenChat], shells: [Int32: String], parent: (Int32) -> Int32? = parentProcess) -> [String: OpenChat] {
        var found: [String: (chat: OpenChat, depth: Int)] = [:]
        for chat in chats {
            var pid = chat.pid
            for depth in 0..<24 {
                if let terminal = shells[pid] { if found[terminal].map({ $0.depth > depth }) ?? true { found[terminal] = (chat, depth) }; break }
                guard let next = parent(pid), next > 1 else { break }
                pid = next
            }
        }
        return found.mapValues(\.chat)
    }
}
