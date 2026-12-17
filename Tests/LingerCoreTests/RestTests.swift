import Foundation
import Testing
@testable import LingerCore

@Suite(.serialized) struct RestTests {
    /// Output arrives on its own thread, at any moment, also right while someone asks how long it has been quiet.
    @Test func canBeAskedWhileOutputPoursIn() {
        let rest = Rest(), answers = Answers()
        // Before anything has come in, it has been quiet for as long as the Mac has been running.
        rest.touch()
        DispatchQueue.concurrentPerform(iterations: 4) { i in
            for _ in 0..<400_000 { if i % 2 == 0 { rest.touch() } else { answers.note(rest.quiet) } }
        }
        #expect(answers.least >= 0 && answers.most < 5, "\(answers.least) … \(answers.most) s")
    }

    @Test @MainActor func saysSoOnceWhenItIsQuiet() async throws {
        let rest = Rest(after: 0.5); var times = 0, longest = 0.0
        rest.onRest = { times += 1 }
        func wait(for n: Int) async throws { for _ in 0..<500 where times < n { try await Task.sleep(for: .milliseconds(20)) } }
        for _ in 0..<12 { rest.touch(); try await Task.sleep(for: .milliseconds(15)); longest = max(longest, rest.quiet) }
        // A busy Mac can be late with everything, and then there was a pause.
        #expect(times == 0 || longest > 0.4, "not while there is output")
        times = 0; rest.touch(); try await wait(for: 1); #expect(times == 1 && rest.quiet >= 0.5)
        try await Task.sleep(for: .milliseconds(300)); #expect(times == 1)
        rest.touch(); try await wait(for: 2); #expect(times == 2)
    }

    private final class Answers: @unchecked Sendable {
        private let lock = NSLock(); private(set) var least = Double.infinity, most = 0.0
        func note(_ v: Double) { lock.withLock { least = min(least, v); most = max(most, v) } }
    }
}
