import Foundation
import SwiftTerm

/// A recorded run of a real program, played back through the real engine.
final class Recording: TerminalDelegate {
    private let data: [UInt8]
    init(_ name: String) {
        let url = Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "raw")!
        data = [UInt8](try! Data(contentsOf: url))
    }
    func send(source: Terminal, data: ArraySlice<UInt8>) {}

    /// Every picture the program drew, one after the other, without repeats.
    lazy var screens: [[String]] = {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 110, rows: 34))
        var all: [[String]] = [], start = 0
        // Claude puts each picture between two marks. This is the one that ends it.
        let mark = Array("\u{1b}[?2026l".utf8)
        for i in data.indices where i == data.count - 1 || (data[i] == mark.last! && i >= mark.count && data[(i - mark.count + 1)...i].elementsEqual(mark)) {
            terminal.feed(buffer: data[start...i]); start = i + 1
            let rows = terminal.contentSnapshot(region: .viewport).rows.map(\.text)
            if rows != all.last { all.append(rows) }
        }
        return all
    }()

    /// The first or last complete picture that shows all of these texts.
    func last(_ texts: String...) -> [String] { screens.last { s in let all = s.joined(separator: "\n"); return texts.allSatisfy(all.contains) } ?? [] }
    func first(_ texts: String...) -> [String] { screens.first { s in let all = s.joined(separator: "\n"); return texts.allSatisfy(all.contains) } ?? [] }
}
