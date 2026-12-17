import AppKit
import LingerCore
import Testing
@testable import Linger

/// What has been changed and isn't saved yet: it is never lost, never saved without being asked to, and one step back is always the last one.
extension Windows.BrowserTests {
    private func rowID(_ b: Browser, _ row: Int = 0) -> Int { Int(column(b, "id")[row]!)! }
    private func said(_ b: Browser) -> String { "it says: " + [b.problem?.text, b.problem?.hint, b.remark?.text, b.remark?.button].compactMap(\.self).joined(separator: " / ") }
    /// Someone else does this, and lets go of it only after a while.
    private func during(_ name: String, _ sql: String, _ seconds: Double) -> Task<String, Never> { Task.detached { LivePostgres.psql(name, "begin; \(sql); select pg_sleep(\(seconds)); commit") } }
    private func file(_ r: Rig, _ database: String, user: String = "me") { r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = \(user)\ndatabase = \(database)\n"); r.model.databases.refresh() }
    private func open(as user: String, _ name: String) async -> (Rig, Browser) { let r = Rig(); file(r, name, user: user); let b = r.model.databases.browse("dev"); #expect(await r.wait { b.phase == .open }, "\(b.phase)"); return (r, b) }
    private func remove(_ id: Int) -> String { "delete from orders where user_id = \(id); delete from audit.log where who = \(id); delete from users where id = \(id)" }
    private static let newOnTop = "insert into users (email, name, status, created_at) values ('new@example.com', 'New', 'active', now() + interval '1 day')"

    // MARK: Taken back, and done all the same

    @Test func takeAllBackWhileItIsSaving() async {
        let name = own("insert into empty values (1, 'a'), (2, 'b')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "empty")
        let other = during(name, "select * from empty for update", 1.5); await r.pause(0.5)
        b.deleteRows(0...1); b.save(); await r.pause(0.4); #expect(b.isChanging); b.takeBack(); #expect(b.unsaved == 0 && b.going.isEmpty)
        _ = await other.value; await settled(r, b); #expect(count(name, "empty") == "2", "\(count(name, "empty")) of 2 rows are left, \(said(b))")
    }
    @Test func escWhileItIsSavingStopsThat() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id)
        let other = during(name, "select id from users where id = \(id) for update", 1.2); await r.pause(0.5)
        change(b, 0, "name", "Mine"); b.save(); await r.pause(0.1); #expect(b.isSaving); b.takeBackLast(); _ = await other.value; await settled(r, b)
        #expect(person(name, id) == old && b.unsaved == 1 && b.problem?.text == "Stopped." && b.problem?.hint == "Nothing has been saved.", "it is \(person(name, id)), \(b.unsaved) unsaved, \(said(b))"); b.takeBackLast(); #expect(b.unsaved == 0 && b.problem == nil && !b.isSaving)
    }

    // MARK: Saved without being asked to

    @Test func aSecondReturnSavesNothing() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id)
        change(b, 0, "name", "Mine"); b.sql = "select * from users where id < 50"; b.run(); await settled(r, b); let line = b.sql; b.run(); await settled(r, b)
        #expect(person(name, id) == old && b.unsaved == 1, "it is \(person(name, id)), the line was \(line), \(said(b))")
    }
    @Test func runRunsWhatStandsInTheLine() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); await r.pause(0.2); let v = r.main.browserView; v.show(b); let id = rowID(b), old = person(name, id)
        b.sql = "select 1 as one"; b.page.cursor = place(b, 0, "name"); v.grid.edit(); #expect(v.grid.editor != nil); v.grid.editor?.text = "Zoë"; v.field.text.onRun(); await settled(r, b)
        #expect(person(name, id) == old, "it is \(person(name, id)), \(said(b))")
    }

    // MARK: Lost without a word

    @Test func theSameStatementAgainKeepsWhatWaits() async {
        let text = "select id, name from users order by id limit 5", (r, b) = await open(); defer { r.end() }; await run(r, b, text); #expect(await r.wait { b.canChange(row: 0, column: 1) }, "its columns are known"); change(b, 0, "name", "Mine"); #expect(b.unsaved == 1, "\(said(b))")
        await run(r, b, text); let first = b.unsaved, words = said(b); b.act(); await settled(r, b); #expect(first == 1 && b.unsaved == 1, "\(first) unsaved, \(words), and after that \(b.unsaved). Quitting asks: \(r.model.databases.lost(with: [b]) ?? "nothing"). In the history: \(b.history.contains { $0.text.contains("Mine") })")
    }
    @Test func readingAgainKeepsWhatWasWrittenOver() async {
        let (r, b) = await open(); defer { r.end() }; await run(r, b, "select id, name from users order by id limit 5"); #expect(await r.wait { b.canChange(row: 0, column: 1) }, "its columns are known"); change(b, 0, "name", "Mine"); b.sql = "select 1"; #expect(b.unsaved == 1)
        b.reload(); await settled(r, b); #expect(b.unsaved == 1, "\(b.unsaved) unsaved, \(said(b))")
    }
    @Test func aShortCommandKeepsWhatWaits() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); for i in 0...2 { change(b, i, "name", "New \(i)") }; b.sql = "\\dt"; #expect(b.unsaved == 3); b.run(); await settled(r, b); #expect(b.unsaved == 3, "\(b.unsaved) unsaved, \(said(b))")
    }
    @Test func aMistakeKeepsWhatWaits() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); for i in 0...1 { change(b, i, "name", "New \(i)") }
        b.sql = "update users set plann = 'x' where id = 5"; b.run(); await settled(r, b); #expect(b.problem != nil); let after = b.unsaved; b.takeBackLast(); #expect(after == 2 && b.unsaved == 2, "\(after) unsaved, and \(b.unsaved) after Esc")
    }
    @Test func whatIsWrittenInACellOutlastsTheFile() async {
        let one = own(), two = own(), (r, b) = await open("dev", ["dev": one]); defer { r.end() }; await go(r, b, "users"); await r.pause(0.2); let v = r.main.browserView; v.show(b)
        b.page.cursor = place(b, 1, "name"); v.grid.edit(); #expect(v.grid.editor != nil); v.grid.editor?.text = "Zoë"; file(r, two); await r.pause(0.3)
        #expect(r.model.databases.shown === b && b.unsaved == 1, "the same one is open: \(r.model.databases.shown === b), \(b.unsaved) unsaved, \(r.model.databases.shown.map(said) ?? "")")
    }
    @Test func aDeletionOnAnotherPageStays() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); b.deleteRows(0...0); await go(r, b, "orders"); await go(r, b, "users"); #expect(b.going == [0]); change(b, 0, "note", "B"); #expect(b.unsaved == 1, "it will be gone, whatever is in it"); change(b, 1, "note", "B"); #expect(b.unsaved == 2)
        b.goBack(); await settled(r, b); b.goBack(); await settled(r, b); #expect(b.waiting.contains { $0.kind == .gone }, "\(b.sql), \(said(b))")
    }

    // MARK: One step back

    @Test func escAfterAConflictTakesBackOneChange() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "A"); change(b, 0, "plan", "B"); change(b, 0, "note", "C")
        _ = LivePostgres.psql(name, "update users set name = 'Theirs' where id = \(id)"); b.save(); await settled(r, b); #expect(b.problem != nil && b.unsaved == 3); b.takeBackLast(); let first = b.unsaved; b.takeBackLast(); #expect(first == 2 && b.unsaved == 1, "\(first), then \(b.unsaved)")
    }
    @Test func escAfterSavingTakesBackOneChange() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), other = during(name, "select id from users where id = \(id) for update", 1); await r.pause(0.4)
        change(b, 0, "name", "A"); b.save(); await r.pause(0.1); change(b, 0, "plan", "B"); change(b, 0, "note", "C"); _ = await other.value; await settled(r, b); #expect(b.unsaved == 2, "\(said(b))"); b.takeBackLast(); #expect(b.unsaved == 1, "\(b.unsaved)")
    }

    // MARK: The wrong place

    @Test func afterSavingItStaysWithItsDatabase() async {
        let one = own(), two = own(), (r, b) = await open("dev", ["dev": one]); defer { r.end() }; await go(r, b, "users"); #expect(await r.wait { b.page.total == .exact(420) }); let first = rowID(b), second = rowID(b, 1), theirs = person(two, second)
        change(b, 0, "name", "Mine"); file(r, two); #expect(r.model.databases.shown === b); b.renew(); b.save(); await settled(r, b); #expect(person(one, first) == "Mine" && person(two, first) != "Mine", "\(said(b))"); await r.pause(0.6)
        r.model.databases.refresh(); await r.pause(0.3); #expect(r.model.databases.shown !== b, "nothing waits any more, so it is opened anew")
        guard r.model.databases.shown === b else { return }
        change(b, 1, "name", "Second"); b.renew(); b.save(); await settled(r, b); #expect(person(one, second) == "Second" && person(two, second) == theirs, "in the one on screen: \(person(one, second)), in the other: \(person(two, second)), \(said(b))")
    }
    @Test func setToNullMeetsTheRowItWasMeantFor() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let grid = r.main.browserView.grid; grid.show(b); let id = rowID(b, 1), at = place(b, 1, "name"); b.page.cursor = at
        let menu = grid.menu(for: at); _ = LivePostgres.psql(name, remove(id)); b.reload(); await settled(r, b); let item = menu?.items.first { $0.title == "Set to Null" }; #expect(item != nil); if let item { _ = NSApp.sendAction(item.action!, to: item.target, from: item) }
        #expect(b.waiting.isEmpty || b.waiting.map { $0.row["id"] ?? nil } == ["\(id)"], "\(b.sql), it was opened for \(id)")
    }
    @Test func aRowChosenWhileReadingStaysTheSame() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b, 3); b.page.cursor = GridPlace(row: 0, column: 0)
        let other = during(name, "lock table users in access exclusive mode; \(Self.newOnTop)", 1); await r.pause(0.4); b.reload(); await r.pause(0.2); #expect(b.isBusy); b.page.cursor = GridPlace(row: 3, column: 0); _ = await other.value; await settled(r, b)
        #expect(column(b, "name")[0] == "New"); #expect(b.page.cursor.map { rowID(b, $0.row) } == id, "\(b.page.cursor.map { rowID(b, $0.row) } ?? 0), it was \(id)")
    }
    @Test func aRowThatGoesIsNotMadeToStay() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); let grid = r.main.browserView.grid; grid.show(b); b.deleteRows(1...1); #expect(b.going == [1]); b.page.anchor = place(b, 0, "name"); b.page.cursor = place(b, 2, "name"); grid.deleteChosen()
        #expect(b.going == [1], "\(b.going) \(b.sql)")
    }

    // MARK: What it says

    @Test func aCommitThatFailsKeepsNothing() async {
        let name = own("create table child (id int primary key, parent bigint references users deferrable initially deferred)"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        b.sql = "begin; insert into plain values (91, 'a'); insert into child values (1, 99999999); commit"; b.run(); await settled(r, b); #expect(b.problem != nil && count(name) == "30"); #expect(b.problem?.hint?.contains("Everything before it was done") != true, "\(count(name)) rows as before, \(said(b))")
    }
    @Test func whatACommitDidNotKeepIsNotShown() async {
        let name = own("create table child (id int primary key, parent bigint references users deferrable initially deferred)"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "plain")
        await run(r, b, "begin"); await run(r, b, "insert into plain values (91, 'a')"); await run(r, b, "insert into child values (1, 99999999)"); #expect(b.page.rows.count == 31 && b.isInTransaction, "\(said(b))"); b.endTransaction(keep: true); await settled(r, b)
        #expect(count(name) == "30" && !b.isInTransaction); #expect(b.page.rows.count == 30, "\(b.page.rows.count) rows on screen, \(count(name)) there, \(said(b))")
    }
    @Test func theServersOwnLimitIsNotOurs() async {
        let name = own("create function slow() returns trigger language plpgsql as $$ begin perform pg_sleep(2); return new; end $$; create trigger slow before update on users for each row execute function slow()"); _ = LivePostgres.psql("postgres", "alter database \(name) set statement_timeout = '700ms'")
        let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); change(b, 0, "name", "Mine"); b.save(); await settled(r, b); #expect(b.problem?.text.contains("30 seconds") == false && b.problem?.hint?.contains("Nothing has been saved") == true, "after \(700) ms, \(said(b))"); b.takeBack()
        b.sql = "insert into plain values (91, 'a'); insert into plain select 92, 'b' from pg_sleep(2)"; b.run(); await settled(r, b); #expect(count(name) == "31"); #expect(b.problem?.text.contains("30 seconds") == false && b.problem?.hint?.contains("Everything before it was done") == true, "a script, \(said(b))")
    }
    @Test func anotherTimeZoneIsNoChange() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); let n = Int(count(name, "orders"))!; await run(r, b, "set timezone to 'Asia/Tokyo'"); b.deleteRows(0...0); b.save(); await settled(r, b); if b.problem?.code == Postgres.Problem.more { b.save(); await settled(r, b) }
        #expect(count(name, "orders") == "\(n - 1)", "\(said(b))")
    }

    // MARK: What worked before

    @Test func whoMayDeleteCanDelete() async {
        let name = own("insert into empty values (1, 'a')"), who = "deleter_" + name; _ = LivePostgres.psql(name, "create role \(who) login; grant select, delete on empty to \(who)"); #expect(LivePostgres.psql(name, "select has_table_privilege('\(who)', 'empty', 'delete')") == "t")
        let (r, b) = await open(as: who, name); defer { r.end() }; await go(r, b, "empty"); b.deleteRows(0...0); b.save(); await settled(r, b); #expect(count(name, "empty") == "0", "\(said(b))")
    }
    @Test func aPolicyForDeletingIsEnough() async {
        let name = own("insert into empty values (1, 'a')"), who = "policy_" + name; _ = LivePostgres.psql(name, "create role \(who) login; grant select, update, delete on empty to \(who); alter table empty enable row level security; create policy see on empty for select to \(who) using (true); create policy away on empty for delete to \(who) using (true)")
        let (r, b) = await open(as: who, name); defer { r.end() }; await go(r, b, "empty"); b.deleteRows(0...0); b.save(); await settled(r, b); #expect(count(name, "empty") == "0", "\(said(b))")
    }
    @Test func rowsThatBelongTogetherGoTogether() async {
        let name = own("create table tree (id int primary key, parent int references tree on delete set null); insert into tree values (1, null), (2, 1), (3, 1)"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "tree"); b.sort(by: "id", isDown: false); await settled(r, b); #expect(column(b, "id") == ["1", "2", "3"])
        b.deleteRows(0...2); b.save(); await settled(r, b); #expect(count(name, "tree") == "0", "\(count(name, "tree")) are left, \(said(b))")
    }
    /// Someone else had the same idea. What has been changed once more since then is about the row as it is by now.
    @Test func theSameIdeaIsNoConflictAfterwards() async {
        let name = own("create function slow() returns trigger language plpgsql as $$ begin perform pg_sleep(0.6); return new; end $$; create trigger slow before update of note on users for each row execute function slow()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = b.page.rows[0][0]!
        change(b, 1, "note", "takes a while"); change(b, 0, "name", "Same"); _ = LivePostgres.psql(name, "update users set name = 'Same' where id = \(id)"); b.save(); await r.pause(0.2); change(b, 0, "name", "Mine"); await settled(r, b); #expect(b.unsaved == 1 && b.problem == nil, "\(said(b))")
        b.save(); await settled(r, b); #expect(b.unsaved == 0 && b.problem == nil && person(name, Int(id)!) == "Mine", "\(said(b))")
    }
    /// The database says why a row can't go. Whoever does something about that and saves again doesn't have to do it in another order.
    @Test func whatWasInTheWayGoesFirst() async {
        let name = own("create table team (id int primary key, name text unique); create table member (id int primary key, team int references team); insert into team values (1, 'A'), (2, 'B'), (3, 'C'); insert into member values (1, 1), (2, 2)"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        func at(_ id: Int) -> Int { b.page.rows.firstIndex { $0[0] == "\(id)" } ?? 0 }
        await go(r, b, "team"); b.deleteRows(at(1)...at(1)); b.save(); await settled(r, b); #expect(b.problem?.text.contains("violates foreign key") == true && b.unsaved == 1, "\(said(b))")
        await go(r, b, "member"); b.deleteRows(at(1)...at(1)); b.save(); await settled(r, b); #expect(count(name, "team") == "2" && count(name, "member") == "1" && b.unsaved == 0, "\(said(b))")
        await go(r, b, "team"); b.deleteRows(at(2)...at(2)); await go(r, b, "member"); b.change(row: at(2), column: 1, to: "3"); b.save(); await settled(r, b); #expect(count(name, "team") == "1" && LivePostgres.psql(name, "select team from member where id = 2") == "3", "\(said(b))")
        _ = LivePostgres.psql(name, "insert into team values (4, 'D')"); await go(r, b, "team"); b.reload(); await settled(r, b); b.change(row: at(3), column: 1, to: "D"); b.save(); await settled(r, b); #expect(b.problem?.text.contains("duplicate key") == true, "\(said(b))")
        b.deleteRows(at(4)...at(4)); b.save(); await settled(r, b); #expect(LivePostgres.psql(name, "select string_agg(id || name, ' ') from team") == "3D" && b.unsaved == 0, "\(said(b))")
    }
    @Test func aCopyCanBePutBack() async {
        let name = own("create table noted (id int generated by default as identity primary key, word text, seen int); insert into noted (word) values ('a'); create function note() returns trigger language plpgsql as $$ begin update noted set seen = 1 where id = new.id; return null; end $$; create trigger note after insert on noted for each row execute function note()")
        let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "noted"); b.duplicateRow(0); b.save(); await settled(r, b); #expect(count(name, "noted") == "2" && b.remark?.button == "Put Back", "\(said(b))"); b.act(); await settled(r, b); #expect(count(name, "noted") == "1", "\(said(b))")
    }
    @Test func aTransactionCanBeSetWithATableOnScreen() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); await run(r, b, "begin"); await run(r, b, "set transaction isolation level serializable"); #expect(b.problem == nil && b.isInTransaction && !b.isTransactionBroken, "broken: \(b.isTransactionBroken), \(said(b))")
    }

    // MARK: Read-only

    @Test func readOnlyIsReadOnly() async {
        let name = own(), (r, b) = await open("prod", ["prod": name]); defer { r.end() }; #expect(b.isCareful)
        for text in ["delete from plain", "select '\\'; commit; delete from plain; --'", "select 1 as a$b$; commit; delete from plain; select 2 as c$b$", "select name'\\'; commit; delete from plain; --'", "explain analyze delete from plain", "select begin atomic from (select 1 as begin) x; commit; delete from plain; select 1 as end"] {
            await run(r, b, text); #expect(count(name) == "30", "\(text): \(count(name)) of 30 are left, \(said(b))")
        }
    }

    // MARK: Should be fine

    @Test func aRowOfEveryTypeGoesAtOnce() async {
        let name = own("""
        create type pair as (a int, b text);
        create table kinds (id int primary key, a json, b jsonb, d point, e real, f double precision, g numeric, h int[], i text[], j bytea, k money, l interval, m bit(4), n varbit, o inet, p tsvector, q char(5), r text, s timestamptz, t timestamp, u timetz, v box, w path, x int4range, y uuid, z name, aa pair, bb date, cc cidr, dd macaddr, ee int4multirange, ff numeric(10,3), gg float8[], hh "char", ii oid, jj xml, stored int generated always as (id * 2) stored, virtual int generated always as (id * 3) virtual);
        insert into kinds (id, a, b, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t, u, v, w, x, y, z, aa, bb, cc, dd, ee, ff, gg, hh, ii, jj) values
          (1, '{"b" :1,  "a": 2.50}', '{"b" :1,  "a": 2.50}', '(1.1,2.2)', 1.1, 0.1::float8 + 0.2::float8, 1.500, '{1,null,3}', '{"a b",null,"c,d",""}', '\\xdeadbeef00', 12.5, '1 year 2 mons -3 days 04:05:06.789', '1010', '10101', '10.0.0.1/8', to_tsvector('a fat cat'), 'ab', repeat('x', 2000000) || E'\\n\\ttab \\\\ ''q'' é 🙂', now(), '2026-01-01 00:00:00.123456', '04:05:06.789+02', '(1,2),(0,0)', '((0,0),(1,1.5))', '[1,5)', gen_random_uuid(), 'n', row(1, 'x y'), 'infinity', '10.0.0.0/8', '08:00:2b:01:02:03', '{[1,3),[5,7)}', 1.5, '{1e-300,NaN,-Infinity,-0}', 'c', 4294967295, '<a b="1">t</a>'),
          (2, 'null', 'null', null, 'NaN', '-0', 'NaN', '{}', '{}', '', -0.01, '-1 days', '0000', '', '::1', '', '', '', '-infinity', 'infinity', '00:00+00', null, null, 'empty', null, '', row(null, null), '0044-03-15 BC', null, null, '{}', 0, '{}', '', 0, null)
        """)
        let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; #expect(count(name, "kinds") == "2", "\(count(name, "kinds"))"); guard b.catalog?.find(schema: nil, name: "kinds") != nil else { return }
        await go(r, b, "kinds"); #expect(b.page.rows.count == 2); b.deleteRows(0...1); b.save(); await settled(r, b); #expect(count(name, "kinds") == "0" && b.problem == nil, "\(count(name, "kinds")) are left, \(said(b))")
    }

    // MARK: Second round

    @Test func theirsIsSaidWhateverIsOnScreen() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "Mine"); await go(r, b, "orders"); let order = rowID(b); change(b, 0, "status", "lost")
        _ = LivePostgres.psql(name, "update users set name = 'Theirs' where id = \(id)"); b.save(); await settled(r, b); #expect(person(name, id) == "Theirs" && b.unsaved == 2 && b.problem?.text == "Someone has changed name in users meanwhile. It is “Theirs” now." && b.problem?.hint == "Nothing has been saved. Save again to write yours over it, or press Esc to leave it.", "\(said(b))")
        b.takeBackLast(); #expect(b.problem == nil && b.waiting.map(\.table.name) == ["orders"], "Esc does what was said, whatever is on screen: \(b.waiting.map(\.sql))"); b.save(); await settled(r, b)
        #expect(person(name, id) == "Theirs" && LivePostgres.psql(name, "select status from orders where id = \(order)") == "lost" && b.unsaved == 0, "\(said(b))")
    }
    @Test func escAfterTheQuestionKeepsTheRows() async {
        let (r, b) = await open("dev", ["dev": own()]); defer { r.end() }; await go(r, b, "orders"); b.deleteRows(0...0); change(b, 3, "status", "lost"); b.save(); await settled(r, b); #expect(b.problem?.text.hasPrefix("Deleting this row also deletes") == true && b.unsaved == 2, "\(said(b))")
        b.takeBackLast(); #expect(b.going.isEmpty && b.unsaved == 1 && b.changed.count == 1 && b.problem == nil, "\(b.sql)")
    }
    @Test func theirsIsSaidAlsoWhenChangedDuringASave() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b); _ = LivePostgres.psql(name, "update users set name = 'Theirs' where id = \(id)")
        let other = during(name, "select id from users where id = \(id) for update", 1); await r.pause(0.4); change(b, 0, "note", "B"); b.save(); await r.pause(0.2); change(b, 0, "name", "Mine"); _ = await other.value; await settled(r, b); #expect(person(name, id, "note") == "B" && b.unsaved == 1, "\(said(b))"); let first = said(b)
        b.save(); await settled(r, b); #expect(person(name, id) == "Theirs" && b.problem?.text.contains("Theirs") == true, "it is \(person(name, id)). First \(first). Then \(said(b))")
    }
    @Test func aStepElsewhereLeavesTheStepsHere() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); change(b, 0, "name", "A"); change(b, 1, "name", "B"); change(b, 0, "note", "C"); await go(r, b, "orders"); change(b, 0, "status", "new"); #expect(b.unsaved == 4)
        b.takeBackLast(); #expect(b.unsaved == 3 && b.changed.isEmpty); b.takeBackLast(); #expect(b.unsaved == 3, "nothing of it is on screen")
        b.goBack(); await settled(r, b); b.takeBackLast(); #expect(b.unsaved == 2 && b.sql.contains("'A'") && b.sql.contains("'B'"), "\(b.unsaved): \(b.sql)")
    }
    @Test func savingSavesAllOfIt() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id); change(b, 0, "name", "A"); await go(r, b, "orders"); let order = rowID(b), before = LivePostgres.psql(name, "select status from orders where id = \(order)"); change(b, 0, "status", "lost")
        b.save(); await settled(r, b); #expect(person(name, id) == "A" && LivePostgres.psql(name, "select status from orders where id = \(order)") == "lost" && b.unsaved == 0 && b.remark?.text == "2 rows changed" && b.remark?.button == "Put Back", "\(said(b))")
        b.act(); await settled(r, b); #expect(person(name, id) == old && LivePostgres.psql(name, "select status from orders where id = \(order)") == before, "\(said(b))")
    }
    @Test func returnPressedTwiceQuickly() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id)
        change(b, 0, "name", "Mine"); b.sql = "select * from users where id < 50"; b.run(); await r.pause(0.15); b.run(); await settled(r, b); #expect(person(name, id) == old, "it is \(person(name, id)), \(said(b))")
    }
    @Test func anotherStatementKeepsWhatWaits() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); for i in 0...1 { change(b, i, "name", "New \(i)") }; b.sql = "insert into plain values (91, 'a')"; b.run(); await settled(r, b); #expect(count(name) == "31"); #expect(b.unsaved == 2, "\(b.unsaved) unsaved, \(said(b))")
    }
    @Test func aRowThatIsGoneIsNotChosenAnyMore() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b, 1); b.page.cursor = place(b, 1, "name"); _ = LivePostgres.psql(name, remove(id)); b.reload(); await settled(r, b)
        #expect(b.page.cursor.map { rowID(b, $0.row) } == nil, "chosen is \(b.page.cursor.map { rowID(b, $0.row) } ?? 0), it was \(id)")
    }
    @Test func readOnlyLastsWhenItsEntryIsRenamed() async {
        let name = own(), (r, b) = await open("dev", ["dev": name], "careful = yes"); defer { r.end() }; #expect(b.isCareful); await go(r, b, "users"); let id = rowID(b), old = person(name, id); change(b, 0, "name", "Mine"); #expect(b.unsaved == 0)
        r.home.write("config/databases.conf", "[billing]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \(name)\ncareful = yes\n"); r.model.databases.refresh(); await r.pause(0.2); #expect(r.model.databases.shown === b && b.isCareful, "\(r.model.databases.shown === b) \(b.isCareful)")
        change(b, 0, "name", "Mine"); b.save(); await settled(r, b); #expect(person(name, id) == old && b.problem == nil, "it is \(person(name, id)), \(b.unsaved) unsaved, \(said(b))")
    }
    @Test func savingSaysThatItIsReadOnlyNow() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id); change(b, 0, "name", "Mine")
        r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \(name)\ncareful = yes\n"); r.model.databases.refresh(); b.save(); await settled(r, b); #expect(person(name, id) == old && b.unsaved == 1); #expect(b.problem != nil || b.remark != nil, "\(said(b))")
    }
    @Test func theRowsBelongToTheTableAbove() async {
        let name = own("insert into empty values (1, 'public'); create schema b; create table b.empty (id int primary key, word text); insert into b.empty values (1, 'b')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await run(r, b, "set search_path to b, public"); await go(r, b, "empty"); #expect(column(b, "word") == ["b"]); b.deleteRows(0...0); cut(name); b.save(); await settled(r, b)
        let isRight = column(b, "word") == (b.page.table?.schema == "b" ? ["b"] : ["public"]); #expect(isRight, "\(b.page.table?.schema ?? "?").empty shows \(column(b, "word")), \(b.going), \(b.sql), \(said(b))")
    }
    @Test func anUnknownCommitIsNotCalledDone() async {
        let name = own("create function slow() returns trigger language plpgsql as $$ begin perform pg_sleep(5); return null; end $$; create constraint trigger slow after insert on plain deferrable initially deferred for each row execute function slow()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        b.sql = "begin; insert into plain values (91, 'a'); commit"; b.run(); await r.pause(0.6); cut(name); await settled(r, b); #expect(count(name) == "30"); #expect(b.problem?.hint?.contains("Everything before it was done") != true, "\(count(name)) rows as before, \(said(b))")
    }
    @Test func takeThisChangeBack() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let grid = r.main.browserView.grid, id = rowID(b); grid.show(b); change(b, 0, "name", "Mine"); _ = LivePostgres.psql(name, "update users set name = 'Theirs' where id = \(id)"); b.reload(); await settled(r, b)
        let at = place(b, 0, "name"); b.page.cursor = at; let item = grid.menu(for: at)?.items.first { $0.title == "Take This Change Back" }; #expect(item != nil); if let item { _ = NSApp.sendAction(item.action!, to: item.target, from: item) }; #expect(b.unsaved == 0, "\(b.sql)")
    }

    // MARK: The line

    /// Return does what stands in the line, and nothing else.
    @Test func theLineSaysWhatReturnWillDo() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id); change(b, 0, "name", "Mine"); #expect(b.showsChanges && !b.isDraft && b.sql == "update users set name = 'Mine' where id = \(id)")
        b.sort(by: "email"); await settled(r, b); #expect(!b.showsChanges && !b.isDraft && b.sql == b.page.sql && b.unsaved == 1, "\(b.sql)"); b.run(); await settled(r, b); #expect(person(name, id) == old && b.unsaved == 1, "\(said(b))")
        b.sql = ""; #expect(b.isDraft); b.run(); #expect(b.unsaved == 1 && b.sql == b.page.sql, "an empty line takes nothing back")
        b.sort(by: "id", isDown: false); await settled(r, b); change(b, 5, "note", "n"); #expect(b.showsChanges && b.sql.contains("'Mine'") && b.sql.contains("'n'"), "\(b.sql)"); b.run(); await settled(r, b); #expect(person(name, id) == "Mine" && b.unsaved == 0 && b.sql == b.page.sql, "\(said(b))")
    }
    @Test func aChangeWrittenDifferentlyInTheLineIsWhatIsSaved() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), other = rowID(b, 1)
        change(b, 0, "name", "Mine"); b.sql = b.sql.replacingOccurrences(of: "Mine", with: "Ours"); #expect(b.isDraft && b.unsaved == 1); b.save(); await settled(r, b); #expect(person(name, id) == "Ours" && b.unsaved == 0 && b.sql == b.page.sql, "\(said(b))")
        change(b, 0, "name", "A"); change(b, 1, "name", "B"); b.sql = "update users set name = 'A2' where id = \(id)"; b.run(); await settled(r, b); #expect(person(name, id) == "A2" && b.waiting.map(\.sql) == ["update users set name = 'B' where id = \(other)"], "what wasn't in it goes on waiting: \(b.waiting.map(\.sql))"); b.takeBack()
        change(b, 0, "name", "Mine"); b.sql = "select 1"; b.save(); await settled(r, b); #expect(person(name, id) == "Mine" && b.sql == "select 1" && b.unsaved == 0, "something else in the line is left alone: \(b.sql), \(said(b))")
    }
    @Test func aCopyWrittenDifferentlyIsAddedOnce() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "plain"); await run(r, b, "create table cards (id int primary key, word text); insert into cards values (1, 'a')"); await go(r, b, "cards"); b.duplicateRow(0)
        b.sql = "insert into cards (id, word) values (2, 'b')"; b.run(); await settled(r, b); #expect(count(name, "cards") == "2" && b.unsaved == 0, "\(b.unsaved), \(said(b))"); b.save(); await settled(r, b); #expect(count(name, "cards") == "2")
    }
    @Test func whatWaitsElsewhereIsFoundAgain() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); let id = rowID(b, 2); change(b, 2, "name", "Zoë"); #expect(b.hidden.isEmpty); await go(r, b, "orders"); #expect(b.hidden.count == 1 && b.unsaved == 1 && b.changed.isEmpty && b.sql == b.page.sql && b.remark == nil, "\(said(b))")
        b.showHidden(); await settled(r, b); #expect(b.page.table?.name == "users" && column(b, "id") == ["\(id)"] && b.changed == [place(b, 0, "name"): "Zoë"] && b.showsChanges && b.hidden.isEmpty, "\(b.page.sql), \(b.changed)")
        b.clearConditions(); await settled(r, b); change(b, 5, "name", "Max"); b.duplicateRow(1); #expect(b.hidden.isEmpty, "a new row is in the line"); b.search("nobody has this in any row"); await settled(r, b); #expect(b.page.rows.isEmpty && b.hidden.count == 3); b.showHidden(); await settled(r, b)
        #expect(b.page.rows.count == 2 && b.changed.count == 2 && b.showsChanges && b.hidden.isEmpty, "\(b.page.sql)"); await run(r, b, "select 1"); b.takeBack(); #expect(b.unsaved == 0 && b.hidden.isEmpty && b.sql == "select 1")
    }
    @Test func sameNameInAnotherPlaceIsAnotherDatabase() {
        let d = Database(name: "dev", host: "localhost", user: "me", password: "old", database: "shop", via: "one"); var e = d; e.password = "new"; e.settings["sslmode"] = "require"; #expect(e.leadsTo(d))
        for change in [{ $0.host = "10.0.0.1" }, { $0.port = 6432 }, { $0.user = "you" }, { $0.database = "other" }, { $0.via = "two" }, { $0.settings["search_path"] = "b" }] as [(inout Database) -> Void] { var e = d; change(&e); #expect(!e.leadsTo(d), "\(e)") }
    }
}
