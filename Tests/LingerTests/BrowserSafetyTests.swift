import AppKit
import LingerCore
import Testing
@testable import Linger

/// What could do harm to someone's data: saved twice, saved in the wrong place, written over, or lost without a word.
extension Windows.BrowserTests {
    private static let slowOrders = "create function slow() returns trigger language plpgsql as $$ begin perform pg_sleep(0.5); return new; end $$; create trigger slow before insert on orders for each row execute function slow()"
    private func ids(_ b: Browser, _ rows: ClosedRange<Int>) -> [String?] { let all = column(b, "id"); return rows.map { all[$0] } }

    // MARK: Taking back

    @Test func escTakesBackOneChangeWhereverYouHaveBeen() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); for i in 0...2 { change(b, i, "name", "New \(i)") }
        b.sort(by: "email"); await settled(r, b); b.takeBackLast(); #expect(b.unsaved == 2 && !b.sql.contains("New 2"), "\(b.sql)")
        await go(r, b, "orders"); b.goBack(); await settled(r, b); b.takeBackLast(); #expect(b.unsaved == 1 && b.sql.contains("New 0"), "\(b.sql)"); b.takeBackLast(); #expect(b.unsaved == 0 && b.sql == b.page.sql)
    }
    @Test func afterAConflictEscLeavesOnlyThatOne() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let rows = ids(b, 0...2).map { Int($0!)! }
        for i in 0...2 { change(b, i, "name", "New \(i)") }; _ = LivePostgres.psql(name, "update users set name = 'Theirs' where id = \(rows[1])"); b.save(); await settled(r, b)
        #expect(b.problem?.text.contains("Theirs") == true && b.unsaved == 3); b.takeBackLast(); #expect(b.unsaved == 2 && b.sql.contains("New 0") && b.sql.contains("New 2") && !b.sql.contains("New 1"), "\(b.sql)")
        b.save(); await settled(r, b); #expect(person(name, rows[0]) == "New 0" && person(name, rows[1]) == "Theirs" && person(name, rows[2]) == "New 2")
    }
    /// Only what has been said is written over.
    @Test func everythingSomeoneElseHasChangedIsSaid() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = Int(ids(b, 0...0)[0]!)!
        change(b, 0, "name", "Mine"); change(b, 0, "note", "my note"); _ = LivePostgres.psql(name, "update users set name = 'Theirs', note = 'their note' where id = \(id)")
        b.save(); await settled(r, b); #expect(b.problem?.text.contains("Theirs") == true); let first = b.problem?.text ?? ""; b.save(); await settled(r, b)
        #expect(first.contains("their note") || person(name, id, "note") == "their note" && b.problem?.text.contains("their note") == true, "\(first) / \(b.problem?.text ?? "nothing said")")
    }

    // MARK: Once

    @Test func aCopyIsAddedOnceHoweverOftenItIsSaved() async {
        let name = own(Self.slowOrders), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); let n = Int(count(name, "orders"))!
        b.duplicateRow(0); b.save(); await r.pause(0.2); change(b, 1, "status", "changed"); b.save(); await settled(r, b)
        #expect(count(name, "orders") == "\(n + 1)" && count(name, "orders where status = 'changed'") == "1" && b.unsaved == 0, "\(count(name, "orders")) \(b.unsaved)")
    }
    @Test func aCopySavedWhileGoingElsewhereIsSaved() async {
        let name = own(Self.slowOrders), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); await go(r, b, "orders"); let n = Int(count(name, "orders"))!
        b.duplicateRow(0); b.save(); await r.pause(0.1); b.goBack(); await settled(r, b); #expect(b.unsaved == 0 && count(name, "orders") == "\(n + 1)")
        b.goForward(); await settled(r, b); #expect(b.waiting.isEmpty); b.save(); await settled(r, b); #expect(count(name, "orders") == "\(n + 1)")
    }
    @Test func twoEqualCopiesAreTwo() async {
        let name = own(Self.slowOrders), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); let n = Int(count(name, "orders"))!
        b.duplicateRow(0); b.save(); await r.pause(0.2); b.duplicateRow(0); await settled(r, b); #expect(count(name, "orders") == "\(n + 1)" && b.unsaved == 1, "\(b.unsaved)"); b.save(); await settled(r, b); #expect(count(name, "orders") == "\(n + 2)" && b.unsaved == 0)
    }
    @Test func whatIsTakenBackBeforeItsTurnIsNotSaved() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await run(r, b, "create table t (x int)"); await go(r, b, "users"); let id = Int(ids(b, 0...0)[0]!)!, old = person(name, id)
        b.sql = "insert into t select 1 from pg_sleep(0.5)"; b.run(); await r.pause(0.1); change(b, 0, "name", "Mine"); b.save(); await r.pause(0.1); b.takeBack(); await settled(r, b)
        #expect(person(name, id) == old && count(name, "t") == "1")
    }
    @Test func aFunctionRunsOnceAlthoughReturnWasPressedTwice() async {
        let name = own("create table n (x int); create function add_one() returns int language plpgsql as $$ begin perform pg_sleep(0.3); insert into n values (1); return 1; end $$"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        b.sql = "select add_one()"; b.run(); await r.pause(0.1)
        // Standing still for a moment does what a slow line does: the answer is there, and nobody has seen it yet.
        usleep(500_000); b.run(); await settled(r, b); #expect(count(name, "n") == "1", "\(count(name, "n"))")
    }

    // MARK: Stopping

    @Test func stopEndsAScriptAlsoBetweenTwoStatements() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        b.sql = (1...4000).map { "insert into plain select \($0), 'x' from pg_sleep(0.001)" }.joined(separator: ";\n"); b.run(); await r.pause(0.3)
        usleep(20_000); b.stop(); await settled(r, b); let n = Int(count(name))!
        #expect(n > 30 && n < 4030 && b.problem?.text == "Stopped." && b.problem?.hint?.contains("added") == true, "\(n) \(String(describing: b.problem))"); await r.pause(0.3); #expect(count(name) == "\(n)")
    }
    @Test func saysThatNothingWasChangedOnlyWhenItKnows() async {
        let name = own("create procedure two() language plpgsql as $$ begin insert into plain values (98, 'x'); commit; perform pg_sleep(5); end $$"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        b.sql = "call two()"; b.run(); await r.pause(0.5); b.stop(); await settled(r, b); #expect(count(name) == "31" && b.problem?.text == "Stopped.", "\(String(describing: b.problem))")
        b.sql = "insert into plain select 99, 'x' from pg_sleep(5)"; b.run(); await r.pause(0.3); b.stop(); await settled(r, b); #expect(count(name) == "31" && b.problem?.text == "Stopped. Nothing was changed.")
    }
    @Test func saysWhatIsLeftWhenAScriptsOwnTransactionIsLost() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        b.sql = "insert into plain values (91, 'a'); begin; insert into plain values (92, 'b'); insert into plain select 93, 'c' from pg_sleep(5)"; b.run(); await r.pause(0.5); cut(name); await settled(r, b)
        #expect(count(name) == "31" && b.problem?.text.contains("Nothing of it was kept") == true && b.problem?.hint == "Everything before it was done: 1 row added.", "\(String(describing: b.problem))")
    }

    // MARK: The right place

    @Test func aChangeStaysWithItsTable() async {
        let name = own("insert into empty values (1, 'public'); create schema b; create table b.empty (id int primary key, word text); insert into b.empty values (1, 'b')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await run(r, b, "set search_path to b, public"); await go(r, b, "empty"); #expect(column(b, "word") == ["b"]); b.deleteRows(0...0); cut(name); b.save(); await settled(r, b); #expect(b.unsaved == 1); b.save(); await settled(r, b)
        #expect(count(name, "public.empty") == "1" && count(name, "b.empty") == "0", "\(String(describing: b.problem))")
    }
    @Test func aBrokenConnectionTakesItsTablesWithIt() async {
        let name = own("insert into empty values (1, 'public'); create schema b; create table b.empty (id int primary key, word text); insert into b.empty values (1, 'b')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await run(r, b, "set search_path to b, public"); await go(r, b, "empty"); cut(name); b.reload(); await settled(r, b); #expect(b.problem?.isLost == true); b.reload(); await settled(r, b)
        #expect(b.page.table?.schema == "b" ? column(b, "word") == ["b"] : column(b, "word") == ["public"], "\(b.page.table?.schema ?? "?") \(column(b, "word"))"); change(b, 0, "word", "new"); b.save(); await settled(r, b)
        #expect(LivePostgres.psql(name, "select word from \(b.page.table!.schema).empty") == "new")
    }
    @Test func changesAreSavedWhereTheyWereMade() async {
        let one = own("insert into empty values (1, 'one')"), two = own("insert into empty values (1, 'one')"), (r, b) = await open("dev", ["dev": one]); defer { r.end() }; await go(r, b, "empty"); b.deleteRows(0...0)
        r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \(two)\n"); r.model.databases.refresh(); b.renew(); b.save(); await settled(r, b)
        #expect(count(two, "empty") == "1" && count(one, "empty") == "0", "\(String(describing: b.problem))")
    }

    // MARK: What others have done

    @Test func aRowSomeoneHasChangedIsNotDeletedWithoutAWord() async {
        let name = own("insert into empty values (1, 'a'), (2, 'b')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "empty"); #expect(column(b, "id") == ["2", "1"])
        _ = LivePostgres.psql(name, "update empty set word = 'important' where id = 1"); b.deleteRows(1...1); b.save(); await settled(r, b); #expect(count(name, "empty") == "2" && b.problem?.text.contains("important") == true && b.unsaved == 1, "\(String(describing: b.problem))")
        _ = LivePostgres.psql(name, "update empty set word = 'again' where id = 1"); b.save(); await settled(r, b); #expect(count(name, "empty") == "2" && b.problem?.text.contains("again") == true && b.unsaved == 1, "nobody has seen that yet: \(String(describing: b.problem?.text))"); b.save(); await settled(r, b); #expect(count(name, "empty") == "1" && b.unsaved == 0, "whoever saves again means it: \(String(describing: b.problem?.text))")
    }
    @Test func saysWhatADeletionTakesAlong() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); b.deleteRows(0...0); b.save(); await settled(r, b)
        #expect(count(name, "orders") == "3000" && b.problem?.text == "Deleting this row also deletes 1 row in order_items." && b.problem?.hint == "Nothing has been saved yet, and there is no way back from this. Save again to go ahead, or press Esc to keep it." && b.going == [0] && b.unsaved == 1, "\(String(describing: b.problem))")
        b.takeBackLast(); #expect(b.unsaved == 0 && b.problem == nil); b.deleteRows(0...0); b.save(); await settled(r, b); #expect(count(name, "orders") == "3000" && b.problem != nil, "that was another decision"); b.deleteRows(1...2); b.save(); await settled(r, b)
        #expect(count(name, "orders") == "3000" && b.problem?.text == "Deleting these 3 rows also deletes 3 rows in order_items." && b.unsaved == 3, "\(String(describing: b.problem))"); b.save(); await settled(r, b)
        #expect(count(name, "orders") == "2997" && count(name, "order_items") == "2997" && b.remark?.text == "3 rows deleted, and 3 rows in order_items with them" && b.remark?.button == nil && b.unsaved == 0, "\(String(describing: b.problem)) \(String(describing: b.remark))")
    }
    @Test func aDeletionInSomeonesTransactionHasAWayBack() async {
        let name = own("create table bills (id int primary key, who bigint references orders on delete set null); insert into bills values (1, 1), (2, 1), (3, 2)"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await run(r, b, "begin; delete from order_items where order_id = 1"); await run(r, b, "select * from orders where id = 1"); b.deleteRows(0...0); b.save(); await settled(r, b)
        #expect(b.problem?.text == "Deleting this row also changes 2 rows in bills." && b.problem?.hint == "Nothing has been saved yet. Save again to go ahead, or press Esc to keep it." && b.isInTransaction, "\(String(describing: b.problem))"); b.save(); await settled(r, b); #expect(b.remark?.text == "1 row deleted, and 2 rows in bills changed" && b.isInTransaction, "\(String(describing: b.remark))"); b.endTransaction(keep: false); await settled(r, b); #expect(count(name, "orders") == "3000")
        await run(r, b, "select * from orders where id = 2"); b.deleteRows(0...0); b.save(); await settled(r, b); b.save(); await settled(r, b); #expect(b.remark?.text == "1 row deleted, and 1 row in order_items with it, 1 row in bills changed", "\(String(describing: b.remark))")
    }
    /// Also what came with it: nobody can tell that from what others have added since.
    @Test func takingBackANewRowSaysWhatElseGoes() async {
        let name = own("create table cards (id int primary key, word text); create table pins (card int references cards on delete cascade); create function pin() returns trigger language plpgsql as $$ begin insert into pins values (new.id); return new; end $$; create trigger pin after insert on cards for each row execute function pin(); insert into cards values (1, 'a')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "cards"); b.duplicateRow(0); b.sql = "insert into cards values (2, 'b')"; await run(r, b, b.sql); await run(r, b, "select 1"); await go(r, b, "cards"); #expect(count(name, "pins") == "2"); b.deleteRows(0...0); b.save(); await settled(r, b); #expect(b.problem?.text == "Deleting this row also deletes 1 row in pins.", "\(String(describing: b.problem))"); b.takeBack()
        await go(r, b, "orders"); b.duplicateRow(0); b.save(); await settled(r, b); #expect(b.remark?.button == "Put Back"); _ = LivePostgres.psql(name, "insert into order_items select max(id), 1, 1 from orders"); b.act(); await settled(r, b)
        #expect(count(name, "orders") == "3001" && b.problem?.text == "Putting this back also deletes 1 row in order_items." && b.problem?.hint == "Nothing has been put back yet, and there is no way back from this. Press Put Back again to go ahead." && b.remark?.button == "Put Back", "\(String(describing: b.problem?.text))")
        b.takeBackLast(); #expect(b.problem == nil && b.remark?.button == "Put Back"); b.act(); await settled(r, b); #expect(count(name, "orders") == "3001" && b.problem != nil, "that was a no"); b.act(); await settled(r, b); #expect(count(name, "orders") == "3000" && count(name, "order_items") == "3000" && b.problem == nil && b.remark?.button == nil, "\(String(describing: b.problem?.text))")
    }
    @Test func whatTheServerPreventsIsNotCalledGone() async {
        let name = own("create function no() returns trigger language plpgsql as $$ begin return null; end $$; create trigger no before update or delete on users for each row execute function no()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users")
        change(b, 0, "name", "Mine"); b.save(); await settled(r, b); #expect(b.unsaved == 1 && b.problem != nil && b.problem?.text.contains("isn’t there") == false, "\(String(describing: b.problem))")
        b.takeBack(); b.deleteRows(0...0); b.save(); await settled(r, b); #expect(b.unsaved == 1 && b.problem != nil && b.problem?.text.contains("isn’t there") == false, "\(String(describing: b.problem))")
    }
    @Test func whatSomeoneMayOnlySeeIsNotCalledGone() async {
        let name = own(), who = "guest_" + name; _ = LivePostgres.psql(name, "create role \(who) login; grant select, update, delete on users to \(who); alter table users enable row level security; create policy see on users for select to \(who) using (true); create policy none on users for update to \(who) using (false)")
        let r = Rig(); defer { r.end() }; r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = \(who)\ndatabase = \(name)\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev"); #expect(await r.wait { b.phase == .open }, "\(b.phase)"); await go(r, b, "users")
        change(b, 0, "name", "Mine"); b.save(); await settled(r, b); #expect(b.unsaved == 1 && b.problem != nil && b.problem?.text.contains("isn’t there") == false, "\(String(describing: b.problem))")
    }
    @Test func aNumberThatDoesntFitIsRefused() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = Int(ids(b, 0...0)[0]!)!, old = person(name, id, "age")
        change(b, 0, "age", "40.5"); b.save(); await settled(r, b); #expect(person(name, id, "age") == old && b.problem != nil && b.unsaved == 1); b.takeBack(); change(b, 0, "age", "-41"); b.save(); await settled(r, b); #expect(person(name, id, "age") == "-41")
    }

    // MARK: Nothing is lost without a question

    @Test func writingOverTheLineKeepsWhatWaits() async {
        let (r, b) = await open(); defer { r.end() }; await run(r, b, "select 1 as one"); await go(r, b, "users"); change(b, 0, "name", "A"); let text = b.sql
        _ = b.earlier(); #expect(b.sql == "select 1 as one" && b.unsaved == 1 && r.model.databases.unfinished.count == 1, "\(b.unsaved)"); b.takeBackLast(); #expect(b.sql == text && b.waiting.count == 1, "Esc leads back to it: \(b.sql)")
        _ = b.earlier(); await go(r, b, "orders"); #expect(b.unsaved == 1 && b.hidden.count == 1 && b.sql == b.page.sql, "\(b.unsaved)"); b.showHidden(); await settled(r, b); #expect(b.sql == text && b.waiting.count == 1, "\(b.sql)")
        b.sql += " and true"; b.sort(by: "email"); await settled(r, b); #expect(b.waiting.count == 1 && b.sql == b.page.sql && b.history.first?.text == text + " and true", "\(b.sql)")
    }
    @Test func whatWasTypedIsThereAgainAfterLeaving() async {
        let (r, b) = await open(); defer { r.end() }; b.sql = "select 2 as two"; r.model.databases.leave(b); #expect(r.model.databases.memory("dev").history.first?.text == "select 2 as two")
        let c = r.model.databases.browse("dev"); #expect(await r.wait { c.phase == .open && !c.isBusy }); c.sql = "select 3 as three"; r.model.databases.leaveAll(); #expect(r.model.databases.memory("dev").history.first?.text == "select 3 as three")
    }
    @Test func changesToOneRowOnTwoPagesComeTogether() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); change(b, 0, "name", "A"); await go(r, b, "orders"); await go(r, b, "users"); change(b, 0, "note", "B"); #expect(b.unsaved == 2)
        b.goBack(); await settled(r, b); b.goBack(); await settled(r, b); #expect(b.page.table?.name == "users" && b.unsaved == 2 && b.changed == [place(b, 0, "name"): "A", place(b, 0, "note"): "B"], "\(b.unsaved), \(b.changed)"); #expect(b.waiting.map(\.values) == [[.init("name", "A"), .init("note", "B")]], "\(b.waiting.map(\.sql))")
    }

    // MARK: Someone's own transaction

    @Test func aTransactionOnTheServerItselfStaysOpen() async {
        let r = servers("dev"), d = r.model.databases; defer { r.end() }; let s = d.browse("dev"); #expect(await r.wait { s.phase == .open && !s.isBusy }); s.sql = "begin"; s.run(); await settled(r, s); #expect(s.isInTransaction)
        let b = d.browse("dev/shop"); #expect(await r.wait { b.phase == .open }); #expect(s.isInTransaction && s.isConnected && d.unfinished.contains { $0 === s })
    }
    @Test func aPauseOfTheNetworkDoesntEndATransaction() async throws {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await run(r, b, "begin"); await run(r, b, "insert into plain values (99, 'x')"); #expect(b.isInTransaction)
        let pid = try #require(pid_t(LivePostgres.psql("postgres", "select pid from pg_stat_activity where datname = '\(name)' and state = 'idle in transaction'")))
        // The server's own process for this connection stands still for a while.
        kill(pid, SIGSTOP); defer { kill(pid, SIGCONT) }; b.go(to: b.catalog!.find(schema: nil, name: "users")!); await r.pause(0.2); b.go(to: b.catalog!.find(schema: nil, name: "orders")!); await r.pause(4.6); kill(pid, SIGCONT); await settled(r, b)
        #expect(b.isInTransaction && b.page.table?.name == "orders", "\(String(describing: b.problem))"); await run(r, b, "commit"); #expect(count(name) == "31")
    }
    @Test func aFileItWaitsForDoesntEndATransaction() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await run(r, b, "begin"); await run(r, b, "insert into plain values (99, 'x')"); await run(r, b, "copy plain from stdin")
        #expect(b.problem?.text.contains("file") == true && b.isInTransaction && !b.isTransactionBroken, "\(String(describing: b.problem))"); await run(r, b, "commit"); #expect(count(name) == "31")
    }
    @Test func aTransactionCanBeMadeReadOnly() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        for text in ["set transaction read only", "set local transaction_read_only = on"] {
            await run(r, b, "begin"); await run(r, b, text); await run(r, b, "insert into plain values (99, 'x')"); #expect(b.problem?.code == "25006", "\(text): \(String(describing: b.problem))"); await run(r, b, "rollback")
        }
        await run(r, b, "begin"); await run(r, b, "set transaction isolation level serializable"); #expect(b.problem == nil, "\(String(describing: b.problem))"); await run(r, b, "rollback"); #expect(count(name) == "30")
    }

    // MARK: Connections

    @Test func noConnectionIsLeftBehind() async {
        func links(_ name: String) -> String { LivePostgres.psql("postgres", "select count(*) from pg_stat_activity where datname = '\(name)'") }
        let name = own(), (r, b) = await open("dev", ["dev": name]); await go(r, b, "users"); #expect(await r.wait { b.page.total == .exact(420) }); #expect(Int(links(name))! > 0); r.model.databases.leave(b); #expect(await r.wait { links(name) == "0" }, "left: \(links(name))")
        let c = r.model.databases.browse("dev"); #expect(await r.wait { c.phase == .open && !c.isBusy }); r.end(); #expect(await r.wait { links(name) == "0" }, "at the end: \(links(name))")
    }

    // MARK: The right rows

    @Test func theChosenRowsStayTheSameOnes() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let p = b.page, last = p.columns.count - 1, old = ids(b, 1...2)
        p.anchor = GridPlace(row: 2, column: last); p.cursor = GridPlace(row: 1, column: 0); _ = LivePostgres.psql(name, "insert into users (email, name, status, created_at) values ('new@example.com', 'New', 'active', now() + interval '1 day')"); b.reload(); await settled(r, b)
        #expect(column(b, "name")[0] == "New"); if let a = p.anchor, let c = p.cursor { #expect(ids(b, min(a.row, c.row)...max(a.row, c.row)) == old && c.column == 0 && a.column == last, "\(a) \(c)") } else { Issue.record("nothing is chosen any more") }
        _ = LivePostgres.psql(name, "delete from orders where user_id = \(old[1]!); delete from audit.log where who = \(old[1]!); delete from users where id = \(old[1]!)"); b.reload(); await settled(r, b); #expect(p.anchor == nil, "one of them is gone, so it isn't the same choice any more")
    }
    @Test func aMenuIsAboutTheRowItWasOpenedFor() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = Int(ids(b, 1...1)[0]!)!, grid = r.main.browserView.grid; grid.show(b); b.page.cursor = GridPlace(row: 1, column: 0)
        let menu = grid.menu(for: GridPlace(row: 1, column: 0)); _ = LivePostgres.psql(name, "insert into users (email, name, status, created_at) values ('new@example.com', 'New', 'active', now() + interval '1 day')"); b.reload(); await settled(r, b)
        menu?.items.first { $0.title == "Delete Row" }.map { _ = NSApp.sendAction($0.action!, to: $0.target, from: $0) }; #expect(b.waiting.map(\.row["id"]) == ["\(id)"], "\(b.sql)")
    }
    @Test func aColumnThatGoesWhileScrollingIsNoTrouble() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); _ = LivePostgres.psql(name, "alter table users drop column note"); b.more(); await settled(r, b)
        func isWhole(_ n: Int) -> Bool { b.page.rows.count == n && b.page.rows.allSatisfy { $0.count == b.page.columns.count } && !b.page.columns.contains { $0.name == "note" } }
        #expect(isWhole(200), "\(b.page.rows.count) \(b.page.columns.count) \(Set(b.page.rows.map(\.count)))"); b.more(); await settled(r, b); #expect(isWhole(400), "\(b.page.rows.count)")
    }
}
