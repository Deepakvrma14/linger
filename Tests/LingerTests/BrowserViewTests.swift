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
    @Test func pressingTwiceIsNoAnswer() async {
        defer { r.end(); Browser.readingTime = 0 }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own]); Browser.readingTime = 0.7; func now() -> String { LivePostgres.psql(own, "select name from users where id = 2") }
        b.page.cursor = GridPlace(row: 1, column: column("name")); r.key("\r", 36); grid.editor?.text = "Mine"; _ = LivePostgres.psql(own, "update users set name = 'Theirs' where id = 2"); v.saveChanges(); await settle(); #expect(b.problem?.text.contains("Theirs") == true && b.unsaved == 1)
        v.saveChanges(); await settle(); #expect(now() == "Theirs" && b.unsaved == 1 && b.problem != nil, "nobody can have read it so soon"); b.run(); await settle(); #expect(now() == "Theirs" && b.unsaved == 1); await r.pause(0.75); v.saveChanges(); await settle(); #expect(now() == "Mine" && b.unsaved == 0)
    }
    @Test func anUpdateDoesNotThrowChangesAway() async {
        defer { r.end() }; await start(); let app = AppDelegate(); app.use(r.model, r.main); #expect(app.endsAtOnce(), "there is nothing to lose")
        let other = AppDelegate(); other.use(r.model, r.main); b.page.cursor = GridPlace(row: 1, column: column("name")); grid.edit(); await press("x"); #expect(!other.endsAtOnce(), "this has to be asked"); #expect(b.unsaved == 1); #expect(other.endsAtOnce(), "whoever says it twice means it"); b.takeBack(); #expect(AppDelegate().endsAtOnce())
    }
    @Test func whatIsBeingWrittenInACellCountsWhenLeaving() async {
        defer { r.end() }; await start(); let d = r.model.databases, app = AppDelegate(); app.use(r.model, r.main); var asked: [String] = []; r.model.ask = { title, text, _, _, then in asked.append(title + " " + text); then(false) }
        #expect(app.lostByQuitting() == nil); b.page.cursor = GridPlace(row: 1, column: column("name")); grid.edit(); #expect(grid.editor?.hasKeyboard == true); await press("x")
        #expect(app.lostByQuitting() == "1 change on “dev” isn’t saved and will be lost."); #expect(b.unsaved == 1 && grid.editor == nil)
        b.takeBack(); grid.edit(); await press("y"); d.disconnect("dev"); #expect(asked.count == 1 && asked.last?.contains("1 change on “dev” isn’t saved and will be lost.") == true && d.shown != nil, "\(asked)")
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
        r.window.makeFirstResponder(v.field.text); b.sql = written; b.takeBackLast(); #expect(b.sql == b.page.sql); b.earlier(); #expect(b.sql == written, "Esc, \(b.sql)"); b.run(); await settle(); #expect(b.page.look == nil && b.page.columns.count == 2 || b.page.look != nil)
        b.sql = "select 42 as answer"; b.run(); await settle(); b.sql = written + " and age > 30"; b.reload(); await settle(); #expect(b.sql == "select 42 as answer"); b.earlier(); #expect(b.sql == written + " and age > 30", "⌘R, \(b.sql)")
        b.takeBackLast(); #expect(b.sql == b.page.sql); let count = b.database.map { _ in r.model.databases.memory("dev").history.count } ?? 0; b.go(to: b.catalog!.find(schema: nil, name: "users")!); await settle(); b.change(row: 0, column: 2, to: "7"); #expect(b.showsChanges && !b.isDraft); b.takeBack(); #expect(r.model.databases.memory("dev").history.count == count, "only what was written by hand")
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
        e?.text = "Zoë O'Hara"; r.key("\r", 36); await r.pause(0.05); #expect(b.sql == "update users set name = 'Zoë O''Hara' where id = 2" && grid.editor == nil && r.window.firstResponder === grid.rows, "the keyboard stays where the rows are, \(b.sql)"); #expect(r.words(in: grid).contains { $0.contains("O'Hara") }, "what it will be is shown at once")
        #expect(LivePostgres.psql(name, "select name from users where id = 2") == "Chitra Iyer"); v.saveChanges(); await settle(); #expect(await r.wait { b.page.rows[1][2] == "Zoë O'Hara" && r.window.firstResponder === grid.rows } && LivePostgres.psql(name, "select name from users where id = 2") == "Zoë O'Hara", "\(String(describing: b.problem))"); #expect(b.page.cursor == GridPlace(row: 1, column: 2))
        mouse(grid.rows, spot(1, "name"), clicks: 2); r.key("\u{1b}", 53); #expect(grid.editor == nil && !b.isDraft && r.window.firstResponder === grid.rows); mouse(grid.rows, spot(1, "name"), clicks: 2); grid.editor?.text = "x"; r.key("\r", 36); await r.pause(0.05); r.key("\u{1b}", 53); #expect(!b.isDraft && b.waiting.isEmpty && r.window.firstResponder === grid.rows)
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
        #expect(titles(0, "status") == ["Copy", "Copy as JSON", "Copy as Insert", "", "Only “active”", "Without “active”", "", "Change…", "Duplicate Row…", "Delete Row", "Show Details"]); #expect(titles(0, "created_at").contains("Only This Day") && titles(0, "age").contains("This or More")); #expect(titles(2, "plan").contains("Only Where It Is Not Null") && !titles(2, "plan").contains("Set to Null"))
        let day = String(b.page.rows[0][column("created_at")]!.prefix(10)); _ = titles(0, "created_at"); let m = grid.menu(for: b.page.cursor!)!; m.performActionForItem(at: m.indexOfItem(withTitle: "Only This Day")); await settle(); #expect(b.sql == "select * from users where created_at >= '\(day)' and created_at < '\(dayAfter(day)!)' order by created_at desc", "\(b.sql)")
    }
    @Test func writesSQLWithHelp() async {
        defer { r.end() }; await start(); #expect(await r.wait { !b.columnNames.isEmpty }); r.window.makeFirstResponder(v.field.text); v.field.text.selectAll(nil);
        await press("select * from us"); #expect(await r.wait { v.field.listed.first == "users" }, "\(v.field.listed)"); r.key("\t", 48); #expect(b.sql == "select * from users" && v.field.listed.isEmpty); await press(" where st"); #expect(await r.wait { v.field.listed == ["status"] }, "\(v.field.listed)"); r.key("\u{1b}", 53); #expect(v.field.listed.isEmpty && b.sql == "select * from users where st", "the first Esc only puts the list away")
        await press("atus = 'fai"); #expect(await r.wait { v.field.listed == ["'failed'"] }, "\(v.field.listed)"); arrow(down); r.key("\r", 36); #expect(b.sql == "select * from users where status = 'failed'" && !b.isBusy, "Return takes what is chosen, and runs nothing yet"); r.key("\r", 36); await settle(); #expect(b.page.look?.conditions == [.test("status", .is, "failed")] && b.page.rows.count == 70, "\(b.sql)"); #expect(r.window.firstResponder === v.field.text, "whoever writes goes on writing")
        await press("x"); arrow(up); #expect(b.isRecalled && b.sql == "select * from users where status = 'failed'", "\(b.sql)"); arrow(down); #expect(b.sql == b.page.sql + "x"); arrow(up); r.key("\u{1b}", 53); await r.pause(0.05); #expect(b.sql == b.page.sql && r.window.firstResponder === grid.rows)
    }
    @Test func growsWithWhatIsWritten() async {
        defer { r.end() }; await start(); let one = v.field.height; b.sql = "select 1\nfrom users\nwhere id = 1"; await r.pause(0.1); v.layoutSubtreeIfNeeded(); #expect(v.field.height > one + 25 && v.field.frame.height == v.field.height); b.sql = (0..<60).map { "-- \($0)" }.joined(separator: "\n"); await r.pause(0.1); v.layoutSubtreeIfNeeded(); #expect(v.field.height < 230 && grid.frame.height > 200, "never all of the window"); b.takeBackLast(); await r.pause(0.1); #expect(v.field.height == one)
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

    // MARK: Where the keyboard goes

    private let back = "\u{7f}"
    /// Whatever wants this table has to wait for a moment.
    private func slow(_ database: String, _ table: String, _ seconds: Double = 0.9) async -> Task<String, Never> { let t = Task.detached { LivePostgres.psql(database, "begin; lock table \(table) in access exclusive mode; select pg_sleep(\(seconds)); commit") }; await r.pause(0.3); return t }
    private func isWriting(in view: NSView) -> Bool { (r.window.firstResponder as? NSView)?.isDescendant(of: view) == true }
    private func table(_ name: String) -> Relation { b.catalog!.find(schema: nil, name: name)! }

    @Test func anAnswerIsNotTakenForSQL() async {
        defer { r.end() }; let id = r.here, own = LivePostgres.shopOfItsOwn(); _ = await r.ready(id); await start(["dev": own]); r.window.makeFirstResponder(v.field.text); b.sql = "insert into plain values (99)"
        await r.chat("a", in: id, #"[{"do":"ask","cmd":"rm x"}]"#); #expect(await r.asks(id)); r.model.toggleQuestion(); #expect(r.model.panel == .question); #expect(await r.wait { r.model.isArmed }); r.key("\r", 36); await r.pause(0.5)
        #expect(LivePostgres.psql(own, "select count(*) from plain") == "30" && b.sql == "insert into plain values (99)", "Return is for the question that is open"); #expect(await r.wait { !r.record(id).activity.isWaiting })
    }
    @Test func whatYouWriteStaysWhereYouWriteIt() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own])
        // A click, and while that takes its time, something is written in the line.
        var lock = await slow(own, "orders"); b.go(to: table("orders")); await r.pause(0.1); v.focusField(); v.field.text.selectAll(nil); await press("select 12"); _ = await lock.value; await settle(); await r.pause(0.1); #expect(b.page.table?.name == "orders" && b.sql == "select 12" && r.window.firstResponder === v.field.text, "\(b.sql), the keyboard is at \(r.focus)")
        // The same with ⌘K.
        b.takeBack(); lock = await slow(own, "plain"); b.go(to: table("plain")); await r.pause(0.1); r.model.showPalette(); #expect(await r.wait { r.window.firstResponder is NSText && !isWriting(in: v) }); await press("us"); _ = await lock.value; await settle(); await r.pause(0.1); #expect(b.page.table?.name == "plain" && r.model.query == "us" && r.window.firstResponder is NSText && !isWriting(in: v), "the keyboard is at \(r.focus)"); r.model.putAway()
        // And in the search for a table.
        lock = await slow(own, "users"); b.go(to: table("users")); await r.pause(0.1); #expect(findsTable()); await press("ord"); _ = await lock.value; await settle(); await r.pause(0.1); #expect(b.page.table?.name == "users" && isWriting(in: r.main.sidebarView), "the keyboard is at \(r.focus)")
    }
    /// Puts the keyboard into the search for a table.
    private func findsTable() -> Bool {
        func field(_ v: NSView) -> NSTextField? { if let f = v as? NSTextField, f.isEditable { return f }; for s in v.subviews { if let f = field(s) { return f } }; return nil }
        return field(r.main.sidebarView).map { r.window.makeFirstResponder($0) } ?? false
    }
    @Test func aClickTakesTheKeyboardAlong() async {
        defer { r.end() }; await start(); v.focusSearch(); #expect(await r.wait { isWriting(in: v.tools) }); await press("asha"); #expect(await r.wait { b.page.look?.search == "asha" && !b.isBusy }); #expect(isWriting(in: v.tools), "typing goes on"); b.go(to: table("plain")); await settle(); #expect(await r.wait { r.window.firstResponder === grid.rows }, "the keyboard is at \(r.focus)")
    }
    @Test func movesInsideALongStatement() async {
        defer { r.end() }; await start(); b.sql = "select 1 as a"; b.run(); await settle(); let text = v.field.text; r.window.makeFirstResponder(text); let long = "select " + (1...60).map { "\($0) as column_\($0)" }.joined(separator: ", "), length = (long as NSString).length
        b.sql = long; await r.pause(0.1); v.layoutSubtreeIfNeeded(); text.setSelectedRange(NSRange(location: length, length: 0)); arrow(up); #expect(b.sql == long && text.selectedRange().location < length && text.selectedRange().location > 0, "up inside of it, \(text.selectedRange())"); arrow(down); arrow(down); #expect(b.sql == long && r.window.firstResponder === grid.rows, "down from the last line leads to the rows")
        r.window.makeFirstResponder(text); text.setSelectedRange(NSRange(location: 3, length: 0)); arrow(down); #expect(r.window.firstResponder === text && text.selectedRange().location > 3); arrow(up); arrow(up); #expect(b.isRecalled && b.sql != long, "up from the first line leads to what was written before"); await r.pause(0.02); arrow(down); #expect(b.sql == long)
        // Held down, it ends at the first line.
        await r.pause(0.02); text.setSelectedRange(NSRange(location: length, length: 0)); for i in 0..<20 { r.key("\u{F700}", up, isRepeat: i > 0); await r.pause(0.01) }; #expect(b.sql == long && !b.isRecalled)
    }
    @Test func holdingReturnDownDoesItOnce() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own]); r.window.makeFirstResponder(v.field.text); b.sql = "insert into plain values (99)"; r.key("\r", 36); await settle(); for _ in 0..<5 { r.key("\r", 36, isRepeat: true); await settle(); r.key("\r", 36, .command, isRepeat: true); await settle() }; #expect(LivePostgres.psql(own, "select count(*) from plain") == "31")
        b.sql = "insert into plain values (100)"; r.key("\r", 36, isRepeat: true); await settle(); r.key("\r", 36, .command, isRepeat: true); await settle(); #expect(LivePostgres.psql(own, "select count(*) from plain") == "31"); r.key("\r", 36, .command); await settle(); #expect(LivePostgres.psql(own, "select count(*) from plain") == "32", "⌘Return does it too"); b.takeBack(); r.window.makeFirstResponder(grid.rows); b.page.cursor = GridPlace(row: 1, column: 2); r.key("\r", 36, isRepeat: true); #expect(grid.editor == nil)
    }
    @Test func commandsWorkWhateverIsOpen() async {
        defer { r.end() }; let id = r.here; _ = await r.ready(id); await start(); let app = AppDelegate(); app.use(r.model, r.main); let items = Menus.make(app).items.flatMap { $0.submenu?.items ?? [] }; func isOn(_ a: Selector) -> Bool { app.validateMenuItem(items.first { $0.action == a }!) }
        r.model.showPalette(); app.compose(); #expect(r.model.panel == nil && r.window.firstResponder === v.field.text, "⌘L while ⌘K is open"); r.model.databases.add(); app.compose(); #expect(r.model.panel == nil && r.window.firstResponder === v.field.text)
        b.page.showsStructure = true; app.find(); #expect(await r.wait { isWriting(in: v.tools) && !b.page.showsStructure }, "there are no rows to search in the structure"); #expect(!isOn(#selector(AppDelegate.clearTerminal)) && !isOn(#selector(AppDelegate.findNext)) && !isOn(#selector(AppDelegate.findPrevious)), "they do nothing here")
        // ⌘J to the chat, and back again once it has its answer.
        await r.chat("a", in: id, #"[{"do":"ask","cmd":"rm x"}]"#); #expect(await r.asks(id)); app.jump(); #expect(!r.model.showsDatabase && r.focus == id); r.key("\r", 36); #expect(await r.wait { r.model.attention.waiting(r.model.workspace).isEmpty }); app.jump(); #expect(r.model.showsDatabase && b.page.table?.name == "users", "back to where it began")
    }

    // MARK: What stays in view

    @Test func startsWhereYouAreLooking() async {
        defer { r.end() }; await start(); r.window.makeFirstResponder(grid.rows); let here = NSPoint(x: 0, y: 2600), first = Int((2600 / grid.style.row).rounded(.up)); scroll(to: here); await r.pause(0.05)
        arrow(down); await r.pause(0.1); #expect(b.page.cursor?.row == first && view == here, "\(String(describing: b.page.cursor)) \(view)"); b.page.cursor = nil; r.window.makeFirstResponder(v.field.text); r.key("\u{1b}", 53); await r.pause(0.1); #expect(b.page.cursor?.row == first && view == here, "Esc in the line, \(view)")
        grid.rows.selectAll(nil); await r.pause(0.1); #expect(grid.chosen?.rows == 0...199 && view == here, "all of them are chosen without going anywhere, \(view)")
    }
    @Test func anEdgeFollowsThePointer() async {
        defer { r.end() }; await start(); b.sql = "select repeat('word ', 90) as long, 1 as a, 2 as b"; b.run(); await settle(); let a = grid.edges[2]; #expect(grid.edges[1] > 400, "it gets the room that is left"); mouse(grid.header, NSPoint(x: a, y: 10), drag: NSPoint(x: a + 60, y: 10)); await r.pause(0.05); #expect(abs(grid.edges[2] - a - 60) < 1.5, "\(grid.edges[2] - a)")
        // Other columns come in the middle of it.
        func event(_ type: NSEvent.EventType, _ x: Double) -> NSEvent { NSEvent.mouseEvent(with: type, location: grid.header.convert(NSPoint(x: x, y: 10), to: nil), modifierFlags: [], timestamp: 0, windowNumber: r.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        grid.header.mouseDown(with: event(.leftMouseDown, grid.edges[3])); b.sql = "select 5 as x"; b.run(); await settle(); grid.header.mouseDragged(with: event(.leftMouseDragged, grid.edges.last! + 80)); grid.header.mouseUp(with: event(.leftMouseUp, grid.edges.last! + 80)); #expect(b.page.widths.isEmpty)
    }
    @Test func choosingGoesOnBeyondTheEdge() async {
        defer { r.end() }; await start(); func event(_ type: NSEvent.EventType, _ view: NSView, _ p: NSPoint) -> NSEvent { NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: r.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        for (name, view, x) in [("cells", grid.rows as NSView, 15.0), ("numbers", grid.gutter as NSView, 10.0)] {
            scroll(to: .zero); await r.pause(0.05); view.mouseDown(with: event(.leftMouseDown, view, NSPoint(x: x, y: 3.5 * grid.style.row))); view.mouseDragged(with: event(.leftMouseDragged, view, NSPoint(x: x, y: view.visibleRect.maxY + 30))); let a = grid.chosen!.rows; #expect(a.lowerBound == 3)
            await r.pause(0.5); let more = grid.chosen!.rows; #expect(more.lowerBound == 3 && more.upperBound > a.upperBound + 4, "\(name): the pointer rests below, and it goes on, \(a) \(more)"); view.mouseUp(with: event(.leftMouseUp, view, NSPoint(x: x, y: view.visibleRect.maxY + 30))); let last = grid.chosen!.rows; await r.pause(0.2); #expect(grid.chosen!.rows == last, "\(name)")
        }
        let wheel = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -120, wheel2: 0, wheel3: 0)!)!; var scrolled: [NSView] = []
        // The real one would run a loop of its own, and end the tests with it.
        let method = class_getInstanceMethod(NSScrollView.self, #selector(NSScrollView.scrollWheel(with:)))!, real = method_setImplementation(method, imp_implementationWithBlock({ (v: NSScrollView, _: NSEvent) in scrolled.append(v) } as @convention(block) (NSScrollView, NSEvent) -> Void)); grid.gutter.scrollWheel(with: wheel); grid.header.scrollWheel(with: wheel); method_setImplementation(method, real); #expect(scrolled == [grid.scroll, grid.scroll], "the wheel works over the names and numbers as well")
        // Sideways as well, when several rows are chosen.
        r.window.setContentSize(NSSize(width: 760, height: 600)); scroll(to: .zero); r.window.makeFirstResponder(grid.rows); b.page.cursor = GridPlace(row: 0, column: 0); arrow(down, .shift); for _ in 0..<(b.page.columns.count - 1) { arrow(right, .shift); await r.pause(0.02) }; let c = grid.rect(b.page.cursor!), seen = grid.scroll.contentView.bounds; #expect(c.maxX <= seen.maxX + 0.5 && c.minX >= seen.minX - 0.5, "\(c) \(seen)")
        for _ in 0..<(b.page.columns.count - 1) { arrow(123, .shift); await r.pause(0.02) }; #expect(b.page.cursor?.column == 0 && self.view.x == 0, "\(self.view)"); scroll(to: NSPoint(x: 300, y: 0)); await r.pause(0.05); mouse(grid.gutter, NSPoint(x: 10, y: 5)); await r.pause(0.05); #expect(self.view.x == 300, "a whole row is chosen without going anywhere")
    }
    @Test func everyColourCanBeRead() {
        defer { r.end() }
        func light(_ c: NSColor) -> Double { let s = c.usingColorSpace(.sRGB)!; func f(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }; return 0.2126 * f(s.redComponent) + 0.7152 * f(s.greenComponent) + 0.0722 * f(s.blueComponent) }
        func contrast(_ a: NSColor, _ b: NSColor) -> Double { let x = light(a), y = light(b); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
        for theme in Theme.all {
            let s = GridStyle(theme, size: 13)
            for (ground, colour, least) in [("plain", s.ground, 4.5), ("hover", s.hover, 4.2), ("chosen", s.chosen, 3.0), ("changed", s.pending, 3.3), ("going", s.gone, 3.3)] { for (name, tone) in [("text", CellPart.Tone.plain), ("null", .faint), ("key", .key), ("json text", .text), ("json number", .number)] { let c = contrast(s.colour(tone), colour); #expect(c >= least, "\(theme.id): \(name) on \(ground) \(c)") } }
        }
    }
    @Test func aSmallWindowHasEverything() async {
        defer { r.end() }; await start(table: "order_items"); func tools(_ width: Double) async -> String { r.window.setContentSize(NSSize(width: width, height: 420)); await r.pause(0.3); return r.words(in: v.tools).joined(separator: " ") }
        for width in [1180.0, 860, 740] { let words = await tools(width); #expect(["order_items", "Rows", "Structure"].allSatisfy(words.contains), "\(width): \(words)") }; #expect(await tools(560).contains("order_items"), "its name comes before everything else")
        b.change(row: 0, column: column("amount"), to: "7"); b.change(row: 1, column: column("amount"), to: "8"); for (width, all) in [(1180.0, ["2 changes", "saved yet", "Esc takes the last one back", "Take All Back", "Save"]), (740, ["2 changes", "saved yet", "Take All Back", "Save"]), (560, ["2 changes", "Take All Back", "Save"])] { _ = await tools(width); let words = r.words(in: v.bar).joined(separator: " "); #expect(all.allSatisfy(words.contains) && !words.contains("..") && !words.contains("…"), "\(width): \(words)") }; b.takeBack()
        v.focusSearch(); #expect(await r.wait { isWriting(in: v.tools) }, "the field is there as soon as it is needed"); await press("7"); #expect(await r.wait { b.page.look?.search == "7" && !b.isBusy }); #expect(isWriting(in: v.tools)); r.key("\r", 36); b.search(""); await settle()
        r.model.databases.add(); await r.pause(0.3); let form = r.words(in: r.window.contentView!).joined(separator: " "); #expect(form.contains("Add a database") && form.contains("Save and Open") && form.contains("Cancel"), "\(form)")
    }

    /// Pressing ⌘S once more is the answer to a question, so all of it can be read, however small the window is.
    @Test func aQuestionIsNeverCutOff() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); _ = LivePostgres.psql(own, "create table bills (id int primary key, order_id bigint references orders on delete set null); insert into bills select i, i from generate_series(1, 50) i"); await start(["dev": own])
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        func look(_ what: String, _ more: [String] = []) async {
            guard let p = b.problem, p.question != nil else { Issue.record("\(what): nothing has been asked, \(b.problem?.text ?? "")"); return }
            for (width, height) in [(1180.0, 740.0), (740, 480), (560, 320)] {
                r.window.setContentSize(NSSize(width: width, height: height)); await r.pause(0.3); let all = [p.text, p.detail, p.hint].compactMap(\.self).joined(separator: " "), words = r.words(in: v.message).joined(separator: " ")
                // Here and there a letter isn't recognised, and a wide picture is read in pieces that overlap.
                #expect(plain(words).count >= plain(all + more.joined()).count - 3, "\(what), \(Int(width)) wide. It says: \(all)\nand there can be read: \(words)"); for m in more { #expect(words.contains(m), "\(what), \(Int(width)) wide: \(words)") }
            }
            r.window.setContentSize(NSSize(width: 1180, height: 740)); await r.pause(0.1)
        }
        b.sort(by: "id", isDown: false); await settle(); for i in 1...7 { b.change(row: i, column: column("name"), to: "Zoë \(i)") }; b.change(row: 2, column: column("email"), to: "zoe@example.com"); b.deleteRows(9...9); _ = LivePostgres.psql(own, "update users set name = name || ' from the Support Team', email = 'new.' || email")
        v.saveChanges(); await settle(); #expect(b.problem?.question?.news.count == 1 && b.problem?.hint?.hasSuffix("The others come after that.") == true, "\(b.problem?.text ?? "")"); await look("what goes is asked about first")
        v.saveChanges(); await settle(); let n = b.problem?.question?.news.count ?? 0; #expect(n > 1 && n < 7 && b.problem!.text.count < 300, "only as many as someone can take in, \(n): \(b.problem?.text ?? "")"); await look("conflicts")
        b.takeBack(); b.deleteRows(9...10); _ = LivePostgres.psql(own, "update users set name = name || ', Level 2'"); v.saveChanges(); await settle(); await look("deletions")
        b.takeBack(); b.go(to: b.catalog!.find(schema: nil, name: "orders")!); await settle(); b.sort(by: "id", isDown: false); await settle(); b.change(row: 0, column: column("status"), to: "paid"); b.deleteRows(2...4); v.saveChanges(); await settle(); await look("what goes along")
        // With a transaction open, its buttons are there as well.
        b.takeBack(); b.sql = "begin"; b.run(); await settle(); #expect(b.isInTransaction); b.go(to: b.catalog!.find(schema: nil, name: "users")!); await settle(); b.sort(by: "id", isDown: false); await settle(); for i in 1...3 { b.change(row: i, column: column("name"), to: "Max \(i)") }; _ = LivePostgres.psql(own, "update users set name = name || '!'")
        v.saveChanges(); await settle(); await look("in a transaction", ["Roll Back", "Commit"])
        #expect(!r.words(in: v.bar).joined(separator: " ").contains("Esc"), "what Esc does now is said in the question: \(r.words(in: v.bar))"); b.takeBackLast(); await r.pause(0.1); #expect(b.unsaved == 0 && !b.isAsking); b.change(row: 1, column: column("age"), to: "7"); await r.pause(0.1); #expect(r.words(in: v.bar).joined(separator: " ").contains("Esc takes it back"), "\(r.words(in: v.bar))")
        // What has been written in the line goes first.
        b.sql = "select 1"; await r.pause(0.1); #expect(!r.words(in: v.bar).joined(separator: " ").contains("Esc"), "\(r.words(in: v.bar))"); b.takeBackLast(); await r.pause(0.1); #expect(b.unsaved == 1 && r.words(in: v.bar).joined(separator: " ").contains("Esc takes it back"), "\(r.words(in: v.bar))"); b.takeBack(); b.endTransaction(keep: false); await settle()
    }

    // MARK: Changing several things

    @Test func goesFromCellToCellWhileChanging() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own]); r.window.makeFirstResponder(grid.rows); func at(_ name: String) -> GridPlace { GridPlace(row: 1, column: column(name)) }
        b.page.cursor = at("name"); r.key("\r", 36); grid.editor?.text = "Zoë"; r.key("\t", 48); #expect(grid.editor == nil && b.page.cursor == at("status") && r.window.firstResponder === grid.rows && b.changed == [at("name"): "Zoë"], "Tab keeps it and goes on, \(b.sql)")
        b.page.cursor = at("name"); r.key("\r", 36); #expect(grid.editor?.text == "Zoë", "what it will be is what is changed further"); grid.editor?.text = "Zoë B."; r.key("\u{19}", 48, .shift); #expect(b.page.cursor == at("email") && b.changed == [at("name"): "Zoë B."])
        b.page.cursor = at("plan"); r.key(back, 51); #expect(b.changed[at("plan")] == .some(nil)); b.page.cursor = at("age"); r.key("\r", 36); grid.editor?.text = "41"; v.saveChanges(); await settle(); #expect(LivePostgres.psql(own, "select name, plan is null, age from users where id = 2") == "Zoë B.|t|41" && grid.editor == nil && r.window.firstResponder === grid.rows, "⌘S also takes what is still being written, \(String(describing: b.problem))")
    }
    @Test func afterSavingYouCanGoOn() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own]); r.window.makeFirstResponder(grid.rows); b.page.cursor = GridPlace(row: 1, column: column("age")); r.key("\r", 36); grid.editor?.text = "old"; v.saveChanges(); #expect(r.window.firstResponder === grid.rows, "at once"); await settle(); await r.pause(0.1)
        #expect(b.problem != nil && b.unsaved == 1 && r.window.firstResponder === grid.rows, "it can be put right straight away"); r.key("\r", 36); #expect(grid.editor?.text == "old"); grid.editor?.text = "40"; v.saveChanges(); await settle(); #expect(b.problem == nil && b.unsaved == 0 && LivePostgres.psql(own, "select age from users where id = 2") == "40")
    }
    /// Where something is written in a part of the window, taken from a picture of it: from where to where, and how high its middle is.
    private func ink(_ view: NSView, _ part: NSRect) -> (left: Double, right: Double, middle: Double) {
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        image.size = view.bounds.size; view.cacheDisplay(in: view.bounds, to: image); var left = Double.infinity, right = 0.0, all = 0.0, heights = 0.0
        for y in Int(part.minY * 2)..<Int(part.maxY * 2) { for x in Int(part.minX * 2)..<Int(part.maxX * 2) {
            let light = (image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0) - 0.35; guard light > 0 else { continue }
            all += Double(light); heights += Double(light) * (Double(y) * 0.5); if light > 0.25 { left = min(left, Double(x) * 0.5); right = max(right, Double(x) * 0.5) }
        } }
        return (left, right, heights / all)
    }
    @Test func nothingJumpsWhenYouStartToWrite() async {
        defer { r.end() }; await start(); r.window.makeFirstResponder(grid.rows)
        b.page.widths["token"] = 340; await r.pause(0.05)
        for name in ["id", "email", "name", "age", "token"] {
            let at = GridPlace(row: 2, column: column(name)); b.page.cursor = at; grid.reveal(); await r.pause(0.1); var part = grid.scroll.convert(grid.rect(at), from: grid.rows).insetBy(dx: 5, dy: 4)
            if name == "token" { part.size.width = 62 }   // Only its beginning is as bright in the row as it is while writing.
            let before = ink(grid.scroll, part); grid.edit(); let t = r.window.firstResponder as! NSTextView; t.setSelectedRange(NSRange(location: (t.string as NSString).length, length: 0)); t.insertionPointColor = .clear; await r.pause(0.05)
            let after = ink(grid.scroll, part); #expect(abs(before.left - after.left) <= 0.5 && abs(before.right - after.right) <= 0.5 && abs(before.middle - after.middle) < 0.1, "\(name): \(before) became \(after)"); r.key("\u{1b}", 53)
        }
    }
    @Test func takesBackWithKeys() async {
        defer { r.end() }; await start(); r.window.makeFirstResponder(grid.rows); func change(_ name: String, _ to: String) { b.change(row: 1, column: column(name), to: to) }
        change("name", "A"); change("note", "B"); let item = NSMenuItem(title: "Undo", action: #selector(GridRows.undo(_:)), keyEquivalent: "z"); #expect(grid.rows.validateMenuItem(item)); grid.rows.undo(nil); #expect(b.changed.count == 1 && b.changed.values.first == "A")
        // What was chosen last goes first.
        b.showsDetails = true; b.page.cursor = GridPlace(row: 1, column: 1); arrow(down, .shift); r.key("\u{1b}", 53); #expect(b.page.anchor == nil && b.waiting.count == 1); r.key("\u{1b}", 53); #expect(b.waiting.isEmpty && b.showsDetails); r.key("\u{1b}", 53); #expect(!b.showsDetails && !grid.rows.validateMenuItem(item))
        // The same from the line.
        change("name", "A"); change("note", "B"); r.window.makeFirstResponder(v.field.text); r.key("\u{1b}", 53); #expect(b.waiting.first?.count == 1); r.key("\u{1b}", 53); await r.pause(0.05); #expect(b.waiting.isEmpty && b.sql == b.page.sql && r.window.firstResponder === grid.rows)
    }
    @Test func deletingTakesWhatIsChosen() async {
        defer { r.end() }; await start(); r.window.makeFirstResponder(grid.rows); b.page.cursor = GridPlace(row: 1, column: column("status")); r.key(back, 51); #expect(b.waiting.isEmpty && b.remark?.text == "status can’t be null." && b.remark?.isDone == false)
        mouse(grid.rows, spot(1, "name"), drag: spot(3, "plan")); r.key(back, 51); #expect(Set(b.changed.keys.map(\.column)) == [column("name"), column("plan")] && Set(b.changed.keys.map(\.row)) == [1, 2, 3] && b.changed.values.allSatisfy { $0 == nil }, "\(b.changed)"); #expect(b.waiting.count == 3); r.key("\u{1b}", 53); r.key("\u{1b}", 53); #expect(b.waiting.isEmpty, "that was one step")
        let y = { (n: Int) in NSPoint(x: 10, y: (Double(n) + 0.5) * self.grid.style.row) }; mouse(grid.gutter, y(2), drag: y(4)); r.key(back, 51); #expect(b.going == [2, 3, 4]); let menu = grid.menu(for: GridPlace(row: 3, column: 0))!; #expect(!menu.items.map(\.title).contains("Set to Null") && !menu.items.map(\.title).contains("Change…"), "\(menu.items.map(\.title))")
        mouse(grid.rows, spot(3, "name"), clicks: 2); #expect(grid.editor == nil, "it will be gone"); mouse(grid.gutter, y(2), drag: y(4)); menu.performActionForItem(at: menu.indexOfItem(withTitle: "Keep 3 Rows")); #expect(b.going.isEmpty && b.waiting.isEmpty)
    }
    @Test func rowsStayWhereTheyAreWhileChanging() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own]); let top = grid.frame.minY, line = v.field.height, place = GridPlace(row: 1, column: column("name")); func bar() -> String { v.layoutSubtreeIfNeeded(); return v.bar.isHidden ? "" : r.words(in: v.bar).joined(separator: " ") }
        func isStill(_ when: String) { v.layoutSubtreeIfNeeded(); #expect(grid.frame.minY == top && v.field.height == line && v.field.frame.height == line && view == .zero, "\(when): \(grid.frame.minY) was \(top), \(v.field.height) was \(line), \(view)"); if !v.bar.isHidden { #expect(v.bar.frame.maxY == v.bounds.maxY && grid.frame.maxY <= v.bar.frame.minY) } }
        func lines() -> [NSRect] { let t = v.field.text, l = t.layoutManager!; var all: [NSRect] = [], i = 0; while i < l.numberOfGlyphs { var range = NSRange(); let box = l.lineFragmentRect(forGlyphAt: i, effectiveRange: &range); all.append(v.field.convert(box.offsetBy(dx: t.textContainerOrigin.x, dy: t.textContainerOrigin.y), from: t)); i = NSMaxRange(range) }; return all }
        let first = lines()[0]; func showsOne(_ n: Int, _ when: String) { let all = lines(), clip = v.field.convert(v.field.text.visibleRect, from: v.field.text), seen = all.indices.filter { all[$0].intersection(clip).height > 1 }; #expect(seen == [n] && abs(all[n].minY - first.minY) <= 0.5, "\(when): \(seen) of \(all), was \(first), \(clip)") }
        #expect(v.bar.isHidden); b.change([b.cell(place)!], to: "Zoë"); await r.pause(0.1); isStill("one"); showsOne(0, "one"); #expect(bar().contains("1 change") && bar().contains("Save") && !bar().contains("Take All"), "\(bar())"); b.change(row: 2, column: column("note"), to: "a\nb\nc"); b.change(row: 4, column: column("note"), to: "d"); await r.pause(0.1); isStill("three"); showsOne(4, "three"); #expect(bar().contains("3 changes") && bar().contains("Take All Back"), "\(bar())")
        #expect(b.problem == nil); v.saveChanges(); await settle(); await r.pause(0.1); isStill("saved"); #expect(bar().contains("3 rows changed") && bar().contains("Put Back"), "\(bar())"); b.change(row: 1, column: column("name"), to: "Ida"); await r.pause(0.1); isStill("once more"); #expect(bar().contains("1 change"), "\(bar())"); r.window.makeFirstResponder(grid.rows); r.key("\u{1b}", 53); await r.pause(0.1); isStill("taken back"); #expect(v.bar.isHidden)
        // One at the very bottom isn't covered.
        arrow(down, .command); await settle(); await r.pause(0.1); b.change([b.cell(GridPlace(row: b.page.cursor!.row, column: column("name")))!], to: "Last"); await r.pause(0.2); v.layoutSubtreeIfNeeded(); #expect(grid.rect(b.page.cursor!).maxY <= grid.scroll.contentView.bounds.maxY + 0.5, "\(grid.rect(b.page.cursor!)) \(grid.scroll.contentView.bounds)")
    }
    /// Also when it is about a row that had been changed before.
    @Test func theLineShowsTheLatestChange() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own])
        func shown() async -> String { await r.pause(0.1); v.layoutSubtreeIfNeeded(); let t = v.field.text, l = t.layoutManager!, seen = t.visibleRect.insetBy(dx: 0, dy: 4), range = l.characterRange(forGlyphRange: l.glyphRange(forBoundingRect: seen, in: t.textContainer!), actualGlyphRange: nil); return (t.string as NSString).substring(with: range) }
        b.change(row: 1, column: column("name"), to: "A"); b.change(row: 2, column: column("name"), to: "B"); var now = await shown(); #expect(now.contains("'B'") && !now.contains("'A'"), "\(now)"); b.change(row: 1, column: column("note"), to: "C"); now = await shown(); #expect(now.contains("'C'") && !now.contains("'B'"), "\(now)"); b.takeBackLast(); now = await shown(); #expect(now.contains("'B'"), "\(now)")
    }
    /// Wherever someone is, they can see that something isn't saved, where it is, and how to get there.
    @Test func theBarSaysWhatWaitsElsewhere() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own])
        func says(_ wanted: String..., not unwanted: [String] = [], _ why: String = "") async { await r.pause(0.1); v.layoutSubtreeIfNeeded(); let now = v.bar.isHidden ? "" : r.words(in: v.bar).joined(separator: " ").replacingOccurrences(of: "’", with: "'"); #expect(wanted.allSatisfy(now.contains) && !unwanted.contains(where: now.contains), "\(now) \(why)") }
        b.change([b.cell(GridPlace(row: 1, column: column("name")))!], to: "Zoë"); await says("1 change isn't saved yet", "Esc takes it back", "Save", not: ["Show ", "Take", " in "])
        b.go(to: table("orders")); await settle(); await says("1 change in users isn't saved yet", "Show ", "Take It Back", "Save", not: ["Esc"]); r.window.makeFirstResponder(grid.rows); b.page.cursor = nil; r.key("\u{1b}", 53); #expect(b.unsaved == 1, "Esc is about what is on screen")
        b.change([b.cell(GridPlace(row: 0, column: column("status")))!], to: "new"); await says("2 changes aren't saved yet: 1 in users and 1 in orders", "Esc takes the last one back", "Show ", "Take All Back"); r.key("\u{1b}", 53); await says("1 change in users isn't saved yet", "Show ", "Take It Back", not: ["Esc", "orders"])
        b.showHidden(); await settle(); #expect(b.page.rows.count == 1 && b.page.table?.name == "users"); await says("1 change isn't saved yet", "Esc takes it back", not: ["Show ", "Take", " in "]); b.add(.test("status", .is, "nobody")); await settle(); await says("1 change isn't saved yet", "Esc takes it back", "Show ", not: [" in "], "in this table, and not among these rows")
        v.saveChanges(); await settle(); #expect(LivePostgres.psql(own, "select name from users where id = 2") == "Zoë"); await says("1 row changed", "Put Back")
        #expect(BottomBar.words(9, [("a", 4), ("b", 3), ("c", 2)]) == "9 changes aren’t saved yet: 4 in a, 3 in b, and 2 in c" && BottomBar.words(9, [("a", 4), ("b", 3), ("c", 1), ("d", 1)]) == "9 changes in 4 tables aren’t saved yet")
    }
    /// It says that Esc keeps them, so once is enough, also when several are still chosen.
    @Test func escIsTheAnswerToAQuestion() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own], table: "orders"); r.window.makeFirstResponder(grid.rows); mouse(grid.gutter, NSPoint(x: 10, y: 1.5 * grid.style.row), drag: NSPoint(x: 10, y: 3.5 * grid.style.row)); #expect(b.page.anchor != nil)
        r.key("\u{7f}", 51); #expect(b.going.count == 3); v.saveChanges(); await settle(); #expect(b.problem?.text.contains("also deletes") == true && b.going.count == 3, "\(String(describing: b.problem))"); r.key("\u{1b}", 53); #expect(b.going.isEmpty && b.problem == nil && b.unsaved == 0)
    }
    /// ⌘S while a cell is still being written in: the line shows what is saved, and nothing that could be run.
    @Test func savingFinishesTheCell() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own]); mouse(grid.rows, spot(1, "name"), clicks: 2); grid.editor!.text = "Zoë"; v.saveChanges(); #expect(grid.editor == nil && b.isSaving && !b.isDraft && b.showsChanges, "\(b.sql)"); await settle(); #expect(b.unsaved == 0 && b.sql == b.page.sql && LivePostgres.psql(own, "select name from users where id = 2") == "Zoë")
        mouse(grid.rows, spot(1, "name"), clicks: 2); grid.editor!.text = "Ida"; b.sql = "select half"; v.saveChanges(); await settle(); #expect(b.unsaved == 0 && b.sql == "select half" && LivePostgres.psql(own, "select name from users where id = 2") == "Ida", "what was written in the line stays there, \(b.sql)")
    }
    @Test func writingGoesOnWhileRowsAreReadAgain() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); await start(["dev": own]); mouse(grid.rows, spot(1, "name"), clicks: 2); let y = grid.editor!.frame.minY; grid.editor!.text = "Zoë"
        _ = LivePostgres.psql(own, "insert into users (email, name, status, created_at) values ('new@example.com', 'New', 'active', now() + interval '1 day')"); b.reload(); await settle(); #expect(grid.editor?.text == "Zoë" && abs((grid.editor?.frame.minY ?? 0) - y - grid.style.row) < 1.5, "it moves along with its row"); r.key("\r", 36); #expect(b.sql == "update users set name = 'Zoë' where id = 2" && b.changed.keys.first?.row == 2)
        // The row is gone, or is no longer among those that are shown.
        b.takeBack(); mouse(grid.rows, spot(2, "name"), clicks: 2); grid.editor!.text = "Ida"; b.add(.test("status", .is, "failed")); await settle(); #expect(grid.editor == nil && b.sql == b.page.sql && b.waiting.map(\.sql) == ["update users set name = 'Ida' where id = 2"] && b.hidden.count == 1, "\(b.sql)")
        // The same when someone goes elsewhere.
        b.takeBack(); b.clearConditions(); await settle(); mouse(grid.rows, spot(3, "name"), clicks: 2); grid.editor!.text = "Max"; b.go(to: table("orders")); await settle(); #expect(grid.editor == nil && b.page.table?.name == "orders" && b.unsaved == 1 && b.hidden.count == 1, "\(String(describing: b.remark))"); b.showHidden(); await settle(); #expect(b.changed.values.first == "Max")
    }
    @Test func saysWhyAValueIsFixed() async {
        defer { r.end() }; let own = LivePostgres.shopOfItsOwn(); _ = LivePostgres.psql(own, "alter table plain add column twice int generated always as (a * 2) stored; create table keyed (id int primary key, n int, twice int generated always as (n * 2) stored); insert into keyed values (1, 2)"); await start(["dev": own, "prod": own])
        func why(_ row: Int = 0, _ column: Int = 0) -> String? { b.page.cursor = GridPlace(row: row, column: column); grid.edit(); #expect(grid.editor == nil && b.showsDetails && b.remark?.isDone == false); return b.remark?.text }
        b.go(to: table("active_users")); await settle(); #expect(why() == "active_users is a view. Its rows can only be changed where they come from."); b.go(to: table("plain")); await settle(); #expect(why() == "Nothing tells the rows of plain apart, so they can only be changed with SQL."); b.go(to: table("keyed")); await settle(); #expect(why(0, 2) == "The database works twice out by itself.")
        func run(_ sql: String) async { b.sql = sql; b.run(); await settle(); await r.pause(0.1) }; await run("select n + 1 as more, n from keyed"); #expect(why() == "more is worked out, so there is nothing to change."); #expect(why(0, 1) == "The key of keyed has to be among the columns to change a row."); await run("select a.id, b.name from users a join users b on b.id = a.id limit 3"); #expect(why(0, 1) == "It isn’t certain which row of users this is. Open the table to change it.", "\(String(describing: b.remark))")
        r.model.databases.browse("prod"); #expect(await r.wait { b.phase == .open && b.name == "prod" && !b.isBusy }); b.go(to: table("users")); await settle(); #expect(why(1, 2) == "prod is read-only here.")
    }
}
}
