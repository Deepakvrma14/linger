import AppKit
import LingerCore
import Testing
@testable import Linger

/// Looking at databases, without the window but with a real server.
extension Windows {
@MainActor @Suite(.serialized, .enabled(if: LivePostgres.isInstalled)) struct BrowserTests {
    private func open(_ name: String = "dev", _ databases: [String: String] = [:], _ more: String = "") async -> (Rig, Browser) {
        let r = Rig(), all = databases.isEmpty ? [name: "shop"] : databases
        r.home.write("config/databases.conf", all.sorted { $0.key < $1.key }.map { "[\($0.key)]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \($0.value)\n\(more)\n" }.joined())
        r.model.databases.refresh(); let b = r.model.databases.browse(name); #expect(await r.wait { b.phase == .open }, "\(b.phase)"); return (r, b)
    }
    private func settled(_ r: Rig, _ b: Browser) async { #expect(await r.wait { !b.isBusy }) }
    private func go(_ r: Rig, _ b: Browser, _ table: String) async { b.go(to: b.catalog!.find(schema: nil, name: table)!); await settled(r, b) }
    private func run(_ r: Rig, _ b: Browser, _ sql: String) async { b.sql = sql; b.run(); await settled(r, b) }
    private func column(_ b: Browser, _ name: String) -> [String?] { let i = b.page.columns.firstIndex { $0.name == name }!; return b.page.rows.map { $0[i] } }

    @Test func showsATable() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); let p = b.page
        #expect(b.sql == "select * from users order by created_at desc" && p.rows.count == 200 && p.hasMore && p.rows[0][0] == "1" && p.columns.map(\.name).prefix(4) == ["id", "email", "name", "status"])
        #expect(p.columns[0].isKey && p.columns[3].type == "varchar(20)" && Set(p.columns[3].values) == ["active", "pending", "failed", "archived"] && !p.columns[1].isKey)
        #expect(await r.wait { p.total == .exact(420) }, "\(String(describing: p.total))")
        b.more(); b.more(); await settled(r, b); #expect(p.rows.count == 400 && p.hasMore); b.more(); await settled(r, b); #expect(p.rows.count == 420 && !p.hasMore && Set(column(b, "id")).count == 420, "none twice, none missing")
        b.more(); #expect(!b.isBusy)
    }
    /// `entries`: without a database, so each is about the whole server.
    private func servers(_ entries: String...) -> Rig { let r = Rig(); r.home.write("config/databases.conf", entries.map { "[\($0)]\nhost = \(LivePostgres.folder)\nuser = me\n" }.joined(separator: "\n")); r.model.databases.refresh(); return r }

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
    @Test func canBeKeptFromChangingAnything() async {
        let name = LivePostgres.shopOfItsOwn(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        r.model.databases.onlyLooks = true; await go(r, b, "users"); #expect(!b.canChange(row: 0, column: 3) && !b.canChange(row: 0) && !b.isCareful)
        for sql in ["delete from plain where a = 1", "begin", "set search_path to x", "create table made_by_this (a int)", "select setval(pg_get_serial_sequence('users', 'id'), 9999)"] { await run(r, b, sql); #expect(b.problem?.text == Browser.onlyLooks, "\(sql): \(String(describing: b.problem))") }
        await run(r, b, "select count(*) from users"); #expect(b.problem == nil && b.page.rows == [["420"]])
        #expect(LivePostgres.psql(name, "select to_regclass('made_by_this') is null") == "t")
    }
    @Test func clicksWriteTheSQL() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users")
        b.add(.test("status", .is, "failed")); await settled(r, b); #expect(b.sql == "select * from users where status = 'failed' order by created_at desc" && b.page.rows.count == 70 && b.page.total == .exact(70) && Set(column(b, "status")) == ["failed"])
        b.sort(by: "age"); await settled(r, b); b.sort(by: "age"); await settled(r, b); #expect(b.sql.hasSuffix("order by age desc nulls last") && column(b, "age")[0] == "66")
        b.search("asha"); await settled(r, b); #expect(b.sql.contains("(users.*)::text ilike '%asha%'") && column(b, "name").allSatisfy { $0!.hasPrefix("Asha") })
        b.search(""); b.remove(0); await settled(r, b); #expect(b.sql == "select * from users order by age desc nulls last" && b.page.look?.conditions == [])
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
        #expect(b.canChange(row: 2, column: 3)); b.change(row: 2, column: 3, to: "it's new"); #expect(b.sql == "update users set status = 'it''s new' where id = 3" && b.isDraft && LivePostgres.psql(database, "select status from users where id = 3") != "it's new", "nothing has happened yet")
        b.takeBack(); #expect(b.sql == b.page.sql && !b.isDraft); b.change(row: 2, column: 3, to: "it's new"); b.run(); await settled(r, b)
        #expect(LivePostgres.psql(database, "select status from users where id = 3") == "it's new" && b.sql == "select * from users order by created_at desc" && b.page.rows[2][3] == "it's new" && b.page.cursor == GridPlace(row: 2, column: 3) && b.remark?.text == "1 row changed" && b.remark?.button == "Put Back", "\(String(describing: b.remark))")
        b.act(); await settled(r, b); #expect(LivePostgres.psql(database, "select status from users where id = 3") == "pending" && b.page.rows[2][3] == "pending", "\(b.page.rows[2])")
        b.change(row: 0, column: 4, to: nil); #expect(b.sql == "update users set plan = null where id = 1"); b.takeBack(); b.change(row: 2, column: 4, to: nil); #expect(!b.isDraft, "it is null already")
        b.deleteRow(4); #expect(b.sql == "delete from users where id = 5"); b.takeBack(); b.duplicateRow(0); #expect(b.sql.hasPrefix("insert into users (email, name, status, plan") && !b.sql.contains("(id,"), "\(b.sql)"); b.takeBack()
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
        #expect(b.history.map(\.text) == ["select half", "select 2 as b", "select 1 as a"], "also what was never run, but no passwords: \(b.history)"); #expect(b.earlier() == "select half" && b.earlier() == "select 2 as b" && b.later() == "select half" && b.later() == nil)
        await r.pause(0.7); let again = r.openAgain(); #expect(again.databases.memory("dev").history.map(\.text) == b.history.map(\.text) && again.databases.memory("dev").last?.table.name == "plain")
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
    @Test func whatWillChangeIsMarked() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); b.change(row: 2, column: 3, to: "new"); #expect(b.pending == .init(row: 2, column: 3, value: "new")); b.sql += " "; #expect(b.pending == nil, "changed by hand, it may do something else")
        b.deleteRow(1); #expect(b.pending == .init(row: 1, column: nil, value: nil)); b.takeBack(); #expect(b.pending == nil); b.change(row: 2, column: 3, to: "new"); await go(r, b, "orders"); #expect(b.pending == nil)
    }
    @Test func cannotConnect() async {
        let r = Rig(); defer { r.end() }; r.home.write("config/databases.conf", "[dev]\nhost = /nowhere\nuser = me\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev")
        #expect(await r.wait { if case .failed = b.phase { true } else { false } }); #expect(b.phase == .failed("No such file or directory. Is the server running locally and accepting connections on that socket?") || "\(b.phase)".contains("No such file"), "\(b.phase)")
        r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = shop\n"); r.model.databases.refresh(); b.tryAgain(); #expect(await r.wait { b.phase == .open })
    }
}
}
