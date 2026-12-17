import Foundation

/// One possible answer to a question, and the keys that give it.
public struct Answer: Codable, Hashable, Sendable {
    public var label: String
    public var detail: String?
    public var keys: String
    /// Ticked or not, when several may be chosen.
    public var isOn: Bool?
    /// Picking it opens a field to write in.
    public var needsText: Bool
    public init(label: String, detail: String? = nil, keys: String, isOn: Bool? = nil, needsText: Bool = false) { self.label = label; self.detail = detail; self.keys = keys; self.isOn = isOn; self.needsText = needsText }
}

/// Something a chat can't go on without.
public struct Question: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case question, permission, trust, plan }
    public var kind: Kind
    public var text: String
    /// What it is about, for example the command that wants to run. May have several lines.
    public var detail: String?
    /// Empty when it can only be answered in the terminal itself.
    public var options: [Answer]
    /// The keys that go on after ticking several choices.
    public var next: String?
    /// Reads well after a name: "asks: Which database?", "wants to run: npm test".
    public var phrase: String

    public var isMultiple: Bool { next != nil }

    public init(kind: Kind, text: String, detail: String? = nil, options: [Answer] = [], next: String? = nil, phrase: String? = nil) {
        self.kind = kind; self.text = text; self.detail = detail; self.options = options; self.next = next
        self.phrase = phrase ?? "asks: \(text)"
    }

    /// From a status message alone, before or without seeing the dialog.
    public init(message: String?, isPermission: Bool) {
        let said = plain(message ?? "", limit: 400)
        func rest(_ prefix: String) -> String? { said.hasPrefix(prefix) ? String(said.dropFirst(prefix.count)) : nil }
        if said.isEmpty {
            self.init(kind: isPermission ? .permission : .question, text: "", phrase: isPermission ? "needs your permission" : "asks you something")
        } else if said == "approve plan" {
            self.init(kind: .plan, text: "", phrase: "has a plan ready")
        } else if said == "trust this folder" {
            self.init(kind: .trust, text: "Trust this folder?", phrase: "asks: trust this folder?")
        } else if let command = rest("approve Bash: ") {
            self.init(kind: .permission, text: "Do you want to proceed?", detail: command, phrase: "wants to run: \(command)")
        } else if let other = rest("approve ") {
            let parts = other.components(separatedBy: ": "), about = parts.dropFirst().joined(separator: ": "), file = about.split(separator: "/").last.map(String.init) ?? about
            let phrase = switch parts[0] {
            case _ where about.isEmpty: "wants to use \(other)"
            case "Edit", "Update", "MultiEdit", "NotebookEdit": "wants to edit \(file)"
            case "Write", "Create": "wants to write \(file)"
            case "Fetch", "WebFetch": "wants to open \(about)"
            default: "wants to use \(other)"
            }
            self.init(kind: .permission, text: "Do you want to proceed?", detail: about.isEmpty ? other : about, phrase: phrase)
        } else {
            var text = rest("answer: ") ?? said
            if text.hasSuffix(")"), let open = text.range(of: " (", options: .backwards), text[..<open.lowerBound].hasSuffix("?") { text = String(text[..<open.lowerBound]) }
            self.init(kind: isPermission ? .permission : .question, text: text)
        }
    }

    /// The answers offered in the top line. Only plain ones: never "don't ask again", nothing that needs reading first.
    public var quick: [Answer] {
        switch kind {
        case .question: isMultiple ? [] : Array(options.filter { !$0.needsText }.prefix(4))
        case .permission:
            // Esc is a plain no as well, for dialogs that only offer a longer one.
            if let yes = options.first(where: { $0.label == "Yes" }) { [yes, options.first { $0.label == "No" } ?? Answer(label: "No", keys: "\u{1b}")] } else { [] }
        case .trust, .plan: []
        }
    }

    /// Whether an answer to one is an answer to the other. Ticks, and words being written, don't matter.
    public func isSame(as other: Question) -> Bool {
        func labels(_ q: Question) -> [String?] { q.options.map { $0.needsText ? nil : $0.label } }
        return kind == other.kind && text == other.text && detail == other.detail && labels(self) == labels(other)
    }
}
