import AppKit
import LingerCore
import Testing
@testable import Linger

/// How long the grid takes for one picture. Only with LINGER_SPEED=1, and only worth something in an optimised build:
/// swift test -c release -Xswiftc -enable-testing --filter BrowserSpeed
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LINGER_SPEED"] != nil && LivePostgres.isInstalled)) struct BrowserSpeed {
    @Test func aWideTable() async {
        let name = LivePostgres.shopOfItsOwn(); _ = LivePostgres.psql(name, "create table wide as select i as id, " + (1...80).map { "case when i % 7 = \($0 % 7) then null else md5((i * \($0))::text) end as c\($0)" }.joined(separator: ", ") + ", repeat('long text ', 5000) as big, jsonb_build_object('a', i, 'b', repeat('x', 3000)) as doc from generate_series(1, 4000) i; alter table wide add primary key (id); analyze wide")
        let r = Rig(); defer { r.end() }; r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \(name)\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev"); #expect(await r.wait { b.phase == .open })
        let clock = ContinuousClock(); var said: [String] = []; func ms(_ d: Duration) -> Double { Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000 }
        let opened = clock.now; b.go(to: b.catalog!.find(schema: nil, name: "wide")!); #expect(await r.wait { !b.isBusy && !b.page.rows.isEmpty }); said.append("open \(Int(ms(clock.now - opened))) ms")
        for _ in 0..<9 { b.more(); #expect(await r.wait { !b.isBusy }) }; #expect(b.page.rows.count == 2000)
        let grid = r.main.browserView.grid, rows = grid.rows, clip = rows.enclosingScrollView!.contentView, image = grid.bitmapImageRepForCachingDisplay(in: grid.bounds)!; r.window.contentView!.layoutSubtreeIfNeeded()
        func time(_ what: String, _ n: Int, _ step: (Int) -> Void) { var all: [Double] = []; for i in 0..<n { let t = clock.now; step(i); all.append(ms(clock.now - t)) }; all.sort(); said.append(String(format: "%@ %.2f ms, slowest %.2f", what, all[n / 2], all[n - 1])) }
        grid.cacheDisplay(in: grid.bounds, to: image)
        time("whole grid", 60) { _ in grid.cacheDisplay(in: grid.bounds, to: image) }
        time("scroll down and draw", 120) { i in clip.scroll(to: NSPoint(x: 0, y: Double(i) * 97)); rows.enclosingScrollView!.reflectScrolledClipView(clip); grid.cacheDisplay(in: grid.bounds, to: image) }
        time("scroll sideways and draw", 60) { i in clip.scroll(to: NSPoint(x: Double(i) * 151, y: 9000)); rows.enclosingScrollView!.reflectScrolledClipView(clip); grid.cacheDisplay(in: grid.bounds, to: image) }
        r.window.makeFirstResponder(rows); b.page.cursor = GridPlace(row: 300, column: 3); await r.pause(0.1)
        time("arrow key and draw", 100) { _ in r.key("\u{F701}", 125); grid.cacheDisplay(in: grid.bounds, to: image) }
        b.showsDetails = true; await r.pause(0.3); time("arrow key with details", 60) { _ in r.key("\u{F701}", 125); r.window.contentView!.layoutSubtreeIfNeeded() }
        b.showsDetails = false; for i in 0..<200 { b.change(row: 100 + i * 5, column: 3 + i % 20, to: "new \(i)") }; #expect(b.unsaved == 200); await r.pause(0.2)
        time("with 200 changes: draw", 60) { _ in grid.cacheDisplay(in: grid.bounds, to: image) }
        time("arrow key", 60) { _ in r.key("\u{F701}", 125); r.window.contentView!.layoutSubtreeIfNeeded(); grid.cacheDisplay(in: grid.bounds, to: image) }
        time("one change more", 60) { i in b.change(row: 1200 + i, column: 5, to: "x\(i)"); r.window.contentView!.layoutSubtreeIfNeeded(); grid.cacheDisplay(in: grid.bounds, to: image) }
        time("take one back", 60) { _ in b.takeBackLast(); r.window.contentView!.layoutSubtreeIfNeeded(); grid.cacheDisplay(in: grid.bounds, to: image) }
        b.takeBack(); time("all 2000 rows deleted", 10) { i in if i % 2 == 0 { b.deleteRows(0...1999) } else { b.takeBackLast() }; r.window.contentView!.layoutSubtreeIfNeeded(); grid.cacheDisplay(in: grid.bounds, to: image) }
        print("SPEED " + said.joined(separator: "; "))
    }
}
