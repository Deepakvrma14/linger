import Foundation

/// How many keys went wrong: one too many, one too few, a wrong one, or two swapped.
public func slips(_ a: String, _ b: String) -> Int {
    let a = Array(a), b = Array(b)
    if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
    var before = [Int](), last = Array(0...b.count)
    for i in 1...a.count {
        var row = [i]
        for j in 1...b.count {
            var n = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { n = min(n, before[j - 2] + 1) }
            row.append(n)
        }
        before = last; last = row
    }
    return last[b.count]
}

/// What fits the words that were typed, best first. The first text of an item is its title and counts double.
public func ranked<Item>(_ items: [Item], by query: String, text: (Item) -> [String]) -> [Item] {
    func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
    let terms = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    guard !terms.isEmpty else { return items }
    var found: [(item: Item, score: Int, place: Int)] = []
    for (place, item) in items.enumerated() {
        let texts = text(item).map(fold)
        var total = 0
        for term in terms {
            let best = texts.enumerated().map { i, text in fit(term, text) * (i == 0 ? 2 : 1) }.max() ?? 0
            guard best > 0 else { total = 0; break }
            total += best
        }
        if total > 0 { found.append((item, total, place)) }
    }
    return found.sorted { ($0.score, $1.place) > ($1.score, $0.place) }.map(\.item)
}

private func fit(_ term: String, _ text: String) -> Int {
    if text == term { return 100 }
    if text.hasPrefix(term) { return 80 }
    let words = text.split { !$0.isLetter && !$0.isNumber }
    if words.contains(where: { $0.hasPrefix(term) }) { return 60 }
    if text.contains(term) { return 40 }
    if term.count >= 4, words.contains(where: { word in
        let rest = text[word.startIndex...]
        return rest.count >= term.count - 1 && [-1, 0, 1].contains { slips(String(rest.prefix(term.count + $0)), term) <= 1 }
    }) { return 25 }
    // In a long text, any letters can be found in order.
    guard term.count >= 3, text.count <= 60 else { return 0 }
    // The letters in the right order, starting at the beginning of a word.
    for start in words.indices where words[start].first == term.first {
        var rest = term[...]
        for c in words[start...].joined() where c == rest.first { rest = rest.dropFirst() }
        if rest.isEmpty { return 12 }
    }
    return 0
}
