import AppKit
import LingerCore
import Testing
@testable import Linger

/// The same with clicks and keys, as someone does it.
extension Windows {
@MainActor @Suite(.serialized, .enabled(if: LivePostgres.isInstalled)) struct BrowserViewTests {
    private let r = Rig()
    private var b: Browser { r.model.databases.shown! }
    private var v: BrowserView { r.main.browserView }
    private var grid: GridView { v.grid }
    private func start(_ databases: [String: String] = ["dev": "shop", "prod": "shop"], _ name: String = "dev", table: String? = "users") async {
        r.home.write("config/databases.conf", databases.sorted { $0.key < $1.key }.map { "[\($0.key)]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \($0.value)\n" }.joined(separator: "\n")); r.model.databases.refresh(); r.model.databases.browse(name); #expect(await r.wait { b.phase == .open }, "\(b.phase)")
        if let table { b.go(to: b.catalog!.find(schema: nil, name: table)!) }; await settle()
    }
    /// Until everything is there, also on screen.
    private func settle() async { #expect(await r.wait { !b.isBusy }); await r.pause(0.05); r.window.contentView!.layoutSubtreeIfNeeded() }
    private func mouse(_ view: NSView, _ p: NSPoint, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1, drag: NSPoint? = nil) {
        func event(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent { NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: flags, timestamp: 0, windowNumber: r.window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)! }
        view.mouseDown(with: event(.leftMouseDown, p)); if let drag { view.mouseDragged(with: event(.leftMouseDragged, drag)); view.mouseUp(with: event(.leftMouseUp, drag)) } else { view.mouseUp(with: event(.leftMouseUp, p)) }
    }
    private func column(_ name: String) -> Int { b.page.columns.firstIndex { $0.name == name }! }
    /// Somewhere in the left of a cell.
    private func spot(_ row: Int, _ name: String) -> NSPoint { let c = grid.rect(GridPlace(row: row, column: column(name))); return NSPoint(x: c.minX + 15, y: c.midY) }
    private func head(_ name: String, _ x: Double = 15) -> NSPoint { NSPoint(x: grid.edges[column(name)] + x, y: 12) }
    private let down: UInt16 = 125, up: UInt16 = 126, right: UInt16 = 124
    private func arrow(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) { r.key([125: "\u{F701}", 126: "\u{F700}", 124: "\u{F703}", 123: "\u{F702}"][code]!, code, flags) }
    private func press(_ s: String) async { await r.press(s) }

    @Test func liesOverTheTerminalsWhileItsTabIsOpen() async {
        defer { r.end() }; let id = r.here; #expect(await r.ready(id)); await start(table: nil)
        #expect(!v.isHidden && r.model.showsDatabase && r.model.tab == .databases && r.model.frontController == nil); #expect(await r.wait { (r.window.firstResponder as? NSView)?.isDescendant(of: r.main.sidebarView) == true }, "nothing is shown yet, so finding a table comes first")
        await press("user"); await r.pause(0.1); r.key("\r", 36); #expect(await r.wait { b.page.table?.name == "users" }, "\(b.sql)"); await settle(); #expect(await r.wait { r.window.firstResponder === grid.rows })
        r.model.tab = .terminals; #expect(v.isHidden && r.focus == id && !r.model.showsDatabase); r.model.tab = .databases; #expect(!v.isHidden && r.window.firstResponder === grid.rows)
        r.model.select(id); #expect(v.isHidden && r.focus == id && r.model.tab == .terminals); r.model.databases.browse("dev"); #expect(!v.isHidden && b.page.table?.name == "users"); r.model.closeFront(); #expect(v.isHidden && r.model.workspace.terminals.count == 1, "⌘W leads back and closes nothing")
    }
    private var view: NSPoint { grid.scroll.contentView.bounds.origin }
    private func scroll(to p: NSPoint) { grid.scroll.contentView.scroll(to: p); grid.scroll.reflectScrolledClipView(grid.scroll.contentView) }
    @Test func aWiderColumnShowsMore() async {
        defer { r.end() }; await start(); b.page.widths["email"] = 90; b.reload(); await settle(); #expect(!r.words(in: grid).joined().contains("ben.meyer1@example.com"))
        b.page.widths["email"] = 260; await r.pause(0.1); #expect(r.words(in: grid).joined().contains("ben.meyer1@example.com"), "\(r.words(in: grid).filter { $0.contains("ben") })")
    }
    @Test func staysWhereYouAre() async {
        defer { r.end() }; await start(); scroll(to: NSPoint(x: 320, y: 2600)); await r.pause(0.05); b.sort(by: "mood"); await settle(); #expect(view == NSPoint(x: 320, y: 0), "the column just clicked stays in view, \(view)")
        scroll(to: NSPoint(x: 320, y: 2600)); await r.pause(0.05); b.go(to: b.catalog!.find(schema: nil, name: "products")!); await settle(); #expect(view == .zero && b.page.rows.count == 60, "a new table starts at its beginning, \(view)"); b.goBack(); await settle(); #expect(view == NSPoint(x: 320, y: 2600), "and going back leads to where you were, \(view)")
    }
    @Test func lettersAreNotLostWhileItSearches() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own]); v.focusSearch(); #expect(await r.wait { r.window.firstResponder is NSText })
        let isLocked = Task.detached { LivePostgres.psql(own, "begin; lock table users in access exclusive mode; select pg_sleep(0.9); commit") }; await r.pause(0.3)
        await press("me"); #expect(await r.wait { b.isBusy }); await press("y"); _ = await isLocked.value; #expect(await r.wait { b.page.look?.search == "me" }, "the first answer comes while someone goes on writing"); #expect(await r.wait { b.page.look?.search == "mey" && !b.isBusy }, "\(String(describing: b.page.look?.search)), the keyboard is at \(String(describing: r.window.firstResponder)), \(b.phase), \(v.tools.isHidden), \(String(describing: b.problem))"); #expect((r.window.firstResponder as? NSText)?.string == "mey")
        b.goBack(); #expect(await r.wait { (r.window.firstResponder as? NSText)?.string != "mey" }, "what is shown and what stands there are the same")
    }
    @Test func whatYouWroteIsNeverLost() async {
        defer { r.end() }; await start(); let written = "select id, name\nfrom users\nwhere plan = 'pro'"
        r.window.makeFirstResponder(v.field.text); b.sql = written; b.takeBack(); #expect(b.sql == b.page.sql); b.earlier(); #expect(b.sql == written, "Esc, \(b.sql)"); b.run(); await settle(); #expect(b.page.look == nil && b.page.columns.count == 2 || b.page.look != nil)
        b.sql = "select 42 as answer"; b.run(); await settle(); b.sql = written + " and age > 30"; b.reload(); await settle(); #expect(b.sql == "select 42 as answer"); b.earlier(); #expect(b.sql == written + " and age > 30", "⌘R, \(b.sql)")
        b.takeBack(); let count = b.database.map { _ in r.model.databases.memory("dev").history.count } ?? 0; b.go(to: b.catalog!.find(schema: nil, name: "users")!); await settle(); b.change(row: 0, column: 2, to: "7"); #expect(b.isDraft); b.takeBack(); #expect(r.model.databases.memory("dev").history.count == count, "only what was written by hand")
    }
    private func atTheSide() -> String { r.window.contentView!.layoutSubtreeIfNeeded(); return r.words(in: r.main.sidebarView).joined(separator: " ") }
    @Test func choosesOneOfManyDatabases() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn("ashop"), d = r.model.databases
        r.home.write("config/databases.conf", ["dev", "prod"].map { "[\($0)]\nhost = \(LivePostgres.folder)\nuser = me\n" }.joined(separator: "\n")); d.refresh(); d.browse("dev"); #expect(await r.wait { b.phase == .open }); await settle()
        #expect(await r.wait { atTheSide().contains(own) && atTheSide().contains("Find a database") }, "\(atTheSide())"); #expect(r.words(in: v).joined(separator: " ").contains("databases, signed in as me"), "\(r.words(in: v))")
        #expect(await r.wait { (r.window.firstResponder as? NSView)?.isDescendant(of: r.main.sidebarView) == true }); await press(own); await r.pause(0.1); r.key("\r", 36); #expect(await r.wait { d.shown?.name == "dev/" + own && b.phase == .open && !b.isBusy }, "\(String(describing: d.shown?.name))")
        #expect(await r.wait { atTheSide().contains("order_items") && atTheSide().contains(own) && atTheSide().contains("Find a table") }, "\(atTheSide())")
        d.choosesDatabase = true; #expect(await r.wait { atTheSide().contains("Find a database") && atTheSide().contains("shop") && !atTheSide().contains("order_items") }, "\(atTheSide())"); await r.pause(0.1); r.key("\u{1b}", 53); #expect(await r.wait { !d.choosesDatabase && atTheSide().contains("order_items") })
        b.go(to: b.catalog!.find(schema: nil, name: "users")!); await settle(); d.choosesDatabase = true; #expect(await r.wait { (r.window.firstResponder as? NSView)?.isDescendant(of: r.main.sidebarView) == true }); r.key("\r", 36); #expect(d.choosesDatabase, "nothing is chosen yet")
        await press("shop"); await r.pause(0.1); arrow(down); arrow(up); r.key("\r", 36); #expect(await r.wait { d.shown?.name == "dev/shop" && b.phase == .open && !b.isBusy }, "\(String(describing: d.shown?.name))"); #expect(!d.choosesDatabase && b.page.table?.name == "users", "the same table as before")
    }
    @Test func aChatThatNeedsYouIsHeardOfHere() async {
        defer { r.end() }; let id = r.here; _ = await r.ready(id); await start()
        await r.chat("a", in: id, #"[{"do":"ask","cmd":"rm x"}]"#); #expect(await r.asks(id)); #expect(await r.wait { if case .needsYou(let t, _, _, _) = r.model.line { t.id == id } else { false } }, "its terminal is the chosen one, but nobody can see it"); r.model.jump(); #expect(v.isHidden && r.focus == id)
    }
    @Test func choosesWithTheMouse() async {
        defer { r.end() }; await start(); mouse(grid.rows, spot(3, "email")); #expect(b.page.cursor == GridPlace(row: 3, column: 1) && b.page.anchor == nil)
        mouse(grid.rows, spot(5, "name"), .shift); #expect(grid.chosen?.rows == 3...5 && grid.chosen?.columns == 1...2); mouse(grid.rows, spot(1, "id"), drag: spot(4, "name")); #expect(grid.chosen?.rows == 1...4 && grid.chosen?.columns == 0...2)
        mouse(grid.gutter, NSPoint(x: 10, y: grid.rect(GridPlace(row: 2, column: 0)).midY)); #expect(grid.chosen?.rows == 2...2 && grid.chosen?.columns == 0...(b.page.columns.count - 1)); mouse(grid.rows, NSPoint(x: 5, y: 5)); #expect(b.page.cursor == GridPlace(row: 0, column: 0) && b.page.anchor == nil)
    }
    @Test func namesOnTopSortAndResize() async {
        defer { r.end() }; await start(); mouse(grid.header, head("email")); await settle(); #expect(b.sql == "select * from users order by email"); mouse(grid.header, head("email")); await settle(); #expect(b.sql == "select * from users order by email desc")
        let w = grid.edges[2] - grid.edges[1], edge = NSPoint(x: grid.edges[2], y: 10); mouse(grid.header, edge, drag: NSPoint(x: edge.x + 60, y: 10)); await r.pause(0.05); #expect(abs(grid.edges[2] - grid.edges[1] - w - 60) < 1.5 && b.sql == "select * from users order by email desc", "pulling at an edge sorts nothing"); let wide = grid.edges[2] - grid.edges[1]
        b.reload(); await settle(); #expect(grid.edges[2] - grid.edges[1] == wide); b.sort(by: "id"); await settle(); #expect(grid.edges[2] - grid.edges[1] == wide, "it stays as it was pulled")
        let menu = grid.header.menu(for: NSEvent.mouseEvent(with: .rightMouseDown, location: grid.header.convert(head("age"), to: nil), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)!; #expect(menu.items.map(\.title) == ["Smallest First", "Largest First", "", "Filter…", "", "Copy Name", "Fit to Its Contents"]); menu.performActionForItem(at: 1); await settle(); #expect(b.sql == "select * from users order by age desc nulls last")
    }
    @Test func arrowsLeadToLinkedRows() async {
        defer { r.end() }; await start(table: "orders"); let at = GridPlace(row: 2, column: column("user_id")), who = b.page.rows[2][at.column]!, cell = grid.rect(at)
        mouse(grid.rows, NSPoint(x: cell.minX + 12, y: cell.midY)); #expect(b.page.cursor == at && !b.isBusy, "a click next to it only chooses"); mouse(grid.rows, NSPoint(x: cell.maxX - 10, y: cell.midY)); await settle(); #expect(b.sql == "select * from users where id = \(who)" && b.showsDetails && !v.details.isHidden)
        r.main.window.makeFirstResponder(v.field.text); b.goBack(); #expect(await r.wait { r.window.firstResponder === grid.rows } && b.page.cursor == at); mouse(grid.rows, NSPoint(x: cell.minX + 12, y: cell.midY), .command); await settle(); #expect(b.page.table?.name == "users")
    }
    @Test func goesAroundWithKeys() async {
        defer { r.end() }; await start(); r.window.makeFirstResponder(grid.rows); arrow(down); #expect(b.page.cursor == GridPlace(row: 0, column: 0), "the first key finds the first cell")
        arrow(down); arrow(down); arrow(right); #expect(b.page.cursor == GridPlace(row: 2, column: 1)); arrow(down, .shift); arrow(right, .shift); #expect(grid.chosen?.rows == 2...3 && grid.chosen?.columns == 1...2); arrow(up); #expect(b.page.cursor == GridPlace(row: 2, column: 2) && b.page.anchor == nil)
        grid.rows.copy(nil); #expect(EngineView.clipboard.string(forType: .string) == b.page.rows[2][2]); arrow(right, .shift); grid.copyChosen(.names); #expect(EngineView.clipboard.string(forType: .string) == "name\tstatus\n\(b.page.rows[2][2]!)\t\(b.page.rows[2][3]!)"); #expect(r.model.hasCopied == "browser")
        r.key(" ", 49); #expect(b.showsDetails); await r.pause(0.05); #expect(!v.details.isHidden); r.key("\u{1b}", 53); #expect(b.page.anchor == nil && b.showsDetails); r.key("\u{1b}", 53); #expect(!b.showsDetails)
        arrow(down, .command); #expect(b.page.cursor?.row == 199); await r.pause(0.1); #expect(await r.wait { b.page.rows.count > 200 }, "the end is never the end while there are more"); arrow(up, .command); arrow(up); #expect(r.window.firstResponder === v.field.text, "up from the first row is the line"); arrow(down); #expect(r.window.firstResponder === grid.rows)
    }
    @Test func changesAValueInPlace() async {
        defer { r.end() }; let name = LivePostgres.shopOfItsOwn(); await start(["dev": name]); mouse(grid.rows, spot(1, "name"), clicks: 2); let e = grid.editor; #expect(e?.text == b.page.rows[1][2] && r.window.firstResponder !== grid.rows)
        e?.text = "Zoë O'Hara"; r.key("\r", 36); await r.pause(0.05); #expect(b.sql == "update users set name = 'Zoë O''Hara' where id = 2" && grid.editor == nil && r.window.firstResponder === v.field.text, "\(b.sql)"); #expect(r.words(in: grid).contains { $0.contains("O'Hara") }, "what it will be is shown at once")
        r.key("\r", 36); await settle(); #expect(await r.wait { b.page.rows[1][2] == "Zoë O'Hara" && r.window.firstResponder === grid.rows } && LivePostgres.psql(name, "select name from users where id = 2") == "Zoë O'Hara", "\(String(describing: b.problem))"); #expect(b.page.cursor == GridPlace(row: 1, column: 2))
        mouse(grid.rows, spot(1, "name"), clicks: 2); r.key("\u{1b}", 53); #expect(grid.editor == nil && !b.isDraft && r.window.firstResponder === grid.rows); mouse(grid.rows, spot(1, "name"), clicks: 2); grid.editor?.text = "x"; r.key("\r", 36); await r.pause(0.05); r.key("\u{1b}", 53); #expect(!b.isDraft && b.pending == nil && r.window.firstResponder === grid.rows)
        // Where there are only a few values, they are offered.
        var offered: [String] = []; grid.onMenu = { offered = $0.items.map(\.title); $0.performActionForItem(at: 1) }; b.page.cursor = GridPlace(row: 1, column: column("mood")); r.key("\r", 36); #expect(offered == ["happy", "angry", "calm", "", "null"] || offered.count == 5, "\(offered)"); #expect(b.sql.hasPrefix("update users set mood = '"), "\(b.sql)"); b.takeBack()
        b.page.cursor = GridPlace(row: 1, column: column("is_active")); grid.edit(); #expect(offered == ["true", "false"] && b.sql == "update users set is_active = false where id = 2", "\(b.sql)"); b.takeBack()
        b.page.cursor = GridPlace(row: 1, column: column("settings")); grid.onMenu = nil; grid.edit(); #expect(grid.editor?.text.contains("\n  \"") == true, "json is laid out"); r.key("\r", 36); await r.pause(0.05); #expect(!b.isDraft, "laying it out is no change")
    }
    @Test func productionOffersNoChanges() async {
        defer { r.end() }; await start(["prod": "shop"], "prod"); mouse(grid.rows, spot(1, "name"), clicks: 2); #expect(grid.editor == nil && b.showsDetails, "there is only looking"); let titles = grid.menu(for: GridPlace(row: 1, column: 2))!.items.map(\.title); #expect(!titles.contains { $0.contains("Change") || $0.contains("Delete") || $0.contains("Null") && $0.contains("Set") }, "\(titles)")
        #expect(r.words(in: r.main.topLineView).joined(separator: " ").contains("Read-only"))
    }
    @Test func aCellOffersWhatFitsIt() async {
        defer { r.end() }; await start(); func titles(_ row: Int, _ name: String) -> [String] { b.page.cursor = GridPlace(row: row, column: column(name)); b.page.anchor = nil; return grid.menu(for: b.page.cursor!)!.items.map(\.title) }
        #expect(titles(0, "status") == ["Copy", "Copy as JSON", "Copy as Insert", "", "Only “active”", "Without “active”", "", "Change…", "Duplicate Row…", "Delete Row…", "Show Details"]); #expect(titles(0, "created_at").contains("Only This Day") && titles(0, "age").contains("This or More")); #expect(titles(2, "plan").contains("Only Where It Is Not Null") && !titles(2, "plan").contains("Set to Null"))
        let day = String(b.page.rows[0][column("created_at")]!.prefix(10)); _ = titles(0, "created_at"); let m = grid.menu(for: b.page.cursor!)!; m.performActionForItem(at: m.indexOfItem(withTitle: "Only This Day")); await settle(); #expect(b.sql == "select * from users where created_at >= '\(day)' and created_at < '\(dayAfter(day)!)' order by created_at desc", "\(b.sql)")
    }
    @Test func writesSQLWithHelp() async {
        defer { r.end() }; await start(); #expect(await r.wait { !b.columnNames.isEmpty }); r.window.makeFirstResponder(v.field.text); v.field.text.selectAll(nil);
        await press("select * from us"); #expect(await r.wait { v.field.listed.first == "users" }, "\(v.field.listed)"); r.key("\t", 48); #expect(b.sql == "select * from users" && v.field.listed.isEmpty); await press(" where st"); #expect(await r.wait { v.field.listed == ["status"] }, "\(v.field.listed)"); r.key("\u{1b}", 53); #expect(v.field.listed.isEmpty && b.sql == "select * from users where st", "the first Esc only puts the list away")
        await press("atus = 'fai"); #expect(await r.wait { v.field.listed == ["'failed'"] }, "\(v.field.listed)"); arrow(down); r.key("\r", 36); #expect(b.sql == "select * from users where status = 'failed'" && !b.isBusy, "Return takes what is chosen, and runs nothing yet"); r.key("\r", 36); await settle(); #expect(b.page.look?.conditions == [.test("status", .is, "failed")] && b.page.rows.count == 70, "\(b.sql)"); #expect(r.window.firstResponder === v.field.text, "whoever writes goes on writing")
        await press("x"); arrow(up); #expect(b.isRecalled && b.sql == "select * from users where status = 'failed'", "\(b.sql)"); arrow(down); #expect(b.sql == b.page.sql + "x"); arrow(up); r.key("\u{1b}", 53); await r.pause(0.05); #expect(b.sql == b.page.sql && r.window.firstResponder === grid.rows)
    }
    @Test func growsWithWhatIsWritten() async {
        defer { r.end() }; await start(); let one = v.field.height; b.sql = "select 1\nfrom users\nwhere id = 1"; await r.pause(0.1); v.layoutSubtreeIfNeeded(); #expect(v.field.height > one + 25 && v.field.frame.height == v.field.height); b.sql = (0..<60).map { "-- \($0)" }.joined(separator: "\n"); await r.pause(0.1); v.layoutSubtreeIfNeeded(); #expect(v.field.height < 230 && grid.frame.height > 200, "never all of the window"); b.takeBack(); await r.pause(0.1); #expect(v.field.height == one)
    }
    @Test func everythingCanBeRead() async {
        defer { r.end() }; await start(); let words = r.words(in: grid).joined(separator: " "); #expect(words.contains("ben.meyer1@example.com") && words.contains("active") && words.contains("null") && words.contains("status"), "\(words)")
        b.page.cursor = GridPlace(row: 1, column: 1); b.showsDetails = true; await r.pause(0.2); let d = r.words(in: v.details).joined(separator: " "); #expect(d.contains("chitra.iyer2@example.com") && d.contains("seats"), "\(d)"); b.page.showsStructure = true; await r.pause(0.1); v.layoutSubtreeIfNeeded(); #expect(grid.isHidden && v.details.isHidden)
        #expect(r.words(in: r.main.sidebarView).joined(separator: " ").contains("order_items"))
    }
    @Test func menusFollowWhatIsInFront() async {
        defer { r.end() }; await start(["dev": "shop", "prod": "shop", "staging": "shop"]); let app = AppDelegate(); app.use(r.model, r.main); let bar = Menus.make(app), items = bar.items.flatMap { $0.submenu?.items ?? [] }
        let keys = items.filter { !$0.keyEquivalent.isEmpty }.map { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }; #expect(Set(keys).count == keys.count, "two items with one key get in each other's way")
        func item(_ a: Selector) -> NSMenuItem { items.first { $0.action == a }! }; func isOn(_ a: Selector) -> Bool { app.validateMenuItem(item(a)) }
        #expect(isOn(#selector(AppDelegate.compose)) && item(#selector(AppDelegate.compose)).title == "Write SQL" && isOn(#selector(AppDelegate.reloadRows)) && isOn(#selector(AppDelegate.goBack)) == b.canGoBack); app.compose(); #expect(r.window.firstResponder === v.field.text)
        app.toggleDetails(); #expect(b.showsDetails); _ = isOn(#selector(AppDelegate.toggleDetails)); #expect(item(#selector(AppDelegate.toggleDetails)).title == "Hide Details"); app.find(); #expect(await r.wait { (r.window.firstResponder as? NSView)?.isDescendant(of: v.tools) == true }); await press("asha"); #expect(await r.wait { b.page.look?.search == "asha" && !b.isBusy }); #expect((r.window.firstResponder as? NSView)?.isDescendant(of: v.tools) == true, "typing goes on")
        app.nextTerminal(); #expect(b.name == "prod" && b.page.look?.search == nil || b.name == "prod"); #expect(await r.wait { !b.isBusy && b.page.look?.search == "asha" }, "the same rows there"); app.previousTerminal(); #expect(b.name == "dev"); app.showDatabases(); #expect(!r.model.showsDatabase && !isOn(#selector(AppDelegate.reloadRows)) && isOn(#selector(AppDelegate.compose)) && item(#selector(AppDelegate.compose)).title == "Line Up a Message…"); app.showDatabases(); #expect(r.model.showsDatabase)
    }
    @Test func theTerminalIsAClickAwayAndSoIsTheWayBack() async {
        defer { r.end() }; await start(); let app = AppDelegate(); app.use(r.model, r.main); app.databaseInTerminal(); #expect(!r.model.showsDatabase && r.model.selected?.database == "dev" && v.isHidden); await r.pause(0.2); #expect(r.words(in: r.main.topLineView).joined(separator: " ").contains("Tables"))
        app.showDatabases(); #expect(r.model.showsDatabase && b.page.table?.name == "users")
    }
    @Test func aSmallWindowStillSaysWhichTable() async {
        defer { r.end() }; await start(); r.window.setContentSize(NSSize(width: 700, height: 480)); await r.pause(0.3); #expect(r.words(in: v.tools).joined(separator: " ").contains("users"), "\(r.words(in: v.tools))")
    }
    @Test func goAnywhereFindsTables() async {
        defer { r.end() }; await start(table: nil); r.model.showPalette(); r.model.query = "order_it"; #expect(r.model.found.first?.title == "order_items" && r.model.found.first?.detail == "dev, 3k rows", "\(r.model.found.prefix(3).map { $0.title + " " + $0.detail })"); r.model.go(to: r.model.found[0]); await settle(); #expect(b.page.table?.name == "order_items" && r.model.showsDatabase && r.model.panel == nil)
        r.model.tab = .terminals; r.model.showPalette(); r.model.query = "dev"; #expect(r.model.found.contains { $0.title == "dev" && $0.verb == "Look Inside" } && r.model.found.contains { $0.title == "psql dev" })
    }
    @Test func emptyAndGoneAreSaid() async {
        defer { r.end() }; await start(table: "empty"); await r.pause(0.1); #expect(r.words(in: v).joined(separator: " ").contains("This table is empty")); b.go(to: b.catalog!.find(schema: nil, name: "users")!); await settle(); b.search("nobody is called this"); await settle(); await r.pause(0.1); #expect(r.words(in: v).joined(separator: " ").contains("No rows like that"))
        b.clearConditions(); await settle(); #expect(b.page.rows.count == 200); r.home.write("config/databases.conf", "[dev]\nhost = /nowhere\n"); r.model.databases.refresh(); b.leave(); #expect(v.isHidden && !r.model.showsDatabase); r.model.databases.browse("dev"); #expect(await r.wait { if case .failed = b.phase { true } else { false } }); await r.pause(0.1); #expect(r.words(in: v).joined(separator: " ").contains("Try Again"))
    }
}
}
