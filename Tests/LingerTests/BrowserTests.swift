import AppKit
import LingerCore
import Testing
@testable import Linger

/// Looking at databases, without the window but with a real server.
extension Windows {
@MainActor @Suite(.serialized, .enabled(if: LivePostgres.isInstalled)) struct BrowserTests {
    func open(_ name: String = "dev", _ databases: [String: String] = [:], _ more: String = "") async -> (Rig, Browser) {
        let r = Rig(), all = databases.isEmpty ? [name: "shop"] : databases; Browser.readingTime = 0
        r.home.write("config/databases.conf", all.sorted { $0.key < $1.key }.map { "[\($0.key)]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \($0.value)\n\(more)\n" }.joined())
        r.model.databases.refresh(); let b = r.model.databases.browse(name); #expect(await r.wait { b.phase == .open }, "\(b.phase)"); return (r, b)
    }
    func settled(_ r: Rig, _ b: Browser) async { #expect(await r.wait { !b.isBusy }) }
    func go(_ r: Rig, _ b: Browser, _ table: String) async { b.go(to: b.catalog!.find(schema: nil, name: table)!); await settled(r, b) }
    func run(_ r: Rig, _ b: Browser, _ sql: String) async { b.sql = sql; b.run(); await settled(r, b) }
    func own(_ more: String = "") -> String { let name = LivePostgres.shopOfItsOwn(); if !more.isEmpty { _ = LivePostgres.psql(name, more) }; return name }
    func count(_ name: String, _ what: String = "plain") -> String { LivePostgres.psql(name, "select count(*) from \(what)") }
    func person(_ name: String, _ id: Int, _ column: String = "name") -> String { LivePostgres.psql(name, "select \(column) from users where id = \(id)") }
    /// Breaks off every connection there, but the one that does it.
    func cut(_ name: String) { _ = LivePostgres.psql("postgres", "select pg_terminate_backend(pid) from pg_stat_activity where datname = '\(name)'") }
    func place(_ b: Browser, _ row: Int, _ name: String) -> GridPlace { GridPlace(row: row, column: b.page.columns.firstIndex { $0.name == name }!) }
    func change(_ b: Browser, _ row: Int, _ name: String, _ value: String?) { b.change(row: row, column: place(b, row, name).column, to: value) }
    func column(_ b: Browser, _ name: String) -> [String?] { let i = b.page.columns.firstIndex { $0.name == name }!; return b.page.rows.map { $0[i] } }

    @Test func showsATable() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); let p = b.page
        #expect(b.sql == "select * from users order by created_at desc" && p.rows.count == 200 && p.hasMore && p.rows[0][0] == "1" && p.columns.map(\.name).prefix(4) == ["id", "email", "name", "status"])
        #expect(p.columns[0].isKey && p.columns[3].type == "varchar(20)" && Set(p.columns[3].values) == ["active", "pending", "failed", "archived"] && !p.columns[1].isKey)
        #expect(await r.wait { p.total == .exact(420) }, "\(String(describing: p.total))")
        b.more(); b.more(); await settled(r, b); #expect(p.rows.count == 400 && p.hasMore); b.more(); await settled(r, b); #expect(p.rows.count == 420 && !p.hasMore && Set(column(b, "id")).count == 420, "none twice, none missing")
        b.more(); #expect(!b.isBusy)
    }
    /// `entries`: without a database, so each is about the whole server.
    func servers(_ entries: String...) -> Rig { let r = Rig(); r.home.write("config/databases.conf", entries.map { "[\($0)]\nhost = \(LivePostgres.folder)\nuser = me\n" }.joined(separator: "\n")); r.model.databases.refresh(); return r }

