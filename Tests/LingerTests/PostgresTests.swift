import Foundation
import LingerCore
import Testing
import os
@testable import Linger

@Suite(.enabled(if: LivePostgres.isInstalled)) struct PostgresTests {
    private func connect(_ database: String = "shop", _ more: [String: String] = [:]) async throws -> Postgres {
        let library = try #require(PostgresLibrary.find(beside: LivePostgres.programs + "/psql")), p = Postgres(library)
        try await p.open(["host": LivePostgres.folder, "user": "me", "dbname": database].merging(more) { $1 }); return p
    }
    private func problem(_ p: Postgres, _ sql: String) async -> Postgres.Problem? { do { _ = try await p.run(sql); return nil } catch { return error } }
    private func problem(_ body: () async throws(Postgres.Problem) -> Void) async -> Postgres.Problem? { do { try await body(); return nil } catch { return error } }

    /// Until it's at work. On a busy Mac it can be through before anyone looks.
    private func begun(_ c: Postgres, or isDone: OSAllocatedUnfairLock<Bool>) async { while !c.isBusy, !isDone.withLock({ $0 }) { await Task.yield() } }
    /// Reading takes several steps, and it can be stopped in any of them.
    @Test func canBeStoppedAtAnyMoment() async throws {
        let c = try await connect(); defer { c.close() }; var heard = 0
        for i in 0..<40 {
            let wait = Double(i) * 0.00005, isDone = OSAllocatedUnfairLock(initialState: false)
            async let a = problem { () async throws(Postgres.Problem) in defer { isDone.withLock { $0 = true } }; _ = i % 2 == 0 ? try await c.read("select pg_sleep(0.3)") : try await c.look("select pg_sleep(0.3)", seconds: 5) }
            await begun(c, or: isDone); let start = Date(); while Date().timeIntervalSince(start) < wait {}; c.stop()
            if await a?.wasStopped == true { heard += 1 }
            #expect(c.transaction == .none)
        }
        #expect(heard == 40); #expect(try await c.run("select 1").rows == [["1"]])
    }
    @Test func aStoppedChangeLeavesNothing() async throws {
        let name = LivePostgres.shopOfItsOwn(), c = try await connect(name); defer { c.close() }; var isKept = 0
        for i in 0..<30 {
            let before = LivePostgres.psql(name, "select name from users where id = 2"), wait = Double(i) * 0.00004, isDone = OSAllocatedUnfairLock(initialState: false)
            async let a = problem { () async throws(Postgres.Problem) in defer { isDone.withLock { $0 = true } }; _ = try await c.edit([.init(sql: "update users set name = 'n\(i)' where id = 2", check: "select name from users where id = 2 for no key update", expected: [before])]) }
            await begun(c, or: isDone); let start = Date(); while Date().timeIntervalSince(start) < wait {}; c.stop()
            let p = await a, now = LivePostgres.psql(name, "select name from users where id = 2"); #expect(c.transaction == .none)
            if let p { #expect(p.wasStopped && !p.isUnknown && now == before, "\(p)") } else { isKept += 1; #expect(now == "n\(i)") }
        }
        #expect(isKept < 30)
    }
    @Test func readsRows() async throws {
        let p = try await connect(), a = try await p.run("select id, name, note, is_active, null as nothing, 'né 😀' as odd, '' as empty from users order by id limit 2")
        #expect(a.columns.map(\.name) == ["id", "name", "note", "is_active", "nothing", "odd", "empty"] && a.columns.map(\.type) == [20, 25, 25, 16, 25, 25, 25] && a.columns[0].number == 1 && a.columns[0].table != 0 && a.columns[4].table == 0)
        #expect(a.rows == [["1", "Ben Meyer", nil, "t", nil, "né 😀", ""], ["2", "Chitra Iyer", nil, "t", nil, "né 😀", ""]] && !a.hasMore && a.command == "SELECT 2" && a.seconds < 2, "\(a.rows)"); p.close()
    }
    /// Someone can tell the server to send other letters, as old backups do. Here they are always the same ones.
    @Test func lettersStayTheSame() async throws {
        let p = try await connect(); defer { p.close() }
        for set in ["set client_encoding to 'LATIN1'", "select set_config('client_encoding', 'SQL_ASCII', false)", "begin", "set names 'WIN1252'", "rollback", "begin; set client_encoding to 'LATIN1'; select 1/0"] { _ = try? await p.change(set); if p.transaction == .failed { _ = try await p.run("rollback") }; let a = try await p.run("select 'José 😀' as a, length('José')"); #expect(a.rows == [["José 😀", "4"]], "\(set): \(a.rows)") }
    }
    @Test func stopsWhenThereIsEnough() async throws {
        let p = try await connect(), start = Date(), many = "select i, repeat('x', 100) from (select generate_series(1, 200000000) i) x", a = try await p.read(many, limit: 1000)
        #expect(a.rows.count == 1000 && a.hasMore && a.rows.last?[0] == "1000" && Date().timeIntervalSince(start) < 4, "\(Date().timeIntervalSince(start))")
        #expect(try await p.read("select 1").rows == [["1"]] && p.transaction == .none, "the connection goes on"); #expect(try await p.read("select i from generate_series(1, 1000) i", limit: 1000).hasMore == false)
        // Inside a transaction of one's own as well, and that stays as it is.
        _ = try await p.run("begin"); let again = Date(), b = try await p.read(many, limit: 10); #expect(b.rows.count == 10 && b.hasMore && p.transaction == .open && Date().timeIntervalSince(again) < 4); p.close()
    }
    @Test func readingCannotChangeAnything() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name); func left() -> String { LivePostgres.psql(name, "select count(*) from plain") }
        _ = try await p.change("create function tidy() returns bigint language sql as 'delete from plain where a > 20; select count(*) from plain'")
        for sql in ["select tidy()", "select * from plain for update", "select nextval('users_id_seq')"] { #expect(await problem { () async throws(Postgres.Problem) in _ = try await p.read(sql) }?.code == "25006", "\(sql)"); #expect(p.transaction == .none) }; #expect(left() == "30")
        // In someone's own transaction too, which goes on as if nothing had been.
        _ = try await p.run("begin"); _ = try await p.change("delete from plain where a = 1"); #expect(await problem { () async throws(Postgres.Problem) in _ = try await p.read("select tidy()") }?.code == "25006"); #expect(p.transaction == .open)
        #expect(try await p.read("select count(*) from plain").rows == [["29"]]); #expect(await problem { () async throws(Postgres.Problem) in _ = try await p.read("select x") }?.code == "42703"); #expect(p.transaction == .open); _ = try await p.change("delete from plain where a = 2"); #expect(try await p.run("commit").command == "COMMIT"); #expect(left() == "28")
        // What someone sets for the connection stays, if that's what they want.
        let set = "select set_config('search_path', 'audit', false)"; _ = try await p.read(set); #expect(await problem { () async throws(Postgres.Problem) in _ = try await p.read("select count(*) from log") } != nil); _ = try await p.read(set, keeps: true); #expect(try await p.read("select count(*) from log").rows == [["40"]]); p.close()
    }
    @Test func changesGoToTheirEnd() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name)
        let a = try await p.change("insert into plain select i from generate_series(1, 30000) i returning a", limit: 10); #expect(a.rows.count == 10 && a.hasMore && a.command == "INSERT 0 30000"); #expect(LivePostgres.psql(name, "select count(*) from plain") == "30030", "showing only some of the rows undoes nothing")
        // A mistake doesn't spoil an open transaction.
        _ = try await p.change("begin", isAlone: true); _ = try await p.change("delete from plain where b is null"); let e = await problem { () async throws(Postgres.Problem) in _ = try await p.change("delete from plain where x = 1") }; #expect(e?.code == "42703" && e?.position == 25 && p.transaction == .open, "\(String(describing: e))")
        #expect(try await p.read("select count(*) from plain").rows == [["30"]]); #expect(try await p.change("commit", isAlone: true).command == "COMMIT" && p.transaction == .none); #expect(LivePostgres.psql(name, "select count(*) from plain") == "30")
        // Some things can only be done on their own.
        #expect(try await p.change("vacuum plain").command == "VACUUM"); p.close()
    }
    private func edit(_ p: Postgres, _ all: Postgres.Edit..., patience: Double = 10) async -> Postgres.Problem? { do { _ = try await p.edit(all, patience: patience); return nil } catch { return error } }
    private func rename(_ id: Int, from old: String?, to new: String) -> Postgres.Edit { .init(sql: "update users set name = '\(new)' where id = \(id) returning name, id", check: "select name from users where id = \(id) for no key update", expected: [old]) }
    @Test func editsHitExactlyOneRow() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name); func now(_ id: Int) -> String { LivePostgres.psql(name, "select name from users where id = \(id)") }; func left() -> String { LivePostgres.psql(name, "select count(*) from plain") }
        let a = try await p.edit([rename(2, from: "Chitra Iyer", to: "Zoë")]); #expect(a.count == 1 && a[0].rows == [["Zoë", "2"]] && a[0].command == "UPDATE 1" && p.transaction == .none && now(2) == "Zoë")
        // Someone else has been faster.
        let e = await edit(p, rename(2, from: "Chitra Iyer", to: "Max")); #expect(e?.code == Postgres.Problem.changed && e?.clashes == [.init(index: 0, found: ["Zoë"])] && e?.index == 0 && p.transaction == .none && now(2) == "Zoë", "\(String(describing: e))"); #expect(await edit(p, rename(9999, from: "x", to: "Max"))?.code == Postgres.Problem.gone)
        // It would have hit more, or nothing at all.
        let many = await edit(p, .init(sql: "delete from plain where a in (3, 4)")); #expect(many?.code == Postgres.Problem.several && many?.text.contains("2 rows") == true && left() == "30", "\(String(describing: many))"); #expect(await edit(p, .init(sql: "delete from users where id = 9999"))?.code == Postgres.Problem.gone)
        // In someone's own transaction, everything else in it stays.
        _ = try await p.run("begin"); _ = try await p.change("delete from plain where a > 10"); #expect(await edit(p, .init(sql: "delete from plain where a in (3, 4)"))?.code == Postgres.Problem.several); #expect(p.transaction == .open); #expect(await edit(p, rename(3, from: "Dev Okafor", to: "Max")) == nil); #expect(now(3) == "Dev Okafor" && p.transaction == .open)
        _ = try await p.run("commit"); #expect(now(3) == "Max" && left() == "10"); #expect(await edit(p, .init(sql: "update users set status = null where id = 3"))?.code == "23502"); #expect(p.transaction == .none); p.close()
    }
    @Test func severalEditsAreMadeTogether() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name); func names() -> String { LivePostgres.psql(name, "select string_agg(name, ',' order by id) from users where id in (2, 3)") }
        let e = await edit(p, rename(2, from: "Chitra Iyer", to: "A"), rename(3, from: "someone", to: "B")); #expect(e?.index == 1 && e?.code == Postgres.Problem.changed && e?.clashes == [.init(index: 1, found: ["Dev Okafor"])] && names() == "Chitra Iyer,Dev Okafor", "\(names())")
        let wrong = await edit(p, rename(2, from: "Chitra Iyer", to: "A"), .init(sql: "update users set age = 'old' where id = 3")); #expect(wrong?.index == 1 && wrong?.code == "22P02" && wrong?.position == 24 && names() == "Chitra Iyer,Dev Okafor", "\(String(describing: wrong))")
        #expect(await edit(p, rename(2, from: "Chitra Iyer", to: "A"), rename(3, from: "Dev Okafor", to: "B"), .init(sql: "update users set age = 41 where id = 2")) == nil); #expect(names() == "A,B"); p.close()
    }
    @Test func saysEverythingThatIsInTheWayAtOnce() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name), e = await edit(p, rename(2, from: "x", to: "A"), rename(3, from: "Dev Okafor", to: "B"), rename(9999, from: "y", to: "C"), rename(4, from: nil, to: "D"))
        #expect(e?.clashes.map(\.index) == [0, 2, 3] && e?.clashes.map(\.found).first == ["Chitra Iyer"] && e?.clashes[1].found == nil && e?.code == Postgres.Problem.changed && e?.index == nil, "\(String(describing: e))"); #expect(LivePostgres.psql(name, "select name from users where id = 3") == "Dev Okafor")
        // Two texts that look the same and aren't.
        _ = LivePostgres.psql(name, "update users set name = 'Zoe' || chr(776) where id = 2"); #expect(await edit(p, rename(2, from: "Zoë", to: "A"))?.clashes.count == 1); #expect(await edit(p, rename(2, from: "Zoe\u{308}", to: "A")) == nil); p.close()
    }
    /// The server would stop reading there, and do something else than what stands in the line.
    @Test func nothingIsCutOffOnItsWay() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name), bad = "delete from plain\u{0} where a = 1"; func left() -> String { LivePostgres.psql(name, "select count(*) from plain") }
        for e in [await problem { () async throws(Postgres.Problem) in _ = try await p.run(bad) }, await problem { () async throws(Postgres.Problem) in _ = try await p.read(bad) }, await problem { () async throws(Postgres.Problem) in _ = try await p.change(bad) }, await problem { () async throws(Postgres.Problem) in _ = try await p.look(bad, seconds: 5) }, await problem { () async throws(Postgres.Problem) in _ = try await p.copy(bad) { _ in } }, await edit(p, .init(sql: bad)), await edit(p, .init(sql: "delete from plain where a = 1", check: "select from plain\u{0} where a = 1"))] {
            #expect(e?.text.contains("There’s an invisible character in this") == true && e?.isLost == false && e?.wasStopped == false && p.transaction == .none && left() == "30", "\(String(describing: e))")
        }
        _ = try await p.run("begin"); #expect(await problem { () async throws(Postgres.Problem) in _ = try await p.change(bad) } != nil); #expect(await edit(p, .init(sql: bad)) != nil); #expect(p.transaction == .open); _ = try await p.run("commit"); #expect(left() == "30"); p.close()
    }
    /// Rows that name each other can only go together. When that isn't the reason, it is still said which one can't go.
    @Test func saysWhichRowCantGo() async throws {
        let name = LivePostgres.shopOfItsOwn(); _ = LivePostgres.psql(name, "create table head (id int primary key, next int); insert into head values (1, 2), (2, 3), (3, 1), (4, null); alter table head add foreign key (next) references head; create table tail (id int primary key, head int references head); insert into tail values (1, 2)"); let p = try await connect(name), head = UInt32(LivePostgres.psql(name, "select 'head'::regclass::oid"))!
        func gone(_ id: Int) -> Postgres.Edit { .init(sql: "delete from head where id = \(id)", check: "select id from head where id = \(id)", hold: "for update", expected: ["\(id)"], table: head, isDeletion: true) }; func left() -> String { LivePostgres.psql(name, "select count(*) from head") }
        var e = await edit(p, gone(4), gone(2)); #expect(e?.code == "23503" && e?.index == 1 && e?.text.contains("violates foreign key") == true && left() == "4", "\(String(describing: e))")
        e = await edit(p, gone(1), gone(2), gone(3)); #expect(e?.code == "23503" && e?.index == nil && e?.detail?.contains("(2) is still referenced from table \"tail\"") == true && left() == "4", "the circle isn't what is in the way: \(String(describing: e))"); _ = LivePostgres.psql(name, "delete from tail"); #expect(await edit(p, gone(1), gone(2), gone(3)) == nil); #expect(left() == "1"); p.close()
    }
    /// It isn't deleted, it only has another key by then.
    @Test func saysWhyARowIsntWhereItWas() async throws {
        let name = LivePostgres.shopOfItsOwn(); _ = LivePostgres.psql(name, "create table head (id int primary key); create table part (head int references head on update cascade on delete cascade, n int, word text, primary key (head, n)); insert into head values (1); insert into part values (1, 1, 'a')"); let p = try await connect(name), part = "part where head = 1 and n = 1", word = Postgres.Edit(sql: "update part set word = 'b' where head = 1 and n = 1", check: "select word from \(part)", hold: "for no key update", expected: ["a"], look: "select from \(part)")
        var e = await edit(p, .init(sql: "update head set id = 9 where id = 1", check: "select id from head where id = 1", hold: "for no key update", expected: ["1"], isNamedElse: true), word); #expect(e?.code == Postgres.Problem.taken && e?.index == 1 && e?.text == "Another one of these changes gives this row another key, so they can’t be saved together.", "\(String(describing: e))")
        e = await edit(p, .init(sql: "delete from head where id = 1", check: "select id from head where id = 1", hold: "for update", expected: ["1"], isDeletion: true), word); #expect(e?.code == Postgres.Problem.taken && e?.text == "This row is deleted along with another one, so it can’t be changed.", "\(String(describing: e))"); #expect(LivePostgres.psql(name, "select head, word from part") == "1|a"); p.close()
    }
    /// A trigger can go on changing a row after it has been changed.
    @Test func asksForTheRowOnceMoreAtTheEnd() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name); _ = LivePostgres.psql(name, "create function loud() returns trigger language plpgsql as $$ begin if new.name <> upper(new.name) then update users set name = upper(new.name) where id = new.id; end if; return null; end $$; create constraint trigger loud after update on users deferrable initially deferred for each row execute function loud()")
        let a = try await p.edit([rename(2, from: "Chitra Iyer", to: "zoe"), .init(sql: "delete from plain where a = 1", table: UInt32(LivePostgres.psql(name, "select 'plain'::regclass::oid"))!, isDeletion: true)]) { i, a in i == 0 ? "select name, id from users where id = \(a.rows[0][1]!)" : nil }; #expect(a[0].rows == [["ZOE", "2"]] && a[0].first == ["name": "ZOE", "id": "2"] && a[0].command == "UPDATE 1", "\(a)")
        #expect(try await p.edit([rename(2, from: "ZOE", to: "max")])[0].rows == [["max", "2"]], "nobody has asked"); #expect(LivePostgres.psql(name, "select name from users where id = 2") == "MAX"); p.close()
    }
    /// Shops with desks, and notes that only lose their desk. A tree, a table in parts, and one with a child of the old kind.
    private static let linked = #"""
    create table shops (id int primary key); create table desks (id int primary key, shop int references shops on delete cascade); create table notes (id int primary key, desk int references desks on delete set null);
    insert into shops values (1), (2), (3); insert into desks values (11, 1), (12, 1), (21, 2); insert into notes values (111, 11), (112, 11), (121, 12), (211, 21);
    create table tree (id int primary key, parent int references tree on delete cascade); insert into tree values (1, null), (2, 1), (3, 2), (4, 1), (5, null);
    create table parts (id int primary key) partition by range (id); create table parts_low partition of parts for values from (0) to (10); create table parts_high partition of parts for values from (10) to (20); insert into parts values (1), (2), (11), (12), (13);
    create table bits (id int primary key, part int references parts on delete cascade); insert into bits values (1, 1), (2, 11), (3, 12);
    create table old (id int primary key); create table old_child (primary key (id)) inherits (old); insert into old_child values (1), (2);
    create table log (id int generated always as identity primary key, what text); create table doors (id int primary key); create table keys (id int primary key, door int); insert into doors values (1), (2); insert into keys values (1, 1), (2, 1), (3, 2);
    create function tidy() returns trigger language plpgsql as $$ begin delete from keys where door = old.id; insert into log (what) values ('a door'); update log set what = 'the door'; return old; end $$; create trigger tidy after delete on doors for each row execute function tidy();
    """#
    @Test func saysWhatGoesAlongWithADeletion() async throws {
        let name = LivePostgres.shopOfItsOwn(); _ = LivePostgres.psql(name, Self.linked); let p = try await connect(name); func rows(_ t: String) -> String { LivePostgres.psql(name, "select count(*) from \(t)") }
        func gone(_ t: String, _ id: Int) -> Postgres.Edit { .init(sql: "delete from \(t) where id = \(id)", check: "select from \(t) where id = \(id) for update", table: UInt32(LivePostgres.psql(name, "select '\(t)'::regclass::oid"))!, isDeletion: true) }
        func along(_ all: Postgres.Edit..., known: [Postgres.Along] = []) async -> [Postgres.Along]? { do { return try await p.edit(all, along: known).last?.along } catch { #expect(error.code == Postgres.Problem.more && p.transaction == .none, "\(error)"); return error.along } }
        // Desks go with their shop, over two steps, and the notes lose their desk.
        let first = await along(gone("shops", 1)); #expect(first == [.init(table: "desks", gone: 2), .init(table: "notes", changed: 3)] && rows("shops") == "3" && rows("desks") == "3", "\(String(describing: first))")
        #expect(await along(gone("shops", 1), gone("shops", 2)) == [.init(table: "desks", gone: 3), .init(table: "notes", changed: 4)]); _ = LivePostgres.psql(name, "insert into desks values (13, 1)")
        #expect(await along(gone("shops", 1), known: first!) == [.init(table: "desks", gone: 3), .init(table: "notes", changed: 3)], "it has become more since"); #expect(rows("shops") == "3"); _ = LivePostgres.psql(name, "delete from desks where id in (12, 13)")
        #expect(await along(gone("shops", 1), known: first!) == [.init(table: "desks", gone: 1), .init(table: "notes", changed: 2)] && rows("shops") == "2" && rows("desks") == "1", "less than that is fine, and what is said then is what has happened")
        // Nothing else, so there is nothing to say.
        #expect(await along(gone("shops", 3)) == [] && rows("shops") == "1"); #expect(await along(gone("shops", 2), known: [.init(table: "desks", gone: 1), .init(table: "notes", changed: 1)])?.count == 2 && rows("desks") == "0")
        // Rows of the same table. Whoever has chosen them knows.
        #expect(await along(gone("tree", 1)) == [.init(table: "tree", gone: 3)]); #expect(await along(gone("tree", 1), gone("tree", 2)) == [.init(table: "tree", gone: 2)] && rows("tree") == "5"); #expect(await along(gone("tree", 1), gone("tree", 2), gone("tree", 3), gone("tree", 4)) == [] && rows("tree") == "1")
        // The row itself isn't one of them, wherever it is kept.
        #expect(await along(gone("parts", 2)) == [] && rows("parts") == "4"); #expect(await along(gone("parts", 1)) == [.init(table: "bits", gone: 1)]); #expect(await along(gone("parts_high", 11)) == [.init(table: "bits", gone: 1)]); #expect(await along(gone("parts_high", 13)) == [] && rows("parts") == "3"); #expect(await along(gone("old", 1)) == [] && rows("old") == "1")
        // A trigger can do the same. What it only writes down is no loss.
        #expect(await along(gone("doors", 1)) == [.init(table: "keys", gone: 2)] && rows("doors") == "2" && rows("log") == "0"); p.close()
    }
    @Test func onlyCountsWhatThisDeletionTakesAlong() async throws {
        let name = LivePostgres.shopOfItsOwn(); _ = LivePostgres.psql(name, Self.linked); let p = try await connect(name); func id(_ t: String) -> UInt32 { UInt32(LivePostgres.psql(name, "select '\(t)'::regclass::oid"))! }
        let shop = Postgres.Edit(sql: "delete from shops where id = 3", check: "select from shops where id = 3 for update", table: id("shops"), isDeletion: true), note = Postgres.Edit(sql: "update notes set desk = null where id = 111 returning id", check: "select desk from notes where id = 111 for no key update", expected: ["11"], table: id("notes"))
        _ = try await p.run("begin"); _ = try await p.change("delete from tree"); #expect(try await p.edit([note, shop]).last?.along == [], "neither what came before, nor the other change that is saved with it"); #expect(p.transaction == .open)
        let two = Postgres.Edit(sql: "delete from shops where id = 2", check: "select from shops where id = 2 for update", table: id("shops"), isDeletion: true); #expect(await edit(p, two)?.along == [.init(table: "desks", gone: 1), .init(table: "notes", changed: 1)] && p.transaction == .open)
        #expect(try await p.read("select count(*) from shops").rows == [["2"]], "everything else in their transaction stays"); _ = try await p.run("rollback"); p.close()
    }
    @Test func doesNotWaitForeverForARow() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name), other = try await connect(name); _ = try await other.run("begin"); _ = try await other.run("update users set name = 'Mine' where id = 2"); let start = Date()
        let e = await edit(p, rename(2, from: "Chitra Iyer", to: "A"), patience: 0.4); #expect(e?.text.contains("Someone else is changing this row") == true && e?.isLost == false && p.transaction == .none && Date().timeIntervalSince(start) < 3, "\(String(describing: e))")
        _ = try await other.run("commit"); #expect(await edit(p, rename(2, from: "Chitra Iyer", to: "A"), patience: 0.4)?.clashes.first?.found == ["Mine"]); p.close(); other.close()
    }
    @Test func knowsWhenNobodyKnows() async throws {
        let name = LivePostgres.shopOfItsOwn(); func cut(after: Double) -> Task<String, Never> { Task.detached { try? await Task.sleep(for: .seconds(after)); return LivePostgres.psql("postgres", "select pg_terminate_backend(pid) from pg_stat_activity where datname = '\(name)' and application_name <> 'other'") } }
        // Before the end, nothing can have been kept.
        var p = try await connect(name); let other = try await connect(name); _ = try await other.run("set application_name = 'other'"); _ = try await other.run("begin"); _ = try await other.run("update users set name = 'Mine' where id = 2")
        var cutting = cut(after: 0.3), e = await edit(p, rename(2, from: "Chitra Iyer", to: "A")); _ = await cutting.value; #expect(e?.isLost == true && e?.isUnknown == false, "\(String(describing: e))"); _ = try await other.run("rollback")
        // Slow rules have their turn before that, too.
        _ = LivePostgres.psql(name, "create function slow() returns trigger language plpgsql as $$ begin perform pg_sleep(1.5); return null; end $$; create constraint trigger slow after update on users deferrable initially deferred for each row execute function slow()")
        p = try await connect(name); cutting = cut(after: 0.5); e = await edit(p, rename(2, from: "Chitra Iyer", to: "A")); _ = await cutting.value; #expect(e?.isLost == true && e?.isUnknown == false && LivePostgres.psql(name, "select name from users where id = 2") == "Chitra Iyer", "\(String(describing: e))"); other.close()
        // Only while it is being kept, it can have worked or not.
        _ = LivePostgres.psql(name, "drop trigger slow on users"); let bad = await BadNetwork(); defer { Task { @MainActor in bad.end() } }; while !FileManager.default.fileExists(atPath: bad.folder + "/.s.PGSQL.5432") { try await Task.sleep(for: .milliseconds(20)) }
        for (mode, then) in [("before", "Chitra Iyer"), ("after", "A")] {
            p = try await connect(name, ["host": bad.folder]); await bad.rule("\"is\": \"commit\", \"mode\": \"\(mode)\""); e = await edit(p, rename(2, from: "Chitra Iyer", to: "A"))
            #expect(e?.isLost == true && e?.isUnknown == true && LivePostgres.psql(name, "select name from users where id = 2") == then, "\(mode): \(String(describing: e))"); p.close()
        }
    }
    @Test func aBrokenTransactionIsLeftAlone() async throws {
        let p = try await connect(); _ = try await p.run("begin"); _ = try await p.run("savepoint mine"); _ = await problem(p, "select x"); #expect(p.transaction == .failed)
        #expect(await problem { () async throws(Postgres.Problem) in _ = try await p.look("select 1", seconds: 5) }?.code == "25P02"); #expect(p.transaction == .failed)
        #expect(await problem { () async throws(Postgres.Problem) in _ = try await p.read("select 1") }?.code == "25P02"); #expect(p.transaction == .failed)
        #expect(await problem { () async throws(Postgres.Problem) in _ = try await p.edit([.init(sql: "delete from plain where a = 1")]) }?.code == "25P02"); #expect(p.transaction == .failed)
        _ = try await p.run("rollback to mine"); #expect(p.transaction == .open, "so their own way back still works"); p.close()
    }
    @Test func saysWhatIsWrong() async throws {
        let p = try await connect(), e = try #require(await problem(p, "select emial from users"))
        #expect(e.text == "column \"emial\" does not exist" && e.position == 8 && e.hint == "Perhaps you meant to reference the column \"users.email\"." && e.code == "42703" && !e.isLost)
        #expect(await problem(p, "select 1; select 2")?.text == "cannot insert multiple commands into a prepared statement", "one statement at a time, whatever it looks like to us")
        let d = try #require(await problem(p, "insert into users (email, status) values ('ben.meyer1@example.com', 'x')")); #expect(d.detail == "Key (email)=(ben.meyer1@example.com) already exists." && p.transaction == .none)
        _ = try await p.run("begin"); _ = await problem(p, "select x"); #expect(p.transaction == .failed); _ = try await p.run("rollback"); #expect(p.transaction == .none)
        #expect(try await p.run("do $$ begin raise notice 'hello %', 1; raise warning 'careful'; end $$").notes == ["hello 1", "careful"]); p.close()
    }
    @Test func onlyReads() async throws {
        let p = try await connect(LivePostgres.shopOfItsOwn())
        let a = try await p.look("select count(*) from plain", seconds: 5); #expect(a.rows == [["30"]] && p.transaction == .none)
        for sql in ["delete from plain", "create table x ()", "select nextval('users_id_seq')", "with d as (delete from plain returning *) select * from d"] { do { _ = try await p.look(sql, seconds: 5); Issue.record("\(sql) went through") } catch { #expect(error.code == "25006", "\(error)") }; #expect(p.transaction == .none) }
        do { _ = try await p.look("select pg_sleep(5)", seconds: 0.2); Issue.record("it never ended") } catch { #expect(error.isTooSlow, "\(error)") }
        // Someone at the server can end it as well. That isn't about how long it took.
        let pid = try await p.look("select pg_backend_pid()", seconds: 5).rows[0][0]!; Task.detached { try? await Task.sleep(for: .seconds(0.3)); _ = LivePostgres.psql("postgres", "select pg_cancel_backend(\(pid))") }
        do { _ = try await p.look("select pg_sleep(5)", seconds: 4); Issue.record("it never ended") } catch { #expect(!error.isTooSlow && !error.wasStopped && error.text.contains("canceling statement due to user request"), "\(error)") }
        do { _ = try await p.look("select x from plain", seconds: 5) } catch { #expect(error.position == 8, "counted from where the statement begins") }
        // In a transaction of someone's own, it sees what they see, and an error doesn't spoil it.
        _ = try await p.run("begin"); _ = try await p.run("delete from plain where a > 10"); #expect(try await p.look("select count(*) from plain", seconds: 5).rows == [["10"]])
        _ = try? await p.look("select x from plain", seconds: 5); #expect(p.transaction == .open); #expect(try await p.run("rollback").command == "ROLLBACK"); #expect(try await p.look("select count(*) from plain", seconds: 5).rows == [["30"]]); p.close()
    }
    @Test func someonesOwnStatementsCanBeKeptFromChangingAnything() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name); #expect(try await p.read("select a from plain order by a", limit: 3).rows == [["1"], ["2"], ["3"]] && p.transaction == .none)
        for sql in ["delete from plain", "select set_config('transaction_read_only', 'off', false), nextval('users_id_seq')", "commit; delete from plain", "select 1; delete from plain", "do $$ begin delete from plain; end $$"] { do { _ = try await p.read(sql); Issue.record("\(sql) went through") } catch { #expect(["25006", "42601", "25001"].contains(error.code), "\(error)") }; #expect(p.transaction == .none && p.isOpen) }
        for sql in ["set transaction read write", "set default_transaction_read_only = off", "commit", "begin"] { _ = try? await p.read(sql) }
        do { _ = try await p.read("delete from plain"); Issue.record("went through") } catch {}; #expect(LivePostgres.psql(name, "select count(*) from plain") == "30"); p.close()
    }
    @Test func canBeStopped() async throws {
        let p = try await connect(), start = Date(); async let long = problem(p, "select pg_sleep(20)"); try await Task.sleep(for: .seconds(0.3)); p.stop()
        let e = await long; #expect(e?.wasStopped == true && Date().timeIntervalSince(start) < 3, "\(String(describing: e))"); #expect(try await p.run("select 1").rows == [["1"]])
        p.stop(); #expect(try await p.run("select 2").rows == [["2"]], "there was nothing to stop"); p.close()
    }
    @Test func noticesAConnectionThatIsGone() async throws {
        let p = try await connect(), q = try await connect(), pid = try await p.run("select pg_backend_pid()").rows[0][0]!
        _ = try await q.run("select pg_terminate_backend(\(pid))"); let e = await problem(p, "select 1"); #expect(e?.isLost == true && !p.isOpen, "\(String(describing: e))")
        async let long = problem(q, "select pg_sleep(20)"); try await Task.sleep(for: .seconds(0.3)); q.close(); #expect(await long?.isLost == true, "closing doesn't wait for what is running")
        let library = try #require(PostgresLibrary.find(beside: LivePostgres.programs + "/psql"))
        do { try await Postgres(library).open(["host": LivePostgres.folder, "user": "me", "dbname": "nothing"]); Issue.record("opened") } catch { #expect(error.text == "database \"nothing\" does not exist" && error.isLost, "\(error)") }
        do { try await Postgres(library).open(["host": "/nowhere", "user": "me"]); Issue.record("opened") } catch { #expect(error.text.contains("No such file or directory"), "\(error)") }
    }
    @Test func savesAllRows() async throws {
        let p = try await connect(), file = URL(fileURLWithPath: LivePostgres.folder + "/out.csv"), n = try await p.save("select id, name, note from users order by id", to: file)
        let text = try String(contentsOf: file, encoding: .utf8); #expect(n == 420 && text.hasPrefix("id,name,note\n1,Ben Meyer,\n") && text.contains("\"Called twice.\nWants an invoice, and an answer by Friday.\"")); #expect(p.transaction == .none); #expect(try await p.run("select 1").rows == [["1"]])
        do { _ = try await p.save("select nothing", to: file); Issue.record("saved") } catch { #expect(error.position == 8 && (try? String(contentsOf: file, encoding: .utf8)) == text, "what was there stays") }; p.close()
    }
    @Test func savingDisturbsNothing() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name), file = URL(fileURLWithPath: LivePostgres.folder + "/some.csv"); _ = try await p.run("begin"); _ = try await p.change("delete from plain where a > 10")
        #expect(try await p.save("select * from plain", to: file) == 10 && p.transaction == .open, "with what has been changed so far"); #expect(await problem { () async throws(Postgres.Problem) in _ = try await p.save("select x", to: file) }?.code == "42703"); #expect(p.transaction == .open); _ = try await p.run("commit"); #expect(LivePostgres.psql(name, "select count(*) from plain") == "10")
        // Nowhere to write, or no room.
        let start = Date(); #expect(await problem { () async throws(Postgres.Problem) in _ = try await p.save("select * from users", to: URL(fileURLWithPath: "/nowhere/x.csv")) }?.text.contains("can’t be written") == true); #expect(try await p.read("select 1").rows == [["1"]] && Date().timeIntervalSince(start) < 2)
        let room = Counter(); let e = await problem { () async throws(Postgres.Problem) in _ = try await p.copy("select repeat('x', 1000) from generate_series(1, 3000000)") { data in if room.add(data.count) > 2_000_000 { throw CocoaError(.fileWriteOutOfSpace) } } }; #expect(e?.text.contains("space") == true && Date().timeIntervalSince(start) < 8, "\(String(describing: e))"); #expect(try await p.read("select 1").rows == [["1"]]); p.close()
    }
    private final class Counter: @unchecked Sendable { private let lock = NSLock(); private var n = 0; func add(_ more: Int) -> Int { lock.withLock { n += more; return n } } }
    @Test func closingAtAnyMomentIsSafe() async throws {
        for i in 0..<60 { let p = try await connect(); async let long = problem(p, "select pg_sleep(5)"); if i % 2 == 1 { await begun(p, or: OSAllocatedUnfairLock(initialState: false)) }; try await Task.sleep(for: .microseconds(i * 120)); p.stop(); if i % 2 == 0 { p.close() }; p.stop(); #expect(await long != nil); p.close(); p.stop() }
    }
    @Test func learnsWhatIsThere() async throws {
        let p = try await connect(), c = try Catalog(json: #require(try await p.look(Catalog.query, seconds: 10).rows[0][0]))
        #expect(c.version >= 180000 && c.database == "shop" && c.user == "me" && c.relations.map(\.sql) == ["audit.log", "\"Odd Name\"", "active_users", "empty", "events", "order_items", "orders", "plain", "products", "totals", "users"], "\(c.relations.map(\.sql))")
        let users = try #require(c.find(schema: nil, name: "users")); #expect(users.rows == 420 && users.note == "Everyone who has signed up" && c.find(schema: nil, name: "events")?.rows == 500 && c.find(schema: nil, name: "active_users")?.rows == nil && c.enums[0].values == ["calm", "happy", "angry"])
        let f = try TableFacts(json: #require(try await p.look(TableFacts.query(users.id), seconds: 10).rows[0][0]), enums: c.enums)
        #expect(f.primaryKey == ["id"] && f["mood"]?.values == ["calm", "happy", "angry"] && Set(f["status"]!.values) == ["active", "pending", "failed", "archived"] && f["plan"]?.note == "What they pay for" && f["email"]?.values == [] && f["is_active"]?.kind == .flag && f["tags"]?.kind == .list)
        #expect(Set(f.references.map { c[$0.table]!.sql + "." + $0.target[0] }) == ["orders.user_id", "audit.log.who"] && f.indexes.map(\.columns) == [["id"], ["email"]], "\(f.references) \(f.indexes)")
        let items = try TableFacts(json: #require(try await p.look(TableFacts.query(c.find(schema: nil, name: "order_items")!.id), seconds: 10).rows[0][0]), enums: c.enums)
        #expect(items.primaryKey == ["order_id", "product_id"] && items.link(of: "order_id").flatMap { c[$0.table]?.name } == "orders" && items.checks == ["CHECK ((amount > 0))"])
        // Only those that someone has made, and that are switched on. One on a part of a table counts for all of it.
        let own = LivePostgres.shopOfItsOwn(); _ = LivePostgres.psql(own, "create function nothing() returns trigger language plpgsql as $$ begin return null; end $$; create trigger t after update on users for each row execute function nothing(); create trigger t after update on plain for each row execute function nothing(); alter table plain disable trigger t; create rule r as on delete to empty do also select 1; create table days (d int primary key) partition by range (d); create table days_1 partition of days for values from (1) to (9); create trigger t after insert on days_1 for each row execute function nothing()")
        let q = try await connect(own), all = try Catalog(json: #require(try await q.look(Catalog.query, seconds: 10).rows[0][0])); for (t, has) in ["users": true, "plain": false, "empty": true, "days": true, "orders": false, "order_items": false] { #expect(try TableFacts(json: #require(try await q.look(TableFacts.query(all.find(schema: nil, name: t)!.id), seconds: 10).rows[0][0]), enums: []).hasTriggers == has, "\(t)") }; q.close()
        let names = try #require(try await p.look(Catalog.columnsQuery, seconds: 10).rows[0][0]); #expect(names.contains("\"last_seen\"")); p.close()
    }
    @Test func everyLookWorksOnTheServer() async throws {
        let p = try await connect(), c = try Catalog(json: #require(try await p.look(Catalog.query, seconds: 10).rows[0][0]))
        for t in c.relations {
            let f = try TableFacts(json: #require(try await p.look(TableFacts.query(t.id), seconds: 10).rows[0][0]), enums: c.enums); var looks = [Look.opening(t, f)]
            for column in f.columns { let value = try await p.look("select \(sqlName(column.name))::text from \(t.sql) where \(sqlName(column.name)) is not null limit 1", seconds: 5).rows.first?[0] ?? "1"
                for test in Condition.Test.allCases where !(column.kind == .json && [.more, .less, .atLeast, .atMost].contains(test)) && !(column.kind == .flag && t.name == "x") { looks.append(Look(table: t.tableName, conditions: [.test(column.name, test, test == .isNull || test == .isNotNull ? "" : value)], search: "a_%'\\", order: [.init(column.name, isDown: true, nullsLast: true)])) } }
            for l in looks { for sql in [l.sql(in: c, f), l.page(in: c, f, from: 10, count: 5), l.count(in: c, f)] { do { _ = try await p.look(#require(sql), seconds: 5) } catch { Issue.record("\(sql!) \(error)") } }
                #expect(SQLText(l.sql(in: c, f)!).statements.first.flatMap { Look(reading: $0, in: c, f) } == l, "\(l.sql(in: c, f)!)") }
        }
        p.close()
    }
}
