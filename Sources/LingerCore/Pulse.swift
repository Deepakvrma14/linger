import Foundation

/// How a machine is doing while one of its terminals is in front: how long it takes to answer, and what programs there have to wait for.
public struct Pulse: Sendable {
    /// What there isn't enough of. The first one explains the others: without memory everything else is busy too.
    public enum Cause: String, CaseIterable, Sendable { case memory, disk, processor }
    public enum Trouble: Equatable, Sendable { case silent, far(Int), busy(Cause, by: String?) }

    /// Nil when all is well, which is nearly always.
    public var trouble: Trouble? { isSilent ? .silent : busy ?? (isFar ? .far(distance) : nil) }

    private var isSilent = false, isFar = false, busy: Trouble?
    /// The last three times it took, in milliseconds.
    private var times: [Int] = []
    private var asking: Cause?, sinceAsked = 0
    private var distance: Int { times.isEmpty ? 0 : times.sorted()[times.count / 2] }

    public init() {}

    /// The share of the last ten seconds in which programs had to wait, from which on it is worth a word, and below which it is over.
    private static func limits(_ cause: Cause) -> (from: Double, until: Double) {
        switch cause { case .memory: (10, 4); case .disk: (35, 20); case .processor: (60, 35) }
    }

    /// A line from there, and the seconds it took. Returns what to ask next, if anything.
    public mutating func heard(_ line: String, after seconds: Double) -> String? {
        let words = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        if words.first == "who" {
            guard let cause = asking, words.count == 2, let slash = words[1].firstIndex(of: "/") else { return nil }
            asking = nil; isSilent = false
            busy = .busy(cause, by: Self.name(words[1][words[1].index(after: slash)...], isClaudes: words[1].hasPrefix("claude/")))
            return nil
        }
        guard let first = words.first, Int(first).map({ $0 >= 0 }) == true else { return nil }
        let values = words.count < 2 ? [] : words[1].split(separator: " ").map { Double($0) }
        guard values.isEmpty || values.count == 3 && values.allSatisfy({ $0.map { (0...100).contains($0) } == true }) else { return nil }
        isSilent = false
        times = (times + [Int((seconds * 1000).rounded())]).suffix(3)
        if times.count > 1 { isFar = distance > (isFar ? 300 : 400) && times.filter { $0 > 300 }.count > 1 }
        guard !values.isEmpty else { return nil }

        let level: [Cause: Double] = [.disk: values[0]!, .processor: values[1]!, .memory: values[2]!]
        var now: Cause?; if case .busy(let c, _)? = busy { now = c }
        let worst = Cause.allCases.first { level[$0]! >= ($0 == now ? Self.limits($0).until : Self.limits($0).from) }
        guard let worst else { busy = nil; asking = nil; return nil }
        sinceAsked += 1
        // It may be someone else by now.
        guard worst != (asking ?? now) || sinceAsked >= 4 else { return nil }
        asking = worst; sinceAsked = 0
        return "who " + worst.rawValue
    }

    /// Nothing has come back for so many seconds.
    public mutating func waits(_ seconds: Double) { if seconds > 4 { isSilent = true } }

    private static func name(_ text: Substring, isClaudes: Bool) -> String? {
        let name = plain(String(text), limit: 40)
        guard !name.isEmpty else { return nil }
        let isProgram = name == "claude" || name == "MainThread" || name.wholeMatch(of: /\d+\.\d+\.\d+/) != nil
        if isClaudes { return isProgram ? "Claude" : "Claude’s \(name)" }
        return name == "MainThread" ? "node" : name
    }
}

extension Pulse.Trouble {
    /// For the line at the top.
    public var words: String {
        switch self {
        case .silent: "No answer right now"
        case .far: "Slow connection, " + short
        case .busy(.memory, _): "Slow: memory is nearly full"
        case .busy(let what, let name?): "Slow: \(name) keeps the \(what == .disk ? "disk" : "CPU") busy"
        case .busy(let what, nil): "Slow: the \(what == .disk ? "disk" : "CPU") is busy"
        }
    }
    /// The same where there is little room.
    public var short: String {
        switch self {
        case .silent: "No answer"
        case .far(let ms): ms < 1000 ? "\(ms) ms" : String(format: "%.1f s", Double(ms) / 1000)
        case .busy(.memory, _): "Memory full"
        case .busy(.disk, _): "Disk busy"
        case .busy(.processor, _): "CPU busy"
        }
    }
    /// When the pointer rests on it.
    public func more(on machine: String) -> String {
        switch self {
        case .silent: "\(machine) hasn’t answered for some seconds. If the connection is gone, Linger makes a new one by itself."
        case .far: "What you type takes that long to show up. It is the way to \(machine), not the machine itself."
        case .busy(.memory, let name): "Programs on \(machine) have to wait for memory." + (name.map { " \($0) uses the most." } ?? "")
        case .busy(let what, _): "Everything on \(machine) that needs the \(what == .disk ? "disk" : "CPU") has to wait. The connection is fine."
        }
    }
}

extension MachineScript {
    /// Stays there while someone looks, and only reads. For every line it gets, it answers how much programs there had to wait for the disk, the processor and the memory.
    /// `who`: which program is the reason, and whether Claude has started it. It takes next to nothing, because nothing new is started for an answer. It ends with the connection.
    public static func pulse(proc: String = "/proc") -> String {
        wrap("""
        R="$1"; P="$R/pressure"; [ -r "$P/io" ] || P=; \
        each() { for d in "$R"/[0-9]*; do v=0; \
        if [ "$K" = disk ]; then while read -r k n; do case "$k" in read_bytes:|write_bytes:) v=$((v+n));; esac; done < "$d/io"; \
        else l=; read -r l < "$d/stat"; l=${l##*) }; set -- $l; [ $# -gt 21 ] || continue; if [ "$K" = memory ]; then v=${22}; else v=$((${12}+${13})); fi; fi; \
        echo "${d##*/} $v"; done; }; \
        who() { A=; [ "$K" = memory ] || { A=$(each); sleep 1; }; B=$(each); \
        q=$(printf "%s\\n" "$A" - "$B" | awk -v m="$M" '$1 == "-" { b = 1; next } !b { a[$1] = $2; next } $2 - a[$1] > m { m = $2 - a[$1]; p = $1 } END { print p }'); \
        n=; c=; i=0; while [ -n "$q" ] && [ "$q" -gt 1 ] && [ $i -lt 20 ]; do m=; read -r m < "$R/$q/comm"; [ -n "$n" ] || n=$m; [ "$m" = claude ] && c=claude; \
        l=; read -r l < "$R/$q/stat"; l=${l##*) }; set -- $l; q=$2; i=$((i+1)); done; echo "who $c/$n"; }; \
        while read -r a; do case "$a" in \
        "who "*) K=${a#who }; case $K in disk) M=1000000;; processor) M=10;; *) M=0;; esac; who;; \
        *) if [ -n "$P" ]; then for k in io cpu memory; do v=; read -r x v y < "$P/$k"; a="$a ${v#avg10=}"; done; fi; echo "$a";; \
        esac; done 2>/dev/null
        """, [proc])
    }
}
