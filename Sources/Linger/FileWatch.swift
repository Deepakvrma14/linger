import Foundation

/// Says when one of these files or folders changes, is replaced or goes. It doesn't ask for that again and again, so nothing runs as long as nothing happens.
@MainActor final class FileWatch {
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var planned: DispatchWorkItem?
    private let onChange: () -> Void
    init(_ onChange: @escaping () -> Void) { self.onChange = onChange }

    /// From now on it is about these. What isn't there yet is noticed by its folder. True when there is one among them that wasn't watched before: it can have changed since someone read it.
    func look(at places: [String]) -> Bool {
        let wanted = Set(places); var isMore = false
        for (p, s) in sources where !wanted.contains(p) { s.cancel(); sources[p] = nil }
        for p in wanted where sources[p] == nil {
            let file = open(p, O_EVTONLY | O_CLOEXEC); guard file >= 0 else { continue }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file, eventMask: [.write, .extend, .rename, .delete], queue: .main)
            s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.changed(p) } }
            s.setCancelHandler { close(file) }
            sources[p] = s; s.resume(); isMore = true
        }
        return isMore
    }
    private func changed(_ place: String) {
        // Many editors put another file in its place. That one has to be watched from now on.
        if let s = sources[place], !s.data.isDisjoint(with: [.rename, .delete]) { s.cancel(); sources[place] = nil }
        // Something is often written in several steps.
        planned?.cancel(); let work = DispatchWorkItem { [weak self] in self?.onChange() }
        planned = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
    isolated deinit { for s in sources.values { s.cancel() } }
}