    @Test func aServerShowsItsDatabases() async {
        let r = servers("dev"), d = r.model.databases; defer { r.end() }
        let s = d.browse("dev"); #expect(await r.wait { s.phase == .open }, "\(s.phase)"); let names = s.catalog?.databases ?? []; #expect(s.isServer && d.shown === s && names.contains("shop") && names.contains("postgres") && !names.contains("template1"), "there are several, so it asks which one")
        #expect(await r.wait { (s.sizes["shop"] ?? 0) > 1_000_000 }); #expect(d.memory("dev").databases == names)
        let b = d.browse("dev/shop"); #expect(await r.wait { b.phase == .open }, "\(b.phase)"); #expect(b.name == "dev/shop" && b.entry == "dev" && b.databaseName == "shop" && !b.isServer && b.catalog?.find(schema: nil, name: "users") != nil && b.catalog?.databases == names)
        #expect(d.browser("dev") == nil, "what led there isn't kept open"); await go(r, b, "users"); #expect(b.page.rows.count == 200)
        await run(r, b, "select 1 as one"); let own = LivePostgres.shopOfItsOwn(), c = d.browse("dev/" + own); #expect(await r.wait { c.phase == .open }, "\(c.phase)"); #expect(c.catalog?.databases.contains(own) == true && c.history.first?.text == "select 1 as one", "what was typed is there in all of them")
        d.leave(c); #expect(d.browse("dev").name == "dev/" + own, "next time it opens where you were"); #expect(d["dev/shop"]?.database == "shop" && d["dev/"]?.database == nil && d["other/shop"] == nil)
    }
    @Test func theSameDatabaseInAnotherPlace() async {
        let r = servers("dev", "staging", "prod"), d = r.model.databases; defer { r.end() }
        let b = d.browse("dev/shop"); #expect(await r.wait { b.phase == .open }); await go(r, b, "users"); b.add(.test("status", .is, "failed")); await settled(r, b)
        d.browse("staging"); #expect(await r.wait { d.shown?.name == "staging/shop" && d.shown?.page.rows.count == 70 }, "\(String(describing: d.shown?.name))"); #expect(d.shown?.sql == b.sql && d.browser("staging") == nil)
        d.browse("prod"); #expect(await r.wait { d.shown?.name == "prod/shop" && d.shown?.page.rows.count == 70 }); #expect(d.shown?.isCareful == true && d.isCareful("prod/shop") && d.isCareful("prod/anything"))
        let own = LivePostgres.shopOfItsOwn(), c = d.browse("dev/" + own); #expect(await r.wait { c.phase == .open && !c.isBusy })
        d.browse("staging"); #expect(d.shown?.name == "staging/shop", "there is none of that name, so it's the one used last"); d.browse("dev"); #expect(d.shown === c); d.browse(step: 1); #expect(d.shown?.entry == "staging"); d.browse(step: -1); #expect(d.shown === c)
    }
    @Test func aDatabaseThatHasGone() async {
        let r = servers("dev"), d = r.model.databases, own = LivePostgres.shopOfItsOwn(); defer { r.end() }
        let b = d.browse("dev/" + own); #expect(await r.wait { b.phase == .open && !b.isBusy }); d.leave(b); _ = LivePostgres.psql("shop", "drop database \(own) with (force)")
        d.browse("dev"); #expect(await r.wait { d.shown?.name == "dev" && d.shown?.phase == .open }, "\(String(describing: d.shown?.name))"); #expect(d.shown?.remark?.text == "\(own) isn’t there any more." && d.memory("dev").recentDatabases?.contains(own) == false && d.browser("dev/" + own) == nil)
    }
    @Test func onlyOneNeedsNoChoice() {
        #expect(Databases.only(["postgres", "shop"]) == "shop" && Databases.only(["shop"]) == "shop" && Databases.only(["postgres"]) == "postgres" && Databases.only(["a", "b"]) == nil && Databases.only([]) == nil)
    }
    @Test func theirNamesWorkEverywhere() async {
        let r = servers("dev", "prod"), d = r.model.databases; defer { r.end() }; let b = d.browse("dev/shop"); #expect(await r.wait { b.phase == .open && !b.isBusy })
        let all = r.model.extraDestinations(all: true); #expect(all.contains { $0.id == "db dev" } && all.contains { $0.id == "db dev/shop" && $0.title == "shop" && $0.detail == "on dev" } && all.contains { $0.id.hasPrefix("table dev/shop ") && $0.title == "users" }, "\(all.map(\.id))"); #expect(ranked(all, by: "dev shop") { [$0.title, $0.detail] }.first?.id == "db dev/shop")
        d.open(d["dev/shop"]!); #expect(r.model.workspace.terminals.last?.database == "dev/shop" && d.current(d["dev"]!).name == "dev/shop" && d.current(d["prod"]!).name == "prod")
    }
    @Test func anEntryWithADatabaseCanShowTheOthers() async {
        let (r, b) = await open(); defer { r.end() }; let d = r.model.databases; #expect(b.name == "dev" && b.databaseName == "shop" && !b.isServer && b.hasSeveral)
        let own = LivePostgres.shopOfItsOwn(), c = d.browse("dev/" + own); #expect(await r.wait { c.phase == .open && !c.isBusy }); #expect(d.name(of: "shop", on: "dev") == "dev" && d.name(of: own, on: "dev") == "dev/" + own); #expect(d.browse("dev") === c, "it is there already")
        r.home.write("config/databases.conf", ["dev", "staging"].map { "[\($0)]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = shop\n" }.joined(separator: "\n")); d.refresh()
        let s = d.browse("staging"); #expect(s.name == "staging" && s.databaseName == "shop"); #expect(await r.wait { s.phase == .open && !s.isBusy }); #expect(d.browse("dev") === c, "and where you were, while it is open"); d.leave(c); #expect(d.browse("dev").name == "dev", "from the beginning, it starts as the file says")
    }
    @Test func letsGoOfConnectionsYouHaveLeft() async {
        let r = servers("dev"), d = r.model.databases; defer { r.end() }; d.restsAfter = 0.3; let b = d.browse("dev/shop"); #expect(await r.wait { b.phase == .open && !b.isBusy }); await go(r, b, "users")
        let c = d.browse("dev/" + LivePostgres.shopOfItsOwn()); #expect(await r.wait { c.phase == .open && !c.isBusy }); #expect(await r.wait { !b.isConnected }, "with many databases there would soon be too many"); #expect(c.isConnected)
        #expect(d.browse("dev/shop") === b && b.page.rows.count == 200); b.sort(by: "id"); await settled(r, b); #expect(b.problem == nil && b.isConnected && b.page.rows[0][0] == "1")
    }
    @Test func clicksWriteTheSQL() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users")
        b.add(.test("status", .is, "failed")); await settled(r, b); #expect(b.sql == "select * from users where status = 'failed' order by created_at desc" && b.page.rows.count == 70 && b.page.total == .exact(70) && Set(column(b, "status")) == ["failed"])
        b.sort(by: "age"); await settled(r, b); b.sort(by: "age"); await settled(r, b); #expect(b.sql.hasSuffix("order by age desc nulls last") && column(b, "age")[0] == "66")
        b.search("asha"); await settled(r, b); #expect(b.sql.contains("(users.*)::text ilike '%asha%'") && column(b, "name").allSatisfy { $0!.hasPrefix("Asha") })
        b.search(""); b.remove(.test("status", .is, "failed")); await settled(r, b); #expect(b.sql == "select * from users order by age desc nulls last" && b.page.look?.conditions == [])
    }
    @Test func typedSQLLandsInTheSameGrid() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users")
        await run(r, b, "select * from users where age > 60 and lower(name) like 'b%' order by id"); #expect(b.page.look?.conditions == [.test("age", .more, "60"), .sql("lower(name) like 'b%'")] && b.page.columns[0].isKey, "it is still the table, so clicking goes on")
        b.sort(by: "email"); await settled(r, b); #expect(b.sql == "select * from users where age > 60 and lower(name) like 'b%' order by email")
        await run(r, b, "select status, count(*) from users group by 1 order by 2 desc;"); #expect(b.page.look == nil && b.page.rows.first == ["active", "210"] && b.page.columns.map(\.type) == ["varchar(20)", "bigint"] && b.sql == "select status, count(*) from users group by 1 order by 2 desc")
        b.sort(by: "count"); #expect(b.page.rows.map { $0[1] } == ["70", "70", "70", "210"], "numbers as numbers"); b.sort(by: "count"); #expect(b.page.rows[0][1] == "210" && b.page.sorted == .init("count", isDown: true))
        await run(r, b, "select i from (select generate_series(1, 100000) i) x"); #expect(b.page.rows.count == 1000 && b.page.hasMore && b.page.total == nil)
    }
    @Test func goesBackAndForward() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); b.page.cursor = GridPlace(row: 5, column: 2); await go(r, b, "orders"); b.add(.test("status", .is, "open")); await settled(r, b)
        #expect(b.canGoBack && !b.canGoForward); b.goBack(); #expect(b.sql == "select * from orders order by created_at desc" && !b.isBusy, "at once"); b.goBack(); #expect(b.page.table?.name == "users" && b.page.cursor == GridPlace(row: 5, column: 2) && b.sql.contains("users"))
        b.goForward(); b.goForward(); #expect(b.sql.contains("status = 'open'") && !b.canGoForward); b.goBack(); await go(r, b, "plain"); #expect(!b.canGoForward)
        await go(r, b, "plain"); b.goBack(); #expect(b.page.table?.name == "orders", "the same thing twice is one step")
    }
    @Test func linksLeadToRows() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "orders"); let i = b.page.columns.firstIndex { $0.name == "user_id" }!, who = b.page.rows[3][i]!
        #expect(b.page.columns[i].link?.target == ["id"] && b.leads(row: 3, column: i) && !b.leads(row: 3, column: 0)); b.follow(row: 3, column: i); await settled(r, b)
        #expect(b.sql == "select * from users where id = \(who)" && b.page.rows.count == 1 && b.page.cursor?.row == 0 && b.showsDetails)
        #expect(await r.wait { b.references.count == 2 && b.references.allSatisfy { $0.count != nil } }, "\(b.references)"); let o = b.references.first { $0.table.name == "orders" }!; #expect(o.count == 7 || o.count == 8, "\(o)")
        b.follow(o); await settled(r, b); #expect(b.sql == "select * from orders where user_id = \(who) order by created_at desc" && b.page.rows.count == o.count)
        await run(r, b, "select o.id, o.user_id, u.email from orders o join users u on u.id = o.user_id order by o.id limit 5"); #expect(await r.wait { b.page.columns[1].link != nil }, "in any result"); b.follow(row: 0, column: 1); await settled(r, b); #expect(b.sql == "select * from users where id = 2")
    }
    @Test func changesNeedReturn() async {
        let (r, b) = await open("dev", ["dev": LivePostgres.shopOfItsOwn()]); defer { r.end() }; await go(r, b, "users"); b.page.cursor = GridPlace(row: 2, column: 3); let database = r.model.databases["dev"]!.database!
        #expect(b.canChange(row: 2, column: 3)); b.change(row: 2, column: 3, to: "it's new"); #expect(b.sql == "update users set status = 'it''s new' where id = 3" && b.showsChanges && !b.isDraft && LivePostgres.psql(database, "select status from users where id = 3") != "it's new", "nothing has happened yet")
        b.takeBack(); #expect(b.sql == b.page.sql && !b.showsChanges); b.change(row: 2, column: 3, to: "it's new"); b.run(); await settled(r, b)
        #expect(LivePostgres.psql(database, "select status from users where id = 3") == "it's new" && b.sql == "select * from users order by created_at desc" && b.page.rows[2][3] == "it's new" && b.page.cursor == GridPlace(row: 2, column: 3) && b.remark?.text == "1 row changed" && b.remark?.button == "Put Back", "\(String(describing: b.remark))")
        b.act(); await settled(r, b); #expect(LivePostgres.psql(database, "select status from users where id = 3") == "pending" && b.page.rows[2][3] == "pending", "\(b.page.rows[2])")
        b.change(row: 0, column: 4, to: nil); #expect(b.sql == "update users set plan = null where id = 1"); b.takeBack(); b.change(row: 2, column: 4, to: nil); #expect(b.unsaved == 0 && !b.showsChanges, "it is null already")
        b.deleteRows(4...4); #expect(b.sql == "delete from users where id = 5"); b.takeBack(); b.duplicateRow(0); #expect(b.sql.hasPrefix("insert into users (email, name, status, plan") && !b.sql.contains("(id,"), "\(b.sql)"); b.takeBack()
        await go(r, b, "active_users"); #expect(!b.canChange(row: 0, column: 1)); await go(r, b, "plain"); #expect(!b.canChange(row: 0, column: 0), "no way to tell the rows apart")
        await run(r, b, "select email, id from users order by id limit 1"); #expect(await r.wait { b.canChange(row: 0, column: 0) }); b.change(row: 0, column: 0, to: "x"); #expect(b.sql == "update users set email = 'x' where id = 1")
    }
    @Test func dangerousThingsAskFirst() async {
        let (r, b) = await open("dev", ["dev": LivePostgres.shopOfItsOwn()]); defer { r.end() }; var asked: [String] = []; r.model.ask = { title, text, _, _, then in asked.append("\(title) \(text)"); then(false) }
        await go(r, b, "plain"); await run(r, b, "delete from plain"); #expect(asked == ["Run this on “dev”? This deletes every row in plain."] && b.sql == "delete from plain" && b.page.rows.count == 30)
        r.model.ask = { _, _, _, _, then in then(true) }; b.run(); await settled(r, b); #expect(b.page.rows.isEmpty && b.remark?.text == "30 rows deleted", "\(String(describing: b.remark))")
    }
    @Test func productionCanOnlyBeLookedAt() async {
        let name = LivePostgres.shopOfItsOwn(), (r, b) = await open("prod", ["prod": name]); defer { r.end() }; await go(r, b, "users"); #expect(!b.canChange(row: 0, column: 3) && b.isCareful)
        for sql in ["delete from plain where a = 1", "update users set name = 'x' where id = 1", "create table x ()"] { await run(r, b, sql); #expect(b.problem?.text == "prod is read-only here.", "\(String(describing: b.problem))") }
        for sql in ["begin", "set default_transaction_read_only = off", "commit"] { await run(r, b, sql); #expect(b.problem != nil) }
        await run(r, b, "select * from users where id = 1"); #expect(b.problem == nil && b.page.rows.count == 1 && LivePostgres.psql(name, "select count(*) from plain") == "30")
    }
    @Test func saysWhereAMistakeIs() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); await run(r, b, "select 'né😀', emial from users")
        #expect(b.problem?.text == "column \"emial\" does not exist" && b.problemRange == NSRange(location: 15, length: 5) && b.page.rows.count == 200 && b.sql == "select 'né😀', emial from users", "what was there stays"); b.sql = "select 1"; #expect(b.problem == nil)
        await run(r, b, "select 1; select x"); #expect(b.problemRange == NSRange(location: 17, length: 1)); await run(r, b, "  "); #expect(b.sql == b.page.sql, "an empty line is the way back")
        b.sql = "\\d orders"; b.run(); await settled(r, b); #expect(b.page.table?.name == "orders" && b.page.showsStructure && b.problem == nil); await run(r, b, "\\x"); #expect(b.problem?.text == "That is a command of psql. It works in the terminal." , "\(String(describing: b.problem))")
    }
    @Test func transactionsStayOpenAndSayso() async {
        let name = LivePostgres.shopOfItsOwn(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "plain"); await run(r, b, "begin; delete from plain where a > 10")
        #expect(b.isInTransaction && b.page.rows.count == 10 && LivePostgres.psql(name, "select count(*) from plain") == "30", "it sees its own changes"); await go(r, b, "users"); #expect(b.isInTransaction)
        b.endTransaction(keep: false); await settled(r, b); #expect(!b.isInTransaction && b.remark?.text == "Rolled back"); await go(r, b, "plain"); #expect(b.page.rows.count == 30)
        await run(r, b, "begin; delete from plain where a > 10"); b.endTransaction(keep: true); await settled(r, b); #expect(LivePostgres.psql(name, "select count(*) from plain") == "10" && b.remark?.text == "Committed")
    }
    @Test func remembersWhatWasTyped() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); await run(r, b, "select 1 as a"); await run(r, b, "select 2 as b"); await run(r, b, "alter user me password 'secret'"); b.sql = "select half"; await go(r, b, "plain")
        let secret = "alter user me password 'secret'"; #expect(b.history.map(\.text) == ["select half", secret, "select 2 as b", "select 1 as a"], "also what was never run: \(b.history)"); #expect(b.earlier() == "select half" && b.earlier() == secret && b.later() == "select half" && b.later() == nil)
        await r.pause(0.7); let again = r.openAgain(); #expect(again.databases.memory("dev").history.map(\.text) == ["select half", "select 2 as b", "select 1 as a"], "a password is never written down"); #expect( again.databases.memory("dev").last?.table.name == "plain")
    }
    @Test func comesBackAfterABreak() async {
        let name = LivePostgres.shopOfItsOwn(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); func cut() { _ = LivePostgres.psql("postgres", "select pg_terminate_backend(pid) from pg_stat_activity where datname = '\(name)'") }
        cut(); await go(r, b, "orders"); #expect(b.problem == nil && b.page.rows.count == 200, "\(String(describing: b.problem))")
        await run(r, b, "begin"); cut(); await run(r, b, "insert into plain values (1)"); #expect(b.problem?.text == "The connection broke off, and the open transaction with it. Nothing of it was kept." && !b.isInTransaction, "\(String(describing: b.problem))")
        cut(); await run(r, b, "insert into plain values (1)"); #expect(b.problem?.text == "The connection broke off. Look whether this was done before you run it again." && LivePostgres.psql(name, "select count(*) from plain") == "30", "\(String(describing: b.problem))")
        cut(); await run(r, b, "select 5 as a"); #expect(b.page.rows == [["5"]])
    }
    @Test func theSameTableElsewhere() async {
        let (r, b) = await open("dev", ["dev": "shop", "staging": "shop", "bare": "postgres"]); defer { r.end() }; await go(r, b, "users"); b.add(.test("status", .is, "failed")); await settled(r, b)
        let c = r.model.databases.browse("staging"); #expect(c !== b && r.model.databases.shown === c); #expect(await r.wait { c.phase == .open && !c.isBusy && c.page.look != nil }); #expect(c.sql == b.sql && c.page.rows.count == 70)
        let d = r.model.databases.browse("bare"); #expect(await r.wait { d.phase == .open && !d.isBusy }); #expect(d.page.look == nil && d.remark?.text == "bare has no table called users.", "\(String(describing: d.remark))")
        #expect(r.model.databases.browse("dev") === b && b.page.look?.conditions.count == 1)
    }
    @Test func saysHowMuchThereIs() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); #expect(await r.wait { b.page.countWords == "200 of 420 rows" }, "\(b.page.countWords)"); await run(r, b, "select * from users where id = 1"); #expect(b.page.countWords == "1 row"); await run(r, b, "select generate_series(1, 5000)"); #expect(b.page.countWords == "The first 1,000 rows")
        b.showOverview(); #expect(b.page.sql.isEmpty && b.canGoBack && b.sql.isEmpty); b.goBack(); #expect(b.page.countWords == "The first 1,000 rows"); b.sql = "\\dt"; b.run(); #expect(b.page.sql.isEmpty && b.problem == nil); await go(r, b, "plain"); b.goBack(); #expect(b.page.sql.isEmpty)
    }
    // MARK: Changing rows

    @Test func whatWillChangeIsMarked() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); change(b, 2, "status", "new"); #expect(b.changed == [place(b, 2, "status"): "new"]); b.sql += " and true"; #expect(b.isDraft && !b.showsChanges && b.waiting.count == 1 && b.changed.count == 1, "what is written in the line changes nothing about that")
        b.deleteRows(1...1); #expect(b.going == [1] && b.changed == [place(b, 2, "status"): "new"] && b.sql.hasSuffix(" and true"), "what was written stays where it is"); b.takeBack(); #expect(b.history.contains { $0.text.hasSuffix(" and true") }); #expect(b.going.isEmpty && b.changed.isEmpty && !b.isDraft && b.sql == b.page.sql && b.history.first?.text.contains("delete from users") == true, "several at once can be found again")
    }
    @Test func severalChangesAreSavedTogether() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users")
        change(b, 1, "name", "Zoë"); change(b, 2, "name", "Max"); change(b, 1, "plan", nil); #expect(b.sql == "update users set name = 'Zoë', plan = null where id = 2;\nupdate users set name = 'Max' where id = 3" && b.waiting.count == 2 && b.changed.count == 3 && b.changed[place(b, 1, "plan")] == .some(nil), "\(b.sql)"); #expect(person(name, 2) == "Chitra Iyer", "nothing has happened yet")
        b.sort(by: "email"); await settled(r, b); #expect(b.page.look?.order.first?.column == "email" && b.waiting.count == 2 && b.sql == b.page.sql, "they are still there when the rows are in another order, \(b.sql)"); #expect(b.changed.keys.allSatisfy { ["2", "3"].contains(b.page.rows[$0.row][0]) } && b.changed.isEmpty == !b.page.rows.contains { ["2", "3"].contains($0[0]) })
        b.reload(); await settled(r, b); #expect(b.waiting.count == 2); b.save(); await settled(r, b)
        #expect(person(name, 2) == "Zoë" && person(name, 3) == "Max" && person(name, 2, "plan is null") == "t" && b.waiting.isEmpty && b.changed.isEmpty && b.sql == b.page.sql && b.remark?.text == "2 rows changed" && b.remark?.button == "Put Back", "\(String(describing: b.problem)) \(String(describing: b.remark))")
        b.act(); await settled(r, b); #expect(person(name, 2) == "Chitra Iyer" && person(name, 3) == "Dev Okafor" && person(name, 2, "plan") == "team" && b.remark?.text == "2 rows changed" && b.remark?.button == nil, "\(String(describing: b.problem))")
    }
    @Test func oneThatFailsStopsThemAll() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); change(b, 1, "name", "Zoë"); change(b, 4, "age", "old"); b.save(); await settled(r, b)
        #expect(b.problem?.text == "invalid input syntax for type integer: \"old\"" && b.problem?.hint == "Nothing has been saved." && person(name, 2) == "Chitra Iyer" && b.waiting.count == 2 && b.page.cursor == place(b, 4, "age"), "\(String(describing: b.problem)) \(String(describing: b.page.cursor))"); #expect(b.problemRange.map { (b.sql as NSString).substring(with: $0) } == "'old'")
        change(b, 4, "age", "40"); #expect(b.problem == nil); b.save(); await settled(r, b); #expect(person(name, 2) == "Zoë" && person(name, 5, "age") == "40" && b.remark?.text == "2 rows changed")
    }
    @Test func takesBackOneStepAtATime() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); change(b, 1, "name", "A"); change(b, 1, "name", "B"); change(b, 2, "name", "C")
        b.takeBackLast(); #expect(b.sql == "update users set name = 'B' where id = 2"); b.takeBackLast(); #expect(b.changed == [place(b, 1, "name"): "A"]); b.takeBackLast(); #expect(b.waiting.isEmpty && b.sql == b.page.sql)
        change(b, 1, "name", "A"); change(b, 1, "name", "Chitra Iyer"); #expect(b.waiting.isEmpty && !b.isDraft, "as it was"); b.sql = "select half"; change(b, 1, "name", "A"); #expect(b.sql == "select half" && b.unsaved == 1, "what was written by hand stays there"); b.takeBack(); #expect(b.sql == "select half" && b.unsaved == 0); change(b, 1, "name", "A"); b.takeBackLast(); #expect(b.history.first?.text == "select half" && b.showsChanges && b.unsaved == 1, "first that goes, and then what waits can be seen"); b.takeBackLast(); #expect(b.unsaved == 0 && b.sql == b.page.sql)
    }
    @Test func changesAreNotLostByGoingElsewhere() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; let d = r.model.databases; await go(r, b, "users"); change(b, 1, "name", "Zoë"); #expect(d.unfinished.map(\.name) == ["dev"])
        await go(r, b, "orders"); #expect(b.waiting.count == 1 && b.hidden.count == 1 && b.sql == b.page.sql && b.remark == nil && d.unfinished.count == 1, "\(String(describing: b.remark))")
        b.showHidden(); await settled(r, b); #expect(b.page.table?.name == "users" && b.sql == "update users set name = 'Zoë' where id = 2" && b.changed.count == 1 && b.page.rows.count == 1 && b.hidden.isEmpty); b.goBack(); await settled(r, b); #expect(b.page.table?.name == "orders" && b.hidden.count == 1); b.goBack(); await settled(r, b); #expect(b.changed == [place(b, 1, "name"): "Zoë"] && b.hidden.isEmpty)
        b.save(); await settled(r, b); #expect(person(name, 2) == "Zoë" && d.unfinished.isEmpty); await go(r, b, "orders"); #expect(b.remark == nil && b.hidden.isEmpty)
    }
    @Test func changesWaitWhereverYouHaveBeen() async {
        let (r, b) = await open(); defer { r.end() }; let d = r.model.databases; await go(r, b, "plain"); await go(r, b, "users"); change(b, 1, "name", "Zoë"); b.goBack(); await settled(r, b); #expect(b.page.table?.name == "plain" && d.unfinished.count == 1)
        await go(r, b, "orders"); #expect(!b.canGoForward && d.unfinished.count == 1 && b.unsaved == 1, "where someone had been before is forgotten, but not this"); b.goBack(); await settled(r, b); #expect(b.page.table?.name == "plain" && !b.canGoBack && b.unsaved == 1); await go(r, b, "users"); #expect(b.changed == [place(b, 1, "name"): "Zoë"], "\(b.page.sql)")
    }
    @Test func quickClicksAllCount() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); let a = Condition.test("status", .is, "active"), p = Condition.test("plan", .is, "pro"), m = Condition.test("mood", .is, "happy"); b.add(a); b.add(p); b.add(m); await settled(r, b); #expect(b.page.look?.conditions == [a, p, m])
        b.remove(a); b.remove(p); await settled(r, b); #expect(b.page.look?.conditions == [m] && b.sql == b.page.sql, "\(b.sql)"); b.replace(m, with: [a]); b.replace(m, with: [p]); await settled(r, b); #expect(b.page.look?.conditions == [a], "it was already another one by then, \(b.sql)"); b.sort(by: "age"); b.remove(a); b.search("b"); await settled(r, b); #expect(b.page.look?.conditions == [] && b.page.look?.search == "b" && b.page.look?.order.first?.column == "age", "\(b.sql)")
    }
    @Test func someoneElseWasFaster() async {
        let name = own("insert into users (email, name, status, created_at) values ('x@example.com', 'Max', 'active', now() + interval '1 day')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); change(b, 2, "name", "Zoë"); #expect(b.page.rows[2][0] == "2")
        _ = LivePostgres.psql(name, "update users set name = 'Other' where id = 2"); b.save(); await settled(r, b); #expect(b.problem?.text == "Someone has changed name meanwhile. It is “Other” now." && b.problem?.hint?.hasPrefix("Nothing has been saved.") == true && person(name, 2) == "Other" && b.page.rows[2][2] == "Other" && b.waiting.count == 1, "\(String(describing: b.problem))")
        b.save(); await settled(r, b); #expect(b.problem == nil && person(name, 2) == "Zoë", "now they have seen it"); _ = LivePostgres.psql(name, "update users set name = 'Third' where id = 2"); b.act(); await settled(r, b); #expect(b.problem?.text == "Someone has changed name meanwhile. It is “Third” now." && b.problem?.hint == "Nothing has been put back." && person(name, 2) == "Third", "\(String(describing: b.problem))")
        change(b, 0, "name", "Zoë"); change(b, 3, "name", "Ida"); _ = LivePostgres.psql(name, "delete from users where name = 'Max'"); b.save(); await settled(r, b); #expect(b.problem?.text == "One of these rows isn’t there any more." && b.waiting.count == 1 && person(name, 3) == "Dev Okafor", "\(String(describing: b.problem)) \(b.sql)")
        b.takeBack(); _ = LivePostgres.psql(name, "update users set name = 'Zoë' where id = 2"); change(b, 1, "name", "Zoë"); b.save(); await settled(r, b); #expect(b.waiting.isEmpty && b.problem == nil && b.remark?.text == "It is like that already.", "\(String(describing: b.problem)) \(b.page.rows[1])")
    }
    @Test func rowsCanBeDoubledAndTakenOut() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); let all = count(name, "orders"), n = Int(all)!
        b.duplicateRow(0); #expect(b.sql.hasPrefix("insert into orders (user_id, status") && b.waiting.count == 1); b.save(); await settled(r, b); #expect(count(name, "orders") == "\(n + 1)" && b.remark?.text == "1 row added" && b.remark?.button == "Put Back", "\(String(describing: b.problem))"); b.act(); await settled(r, b); #expect(count(name, "orders") == all && b.remark?.text == "1 row deleted")
        await go(r, b, "empty"); await run(r, b, "insert into empty values (1, 'a'), (2, 'b'), (3, 'c')"); #expect(b.page.rows.count == 3 && b.remark?.text == "3 rows added"); b.deleteRows(0...1); #expect(b.going == [0, 1] && b.sql == "delete from empty where id = 3;\ndelete from empty where id = 2"); b.save(); await settled(r, b); #expect(b.page.rows.map { $0[0] } == ["1"] && b.remark?.text == "2 rows deleted" && b.remark?.button == nil, "\(b.page.rows)")
    }
    @Test func changesWorkInAnyResult() async {
        let name = own("create function tidy() returns trigger language plpgsql as $$ begin new.name := trim(new.name); return new; end $$; create trigger tidy before update on users for each row execute function tidy()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await run(r, b, "select o.id, u.id, u.name from orders o join users u on u.id = o.user_id where u.id in (2, 3) order by o.id limit 6"); #expect(await r.wait { b.canChange(row: 0, column: 2) }); let who = b.page.rows[0][1]!
        b.change(row: 0, column: 2, to: "  Zoë "); #expect(b.changed.count == b.page.rows.count { $0[1] == who }, "wherever this one is"); b.save(); await settled(r, b); #expect(person(name, Int(who)!) == "Zoë" && b.page.rows.allSatisfy { $0[1] != who || $0[2] == "Zoë" } && b.page.look == nil && b.remark?.button == "Put Back", "as the server has it, \(b.page.rows)")
        change(b, 0, "name", "x"); b.reload(); await settled(r, b); #expect(b.waiting.count == 1 && b.problem == nil && b.changed.count == b.page.rows.count { $0[1] == b.page.rows[0][1] } && b.sql == b.page.sql, "\(String(describing: b.problem)) \(b.changed)")
    }

    // MARK: Running things

    @Test func onceIsEnough() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users")
        b.sql = "insert into plain select 99 from pg_sleep(0.2)"; b.run(); b.run(); await r.pause(0.1); b.run(); await settled(r, b); #expect(count(name) == "31" && b.remark?.text == "1 row added")
        change(b, 1, "name", "Zoë"); b.save(); b.run(); b.save(); await settled(r, b); #expect(b.problem == nil && b.remark?.button == "Put Back"); b.act(); b.act(); await settled(r, b); #expect(b.problem == nil && person(name, 2) == "Chitra Iyer")
        await run(r, b, "begin"); await run(r, b, "insert into plain values (100)"); b.endTransaction(keep: true); b.endTransaction(keep: true); await settled(r, b); #expect(!b.isInTransaction && b.remark?.text == "Committed" && count(name) == "32")
    }
    @Test func whatWasDoneIsSaidEvenWithoutTheRows() async {
        let name = own("create table switch (is_off boolean); insert into switch values (false); create function odd() returns setof plain language plpgsql stable as $$ begin if (select is_off from switch) then raise 'it is off'; end if; return query select * from plain; end $$; create view odd as select * from odd()")
        let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "odd"); #expect(b.page.rows.count == 30); await run(r, b, "update switch set is_off = true where not is_off"); #expect(b.problem == nil && b.remark?.text == "1 row changed. The rows here couldn’t be loaded again: it is off", "\(String(describing: b.remark)) \(String(describing: b.problem))")
    }
    @Test func whatIsBegunIsFinishedAndHeardOf() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "plain")
        b.sql = "update plain set b = 'x' from pg_sleep(0.3) where a = 1"; b.run(); await r.pause(0.1); await go(r, b, "users"); #expect(b.page.table?.name == "users" && b.remark?.text == "1 row changed" && LivePostgres.psql(name, "select b from plain where a = 1") == "x", "\(String(describing: b.remark))")
        b.goBack(); #expect(await r.wait { b.page.rows.contains(["1", "x"]) && !b.isBusy }, "what may have changed is read again"); #expect(b.remark == nil)
        b.sql = "update plain set a = 1 / (a - 1) from pg_sleep(0.3) where a = 1"; b.run(); await r.pause(0.1); await go(r, b, "orders"); #expect(b.page.table?.name == "orders" && b.problem?.text == "division by zero", "\(String(describing: b.problem))")
        // It hasn't even begun when someone goes on.
        b.sql = "select pg_sleep(5)"; b.run(); await r.pause(0.1); b.sql = "insert into plain values (31)"; b.run(); await go(r, b, "users"); #expect(count(name) == "31" && b.remark?.text == "1 row added" && b.page.table?.name == "users", "\(String(describing: b.remark))")
        // Or goes on writing.
        b.sql = "insert into plain select 32 from pg_sleep(0.2)"; b.run(); b.sql = "select 5 as later"; await settled(r, b); #expect(b.sql == "select 5 as later" && b.remark?.text == "1 row added" && count(name) == "32")
    }
    @Test func saysWhenNobodyKnows() async {
        let name = own("create function slow() returns trigger language plpgsql as $$ begin perform pg_sleep(1.2); return null; end $$; create constraint trigger slow after update on users deferrable initially deferred for each row execute function slow()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let unknown = "The connection broke off. Look whether this was done before you run it again."
        b.sql = "update plain set b = 'x' from pg_sleep(3) where a = 1"; b.run(); await r.pause(0.3); cut(name); await settled(r, b); #expect(b.problem?.text == unknown && b.sql.hasPrefix("update plain"), "\(String(describing: b.problem))")
        await run(r, b, "begin"); await run(r, b, "update users set name = 'x' where id = 2"); b.endTransaction(keep: true); await r.pause(0.4); cut(name); await settled(r, b); #expect(b.problem?.text == unknown && !b.isInTransaction, "\(String(describing: b.problem))")
        change(b, 1, "name", "Zoë"); b.save(); await r.pause(0.4); cut(name); await settled(r, b); #expect(b.problem == nil && b.unsaved == 0 && person(name, 2) == "Zoë", "nothing had been kept yet, so it is simply done once more: \(String(describing: b.problem?.text))")
        b.sql = "update plain set b = 'x' from pg_sleep(5) where a = 1"; b.run(); await r.pause(0.2); b.stop(); await settled(r, b); #expect(b.problem?.text == "Stopped. Nothing was changed.", "\(String(describing: b.problem))")
        // The server doesn't answer any more, not even to that.
        await run(r, b, "select pg_backend_pid()"); let pid = Int32(b.page.rows[0][0]!)!; b.sql = "update plain set b = 'y' from pg_sleep(0.4) where a = 2"; b.run(); await r.pause(0.2); kill(pid, SIGSTOP); b.stop(); #expect(await r.wait { !b.isBusy }); kill(pid, SIGCONT); #expect(b.problem?.text == unknown, "\(String(describing: b.problem))")
    }
    @Test func aTransactionSurvivesMistakesAndClicks() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "plain"); await run(r, b, "begin; delete from plain where a > 10"); await run(r, b, "select x"); #expect(b.problem != nil && b.isInTransaction && !b.isTransactionBroken, "a mistake costs nothing")
        await go(r, b, "users"); change(b, 1, "name", "Zoë"); b.save(); await settled(r, b); #expect(b.remark?.text == "1 row changed" && person(name, 2) == "Chitra Iyer" && b.page.rows[1][2] == "Zoë" && b.isInTransaction, "\(String(describing: b.problem))"); b.save(to: URL(fileURLWithPath: LivePostgres.folder + "/in.csv")); await settled(r, b); #expect(b.isInTransaction && b.remark?.text == "420 rows saved to in.csv", "\(String(describing: b.remark))")
        await run(r, b, "rollback to nowhere"); #expect(b.isTransactionBroken); await go(r, b, "orders"); #expect(b.problem?.text == "Something in the open transaction failed. Roll it back first." && b.isTransactionBroken && b.page.table?.name == "users"); b.endTransaction(keep: false); await settled(r, b); #expect(!b.isInTransaction && !b.isTransactionBroken && count(name) == "30")
    }
    @Test func aFunctionCanChangeThings() async {
        let name = own("create function add_one() returns int language sql as 'insert into plain values (99) returning a'"), (r, b) = await open("dev", ["dev": name, "prod": name]); defer { r.end() }; await run(r, b, "select add_one()"); #expect(b.page.rows == [["99"]] && b.page.isOnce && count(name) == "31", "\(String(describing: b.problem))"); b.reload(); await settled(r, b); #expect(count(name) == "31")
        await run(r, b, "select set_config('search_path', 'audit', false)"); await run(r, b, "select count(*) from log"); #expect(b.page.rows == [["40"]], "as in psql, \(String(describing: b.problem))")
        let p = r.model.databases.browse("prod"); #expect(await r.wait { p.phase == .open && !p.isBusy }); await run(r, p, "select add_one()"); #expect(p.problem?.text == "prod is read-only here." && count(name) == "31", "\(String(describing: p.problem))"); await run(r, p, "select set_config('default_transaction_read_only', 'off', false)"); await run(r, p, "select add_one()"); #expect(p.problem?.text == "prod is read-only here." && count(name) == "31")
        for sql in ["select * from users where (true; commit; delete from plain)", "select 1; select add_one()", "copy plain to program 'cat'"] { await run(r, p, sql); #expect(p.problem != nil, "\(sql)") }; #expect(count(name) == "31")
    }
    @Test func aScriptSaysHowFarItCame() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "plain"); let script = "update plain set b = 'x' where a = 1; insert into plain values (31), (32); update plain set c = 1 where a = 2"
        await run(r, b, script); #expect(b.problem?.text == "column \"c\" of relation \"plain\" does not exist" && b.problem?.hint == "Everything before it was done: 1 row changed, 2 rows added." && count(name) == "32" && b.sql == script && b.page.rows.count == 32, "\(String(describing: b.problem))"); #expect(b.problemRange?.location == (script as NSString).range(of: "c = 1").location)
        await run(r, b, "update plain set b = 'y' where a = 1; insert into plain values (33); delete from plain where a > 30; insert into plain values (34); create table made (a int)"); #expect(b.remark?.text == "1 row changed, 2 rows added, 3 rows deleted, create table done" && b.catalog?.find(schema: nil, name: "made") != nil, "\(String(describing: b.remark)) \(String(describing: b.problem))")
        var asked: [String] = []; r.model.ask = { _, text, _, _, then in asked.append(text); then(false) }; await run(r, b, "delete from plain; truncate orders cascade"); #expect(asked == ["This deletes every row in plain. This empties orders."])
    }
    @Test func whatIsTypedIsWhatIsAsked() async {
        let name = own("alter table users drop column plan cascade"), (r, b) = await open("dev", ["dev": "shop", "staging": name]); defer { r.end() }; await go(r, b, "users"); func wrong() -> String? { b.problemRange.map { (b.sql as NSString).substring(with: $0) } }
        await run(r, b, "select * from users where emial = 'a'"); #expect(b.problem?.text == "column \"emial\" does not exist" && wrong() == "emial" && b.page.rows.count == 200, "\(String(describing: b.problem))"); await run(r, b, "select * from users where id = 1 and lower(emial) = 'x'"); #expect(b.problem?.text == "column \"emial\" does not exist" && wrong() == "emial")
        await run(r, b, "select * from users where plan <> 'pro'"); #expect(b.page.rows.count == 200 && !column(b, "plan").contains(nil) && b.page.look != nil); await run(r, b, "select * from users where ctid = '(0,1)'"); #expect(b.page.rows.count == 1)
        await go(r, b, "users"); b.add(.test("plan", .is, "pro")); b.add(.test("status", .is, "failed")); await settled(r, b); let s = r.model.databases.browse("staging"); #expect(await r.wait { s.phase == .open && !s.isBusy }); #expect(s.page.look?.conditions == [.test("status", .is, "failed")] && s.remark?.text == "There is no plan in users here, so it doesn’t narrow anything down.", "\(String(describing: s.remark)) \(String(describing: s.problem)) \(s.sql) \(String(describing: s.page.look)) from \(String(describing: b.page.look))")
    }
    @Test func whatIsSetForAConnectionIsKept() async {
        let r = servers("dev"), d = r.model.databases, name = own(); defer { r.end() }; d.restsAfter = 0.3; let b = d.browse("dev/" + name); #expect(await r.wait { b.phase == .open && !b.isBusy }); await run(r, b, "set search_path to audit"); #expect(b.remark?.text == "Set, for as long as this connection lasts"); await run(r, b, "select count(*) from log"); #expect(b.page.rows == [["40"]])
        b.go(to: b.catalog!.find(schema: "public", name: "users")!); await settled(r, b); #expect(b.sql == "select * from public.users order by created_at desc" && b.page.rows.count == 200, "\(b.sql) \(String(describing: b.problem))"); let c = d.browse("dev/shop"); #expect(await r.wait { c.phase == .open && !c.isBusy }); await r.pause(0.7); #expect(b.isConnected, "closing it would undo it"); d.browse("dev/" + name)
        cut(name); await run(r, b, "select 1 as x"); #expect(b.problem?.text.hasPrefix("The connection broke off, and with it what was set for it.") == true, "\(String(describing: b.problem))"); await run(r, b, "insert into log values (999, 1, 'x')"); #expect(b.problem?.text == "relation \"log\" does not exist" && count(name, "audit.log") == "40", "\(String(describing: b.problem))"); await run(r, b, "insert into audit.log values (999, 1, 'x')"); #expect(count(name, "audit.log") == "41" && b.problem == nil)
        await run(r, b, "create temp table mine as select 7 as a"); await run(r, b, "select * from mine"); #expect(b.page.rows == [["7"]])
    }
    @Test func aChangedFileIsTakenSeriously() async {
        let one = own(), two = own("insert into users (email, status) values ('only@here', 'new')"), (r, b) = await open("dev", ["dev": one]), d = r.model.databases; defer { r.end() }; await go(r, b, "users"); func write(_ database: String, _ more: String = "") { r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \(database)\n\(more)"); d.refresh() }
        write(one); #expect(d.shown === b, "nothing about it has changed"); write(two); #expect(await r.wait { d.shown !== b && d.shown?.phase == .open && d.shown?.isBusy == false }); let c = d.shown!; #expect(c.databaseName == two && c.page.table?.name == "users" && c.page.rows.contains { $0.contains("only@here") } && !b.isConnected, "\(c.sql)"); #expect(c.remark?.text == "Connected anew, because the file says something else about it now.")
        await run(r, c, "begin"); write(one); #expect(d.shown === c, "not while something is open there"); c.endTransaction(keep: false); await settled(r, c); d.refresh(); #expect(await r.wait { d.shown?.databaseName == one && d.shown?.phase == .open && d.shown?.isBusy == false }); write(one, "careful = yes"); #expect(await r.wait { d.shown?.isCareful == true && d.shown?.phase == .open && d.shown?.isBusy == false })
        // The file can be a link to one that is kept elsewhere.
        let file = r.home.url.appendingPathComponent("config/databases.conf"), real = r.home.url.appendingPathComponent("elsewhere.conf"); try? FileManager.default.moveItem(at: file, to: real); try? FileManager.default.createSymbolicLink(at: file, withDestinationURL: real); d.refresh(); try? Data("[other]\nhost = x\n".utf8).write(to: real); d.refresh(); #expect(d.all.map(\.name) == ["other"])
    }
    @Test func asksBeforeSomethingIsLost() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]), d = r.model.databases; defer { r.end() }; var asked: [String] = [], answer = false; r.model.ask = { title, text, button, _, then in asked.append("\(title) \(text) [\(button ?? "")]"); then(answer) }
        await run(r, b, "begin"); b.leave(); #expect(asked == ["Disconnect “dev”? A transaction is still open on “dev”, so what it has changed will be undone. [Disconnect]"] && d.shown === b, "\(asked)"); d.change(d["dev"]!); d.form?.port = "5433"; #expect(!d.save() && asked.count == 2 && d.shown === b && d.form != nil, "\(asked)"); d.cancel(); b.endTransaction(keep: false); await settled(r, b)
        await go(r, b, "users"); change(b, 1, "name", "Zoë"); asked = []; d.disconnect("dev"); #expect(asked == ["Disconnect “dev”? 1 change on “dev” isn’t saved and will be lost. [Disconnect]"] && d.shown === b, "\(asked)"); answer = true; d.disconnect("dev"); #expect(d.shown == nil && d.browser("dev") == nil && person(name, 2) == "Chitra Iyer")
    }
    @Test func savesWhileYouGoOn() async {
        let name = own("create view many as select i, pg_sleep(0.004) is null as x from generate_series(1, 150) i"), (r, b) = await open("dev", ["dev": name]), file = URL(fileURLWithPath: LivePostgres.folder + "/many.csv"); defer { r.end() }; b.sql = "select * from many limit 1"; b.run(); await settled(r, b); b.sql = "select * from many"; b.run(); await settled(r, b)
        b.save(to: file); #expect(b.saving == "many.csv"); await go(r, b, "users"); #expect(b.page.rows.count == 200 && b.saving == "many.csv", "clicking goes on meanwhile"); #expect(await r.wait { b.saving == nil }); #expect(b.remark?.text == "150 rows saved to many.csv" && b.remark?.button == "Show It", "\(String(describing: b.problem))"); #expect((try? String(contentsOf: file, encoding: .utf8))?.hasPrefix("i,x\n1,f\n") == true)
        b.goBack(); b.save(to: file); await r.pause(0.1); b.stopSaving(); #expect(await r.wait { b.saving == nil }); #expect(b.remark == nil && b.problem == nil)
    }
    @Test func aStatementWorksAsSoonAsTheServerDoes() async {
        let r = Rig(); defer { r.end() }; r.home.write("config/databases.conf", "[dev]\nhost = /nowhere\nuser = me\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev"); #expect(await r.wait { if case .failed = b.phase { true } else { false } }); r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = shop\n"); r.model.databases.refresh(); let c = r.model.databases.shown!; #expect(await r.wait { c.phase == .open && !c.isBusy }, "\(c.phase)"); await run(r, c, "select 1 as a"); #expect(c.page.rows == [["1"]] && c.phase == .open)
    }
    @Test func aServerCanComeLater() async {
        let r = Rig(), there = LivePostgres.folder + "-later"; defer { r.end(); try? FileManager.default.removeItem(atPath: there) }; func hasFailed(_ b: Browser) -> Bool { if case .failed = b.phase { true } else { false } }
        r.home.write("config/databases.conf", "[dev]\nhost = \(there)\nuser = me\ndatabase = shop\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev"); #expect(await r.wait { hasFailed(b) }); b.sql = "select 1 as a"; b.run(); #expect(await r.wait { hasFailed(b) && !b.isBusy }); #expect(b.sql == "select 1 as a", "\(b.sql)")
        try? FileManager.default.createSymbolicLink(atPath: there, withDestinationPath: LivePostgres.folder); b.run(); #expect(await r.wait { b.page.rows == [["1"]] && b.phase == .open && !b.isBusy }, "\(b.phase) \(String(describing: b.problem))"); #expect(b.catalog?.find(schema: nil, name: "users") != nil && b.problem == nil)
    }
    @Test func cannotConnect() async {
        let r = Rig(); defer { r.end() }; r.home.write("config/databases.conf", "[dev]\nhost = /nowhere\nuser = me\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev")
        #expect(await r.wait { if case .failed = b.phase { true } else { false } }); #expect(b.phase == .failed("No such file or directory. Is the server running locally and accepting connections on that socket?") || "\(b.phase)".contains("No such file"), "\(b.phase)")
        r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = shop\n"); r.model.databases.refresh(); #expect(await r.wait { r.model.databases.shown?.phase == .open }, "what the file says now is tried at once")
    }
}
}
