import AppKit
import LingerCore
import Testing
@testable import Linger

/// Pictures of the database view, for looking at. Only with LINGER_PICTURES=<folder>.
extension Windows {
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LINGER_PICTURES"] != nil && LivePostgres.isInstalled)) struct Pictures {
    func take(_ r: Rig, _ name: String, _ view: NSView? = nil) {
        let v = view ?? r.window.contentView!; v.layoutSubtreeIfNeeded()
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width * 2), pixelsHigh: Int(v.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        image.size = v.bounds.size; v.cacheDisplay(in: v.bounds, to: image)
        try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ProcessInfo.processInfo.environment["LINGER_PICTURES"]! + "/\(name).png"))
    }
    /// The machines at the side, with one that has just been added.
    @Test func machines() async {
        let wish = ProcessInfo.processInfo.environment["LINGER_THEME"] ?? "dusk", r = Rig(nil, [".ssh/config": ["warehouse-dev", "reports-dev", "api-staging", "jump-host", "metrics", "backup-eu", "old-crm"].map { "Host \($0)\n" }.joined(), ".zsh_history": "ssh api-staging\nssh warehouse-dev\n"]) { $0.theme = wish }; defer { r.end() }
        _ = await r.wait { r.model.machineNames.count == 7 }; r.model.open(.mac, name: "notes"); r.home.write(".ssh/config", (r.home.read(".ssh/config") ?? "") + "Host customer-vm-12\n"); _ = await r.wait { r.model.machineNames.count == 8 }; await r.pause(0.4); take(r, "\(wish)-machines", r.main.sidebarView)
        r.model.machines.showAll(true); await r.pause(0.3); take(r, "\(wish)-machines-all", r.main.sidebarView)
    }
    @Test func all() async {
        let wish = ProcessInfo.processInfo.environment["LINGER_THEME"] ?? "dusk"
        let r = Rig { $0.theme = wish }; defer { r.end() }
        r.home.write("config/databases.conf", ["dev", "staging", "preprod", "prod"].map { "[\($0)]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = shop\n" }.joined(separator: "\n"))
        r.model.databases.refresh(); let b = r.model.databases.browse("dev"); _ = await r.wait { b.phase == .open && !b.isBusy }; await r.pause(0.5); take(r, "\(wish)-1-overview")
        b.go(to: b.catalog!.find(schema: nil, name: "users")!); _ = await r.wait { !b.isBusy }; await r.pause(0.8); b.page.cursor = GridPlace(row: 3, column: 3); await r.pause(0.3); take(r, "\(wish)-2-table")
        b.add(.test("status", .is, "active")); _ = await r.wait { !b.isBusy }; b.showsDetails = true; b.page.cursor = GridPlace(row: 1, column: 2); await r.pause(1.2); take(r, "\(wish)-3-details")
        b.showsDetails = false; b.page.showsStructure = true; await r.pause(0.4); take(r, "\(wish)-4-structure")
        b.go(to: b.catalog!.find(schema: nil, name: "orders")!); _ = await r.wait { !b.isBusy }; b.sql = "select o.id, u.emial\nfrom orders o join users u on u.id = o.user_id\nwhere o.status = 'open'"; b.run(); _ = await r.wait { !b.isBusy }; await r.pause(0.4); take(r, "\(wish)-5-problem")
        b.takeBack(); b.go(to: b.catalog!.find(schema: nil, name: "users")!); _ = await r.wait { !b.isBusy }; b.change(row: 3, column: 2, to: "Zoë O'Hara"); await r.pause(0.4); take(r, "\(wish)-6-change"); b.takeBack()
        let p = r.model.databases.browse("prod"); _ = await r.wait { p.phase == .open && !p.isBusy && !p.page.rows.isEmpty }; await r.pause(0.8); take(r, "\(wish)-7-prod")
        b.sql = "select * from users where st"; r.model.databases.browse("dev"); r.window.makeFirstResponder(r.main.browserView.field.text); r.main.browserView.field.text.setSelectedRange(NSRange(location: (b.sql as NSString).length, length: 0)); await r.press("a"); await r.pause(0.4); take(r, "\(wish)-8-typing"); b.takeBack()
        r.model.machineNames = ["warehouse-dev", "reports-dev"]; r.model.databases.add(); r.model.databases.form?.name = "reports"; _ = r.model.databases.fill(from: "PGPASSWORD=secret psql \"host=10.0.0.5 dbname=shop user=app sslmode=require\""); r.model.databases.form?.via = "warehouse-dev"; await r.pause(0.4); take(r, "\(wish)-9-form"); r.model.databases.cancel()
        r.window.setContentSize(NSSize(width: 700, height: 480)); r.model.databases.browse("dev"); b.showsDetails = true; _ = await r.wait { !b.isBusy }; await r.pause(0.8); take(r, "\(wish)-a-narrow")
    }
    /// Changing rows, step by step.
    @Test func changing() async {
        let wish = ProcessInfo.processInfo.environment["LINGER_THEME"] ?? "dusk"
        let r = Rig { $0.theme = wish }; defer { r.end() }; let v = r.main.browserView; r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \(LivePostgres.shopOfItsOwn())\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev"); _ = await r.wait { b.phase == .open && !b.isBusy }
        b.go(to: b.catalog!.find(schema: nil, name: "users")!); _ = await r.wait { !b.isBusy }; await r.pause(0.5); r.window.makeFirstResponder(v.grid.rows); func at(_ row: Int, _ name: String) -> GridPlace { GridPlace(row: row, column: b.page.columns.firstIndex { $0.name == name }!) }; func change(_ row: Int, _ name: String, _ to: String?) { b.change(row: row, column: at(row, name).column, to: to) }
        b.page.cursor = at(3, "name"); v.grid.edit(); v.grid.editor?.text = "Zoë O'Hara"; await r.pause(0.3); take(r, "\(wish)-g-writing"); v.grid.finishEditing(); await r.pause(0.3); take(r, "\(wish)-h-one-change")
        change(5, "status", "archived"); change(6, "plan", nil); change(6, "name", nil); b.deleteRows(8...9); b.page.cursor = at(6, "name"); r.window.makeFirstResponder(v.grid.rows); await r.pause(0.3); take(r, "\(wish)-i-several"); b.showsDetails = true; await r.pause(0.8); take(r, "\(wish)-j-details"); b.showsDetails = false
        b.takeBack(); change(3, "name", "Zoë O'Hara"); change(5, "status", "archived"); b.save(); _ = await r.wait { !b.isBusy }; await r.pause(0.4); take(r, "\(wish)-k-saved"); change(3, "age", "old"); b.save(); _ = await r.wait { !b.isBusy }; await r.pause(0.4); take(r, "\(wish)-l-not-saved"); b.takeBack()
        r.window.setContentSize(NSSize(width: 740, height: 480)); b.add(.test("status", .is, "active")); _ = await r.wait { !b.isBusy }; change(1, "name", "Ida"); change(2, "name", "Max"); await r.pause(0.6); take(r, "\(wish)-m-half"); r.window.setContentSize(NSSize(width: 560, height: 400)); await r.pause(0.6); take(r, "\(wish)-n-least"); b.takeBack(); r.model.machineNames = ["warehouse-dev", "reports-dev"]; r.model.databases.add(); await r.pause(0.6); take(r, "\(wish)-o-form")
    }
    /// Changes in several tables, seen from one of them.
    @Test func elsewhere() async {
        let wish = ProcessInfo.processInfo.environment["LINGER_THEME"] ?? "dusk"
        let r = Rig { $0.theme = wish }; defer { r.end() }; r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \(LivePostgres.shopOfItsOwn())\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev"); _ = await r.wait { b.phase == .open && !b.isBusy }
        func go(_ table: String) async { b.go(to: b.catalog!.find(schema: nil, name: table)!); _ = await r.wait { !b.isBusy }; await r.pause(0.4) }; func change(_ row: Int, _ name: String, _ to: String?) { b.change(row: row, column: b.page.columns.firstIndex { $0.name == name }!, to: to) }
        await go("users"); change(3, "name", "Zoë O'Hara"); await go("orders"); r.window.makeFirstResponder(r.main.browserView.grid.rows); await r.pause(0.3); take(r, "\(wish)-v-elsewhere"); change(2, "status", "paid"); change(4, "status", "paid"); await r.pause(0.3); take(r, "\(wish)-w-both")
        r.window.setContentSize(NSSize(width: 740, height: 480)); await r.pause(0.5); take(r, "\(wish)-x-both-narrow"); r.window.setContentSize(NSSize(width: 560, height: 400)); await r.pause(0.5); take(r, "\(wish)-y-both-least")
    }
    /// What is asked before rows elsewhere go along with a deletion.
    @Test func deleting() async {
        let wish = ProcessInfo.processInfo.environment["LINGER_THEME"] ?? "dusk"
        let r = Rig { $0.theme = wish }; defer { r.end() }; let name = LivePostgres.shopOfItsOwn(); _ = LivePostgres.psql(name, "create table bills (id int primary key, order_id bigint references orders on delete set null); insert into bills select i, i from generate_series(1, 50) i")
        r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \(name)\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev"); _ = await r.wait { b.phase == .open }; b.go(to: b.catalog!.find(schema: nil, name: "orders")!); _ = await r.wait { !b.isBusy }
        b.deleteRows(2...4); r.window.makeFirstResponder(r.main.browserView.grid.rows); b.save(); _ = await r.wait { !b.isBusy }; await r.pause(0.5); take(r, "\(wish)-s-along"); r.window.setContentSize(NSSize(width: 740, height: 480)); await r.pause(0.5); take(r, "\(wish)-t-along-narrow")
        r.window.setContentSize(NSSize(width: 1180, height: 740)); await r.pause(0.8); b.save(); _ = await r.wait { !b.isBusy }; await r.pause(0.5); take(r, "\(wish)-u-along-done")
    }
    /// What others have made of several of these rows, said at once, and a line that says something else than what waits.
    @Test func conflicts() async {
        let wish = ProcessInfo.processInfo.environment["LINGER_THEME"] ?? "dusk"
        let r = Rig { $0.theme = wish }; defer { r.end() }; let name = LivePostgres.shopOfItsOwn(); r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \(name)\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev"); _ = await r.wait { b.phase == .open }; b.go(to: b.catalog!.find(schema: nil, name: "users")!); _ = await r.wait { !b.isBusy }
        func change(_ row: Int, _ name: String, _ to: String?) { b.change(row: row, column: b.page.columns.firstIndex { $0.name == name }!, to: to) }; func sizes(_ what: String) async { for (n, w, h) in [("", 1180.0, 740.0), ("-narrow", 740.0, 480.0), ("-least", 560.0, 400.0)] { r.window.setContentSize(NSSize(width: w, height: h)); await r.pause(0.5); take(r, "\(wish)-\(what)\(n)") }; r.window.setContentSize(NSSize(width: 1180, height: 740)); await r.pause(0.3) }
        for i in 1...7 { change(i, "name", "Zoë \(i)") }; change(2, "email", "zoe@example.com"); r.window.makeFirstResponder(r.main.browserView.grid.rows); _ = LivePostgres.psql(name, "update users set name = name || ' from the Support Team', email = 'new.' || email"); b.save(); _ = await r.wait { !b.isBusy }; await sizes("z1-conflicts")
        b.takeBack(); change(1, "name", "Ida"); b.sql = "delete from users where id = 5"; b.save(); await sizes("z2-line"); b.takeBack(); b.deleteRows(1...1); _ = LivePostgres.psql(name, "update users set name = 'Ida Larsen'"); b.save(); _ = await r.wait { !b.isBusy }; await sizes("z3-one")
        b.takeBack(); b.sql = "begin"; b.run(); _ = await r.wait { !b.isBusy }; await sizes("z4-open"); b.go(to: b.catalog!.find(schema: nil, name: "users")!); _ = await r.wait { !b.isBusy }; for i in 1...2 { change(i, "name", "Max \(i)") }; _ = LivePostgres.psql(name, "update users set name = name || '!'"); b.save(); _ = await r.wait { !b.isBusy }; await sizes("z5-open-conflict"); b.takeBack(); b.endTransaction(keep: false); _ = await r.wait { !b.isBusy }
    }
    @Test func server() async {
        let wish = ProcessInfo.processInfo.environment["LINGER_THEME"] ?? "dusk"
        for n in ["app_db_0", "audit_log", "auth_service"] + (101...116).map({ "client_\($0)" }) { LivePostgres.run("createdb", ["-h", LivePostgres.folder, "-U", "me", "-T", "pattern", n], LivePostgres.folder) }
        let r = Rig { $0.theme = wish }; defer { r.end() }; let d = r.model.databases
        r.home.write("config/databases.conf", ["dev", "staging", "preprod", "prod"].map { "[\($0)]\nhost = \(LivePostgres.folder)\nuser = me\n" }.joined(separator: "\n")); d.refresh()
        let s = d.browse("dev"); _ = await r.wait { s.phase == .open && !s.sizes.isEmpty }; await r.pause(0.6); take(r, "\(wish)-c-server")
        let b = d.browse("dev/app_db_0"); _ = await r.wait { b.phase == .open && !b.isBusy }; b.go(to: b.catalog!.find(schema: nil, name: "users")!); _ = await r.wait { !b.isBusy }; await r.pause(0.8); take(r, "\(wish)-d-database")
        d.choosesDatabase = true; await r.pause(0.8); take(r, "\(wish)-e-choosing"); d.choosesDatabase = false
        let p = d.browse("prod"); _ = await r.wait { d.shown?.name == "prod/app_db_0" && d.shown?.phase == .open && d.shown?.isBusy == false }; _ = p; r.model.settings.hidesSidebar = true; await r.pause(0.8); take(r, "\(wish)-f-without-sidebar")
    }
    /// The line at the top while a machine is slow.
    @Test func slow() async {
        let wish = ProcessInfo.processInfo.environment["LINGER_THEME"] ?? "dusk"
        let r = Rig { $0.theme = wish }; defer { r.end() }; r.helperOnTheMachine(); let far = r.model.open(.machine("far")); _ = await r.ready(far); r.model.rename(far, to: "nightly checks"); r.model.change(far) { $0.folder = "/home/me/services/shop-gateway"; $0.branch = "fix/login-path" }
        r.model.slow = Slow(place: .machine("far"), why: .busy(.disk, by: "Claude’s grep")); await r.pause(0.5); take(r, "\(wish)-p-slow"); r.window.setContentSize(NSSize(width: 760, height: 420)); await r.pause(0.5); take(r, "\(wish)-q-slow-narrow")
        r.model.slow = Slow(place: .machine("far"), why: .far(820)); r.window.setContentSize(NSSize(width: 560, height: 420)); await r.pause(0.5); take(r, "\(wish)-r-slow-least")
    }
    @Test func nothingYet() async {
        let wish = ProcessInfo.processInfo.environment["LINGER_THEME"] ?? "dusk"
        let r = Rig { $0.theme = wish }; defer { r.end() }; r.model.tab = .databases; r.model.databases.add(); await r.pause(0.5); take(r, "\(wish)-b-first")
    }
}
}
