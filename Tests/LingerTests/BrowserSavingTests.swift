import AppKit
import LingerCore
import Testing
@testable import Linger

/// Saving changes when something is in the way: someone else at the same rows, what goes along, a line that was written differently, and a network that breaks.
extension Windows.BrowserTests {
    private func rowID(_ b: Browser, _ row: Int = 0) -> Int { Int(column(b, "id")[row]!)! }
    private func said(_ b: Browser) -> String { "it says: " + [b.problem?.text, b.problem?.hint, b.remark?.text, b.remark?.button].compactMap(\.self).joined(separator: " / ") }
    private func during(_ name: String, _ sql: String, _ seconds: Double) -> Task<String, Never> { Task.detached { LivePostgres.psql(name, "begin; \(sql); select pg_sleep(\(seconds)); commit") } }
    private func at(_ b: Browser, _ id: String, _ key: String = "id") -> Int { column(b, key).firstIndex(of: id) ?? 0 }
    private func sql(_ name: String, _ text: String) -> String { LivePostgres.psql(name, text) }

    /// Save, and at once a click on another table, which takes a while. The question about what goes along hasn't been on screen when ⌘S is pressed again.
    @Test func aQuestionNobodyHasSeenIsNoConsent() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end(); Browser.readingTime = 0 }; Browser.readingTime = 0.7
        await go(r, b, "orders"); b.deleteRows(0...0)
        let other = during(name, "lock table users in access exclusive mode", 4); await r.pause(0.5)
        b.save(); b.go(to: b.catalog!.find(schema: nil, name: "users")!)
        #expect(await r.wait { !b.isSaving }, "the save is over"); #expect(b.problem == nil && b.remark == nil, "nothing has been said so far: \(said(b))"); #expect(b.unsaved == 1)
        await r.pause(0.9); #expect(b.problem == nil && b.isBusy, "still nothing: \(said(b))"); b.save()
        _ = await other.value; await settled(r, b)
        #expect(count(name, "orders") == "3000" && count(name, "order_items") == "3000", "\(count(name, "orders")) orders and \(count(name, "order_items")) items are left of 3000, \(b.unsaved) unsaved, \(said(b))")
    }
    /// The same with a value someone else has written.
    @Test func theirsIsNotWrittenOverBeforeItWasSaid() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end(); Browser.readingTime = 0 }; Browser.readingTime = 0.7
        await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "Mine"); _ = sql(name, "update users set name = 'Theirs' where id = \(id)")
        let other = during(name, "lock table orders in access exclusive mode", 4); await r.pause(0.5)
        b.save(); b.go(to: b.catalog!.find(schema: nil, name: "orders")!)
        #expect(await r.wait { !b.isSaving }); #expect(b.problem == nil && b.remark == nil, "nothing has been said so far: \(said(b))")
        await r.pause(0.9); #expect(b.problem == nil && b.isBusy, "still nothing: \(said(b))"); b.save()
        _ = await other.value; await settled(r, b)
        #expect(person(name, id) == "Theirs", "it is \(person(name, id)), \(b.unsaved) unsaved, \(said(b))")
    }

    /// A new row has to be written differently in the line. What else waits there goes with it as if someone had typed it.
    @Test func aCopyPutRightInTheLineStillAsksAboutTheRest() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); b.deleteRows(0...0)
        await go(r, b, "products"); b.duplicateRow(0); #expect(b.showsChanges && b.sql.contains("delete from orders") && b.sql.contains("insert into products"), "\(b.sql)")
        b.sql = b.sql.replacingOccurrences(of: "insert into products (name", with: "insert into products (id, name").replacingOccurrences(of: "values ('", with: "values (99, '"); let line = b.sql
        b.save(); await settled(r, b)
        #expect(count(name, "orders") == "3000" && count(name, "order_items") == "3000" && count(name, "products") == "60" && b.unsaved == 2 && b.sql.contains("values (99, '") && b.problem?.text == "Deleting this row in orders also deletes 1 row in order_items.", "\(line) → \(count(name, "orders")) orders, \(count(name, "order_items")) items of 3000, \(b.unsaved) unsaved, \(said(b))")
        b.save(); await settled(r, b); #expect(count(name, "orders") == "2999" && count(name, "products") == "61" && sql(name, "select count(*) from products where id = 99") == "1" && b.unsaved == 0, "\(said(b))")
    }
    @Test func aValueOfSomeoneElseIsNotWrittenOverThroughTheLine() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), other = rowID(b, 1)
        change(b, 0, "name", "Mine"); change(b, 1, "name", "Second"); _ = sql(name, "update users set name = 'Theirs' where id = \(id)")
        b.sql = b.sql.replacingOccurrences(of: "Second", with: "Zweite"); let line = b.sql; b.save(); await settled(r, b)
        #expect(person(name, id) == "Theirs" && person(name, other) != "Zweite" && b.unsaved == 2 && b.sql.contains("Zweite") && b.problem?.text == "Someone has changed name meanwhile. It is “Theirs” now.", "\(line) → \(person(name, id)), \(person(name, other)), \(b.unsaved) unsaved, \(said(b))")
    }
    @Test func savingWithTheLineChangedIsAllOrNothing() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id)
        change(b, 0, "name", "Mine"); change(b, 1, "age", "40"); b.sql = b.sql.replacingOccurrences(of: "age = 40", with: "age = 'forty'"); let line = b.sql; b.save(); await settled(r, b)
        #expect(b.problem?.text == "invalid input syntax for type integer: \"forty\"" && b.problem?.hint == "Nothing has been saved." && person(name, id) == old && b.unsaved == 2, "\(line) → \(person(name, id)), \(b.unsaved) unsaved, \(said(b))")
    }
    /// By now, the name alone means a table in another schema.
    @Test func theLineMeansTheTableItWasMadeFor() async {
        let name = own("insert into empty values (1, 'public'); create schema b; create table b.empty (id int primary key, word text); insert into b.empty values (1, 'b')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "empty"); #expect(column(b, "word") == ["public"]); b.deleteRows(0...0); await run(r, b, "set search_path to b, public"); #expect(b.unsaved == 1, "\(said(b))")
        await go(r, b, "products"); b.duplicateRow(0); b.sql = b.sql.replacingOccurrences(of: "insert into products (name", with: "insert into products (id, name").replacingOccurrences(of: "values ('", with: "values (99, '"); let line = b.sql; b.save(); await settled(r, b)
        #expect(count(name, "b.empty") == "1", "\(line) → public has \(count(name, "public.empty")), b has \(count(name, "b.empty")), \(b.unsaved) unsaved, \(said(b))")
    }
    /// Something else is run while the line is about a change to the same row.
    @Test func aStatementAboutTheSameRowLosesNothing() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b)
        _ = sql(name, "update users set plan = 'free' where id = \(id)"); b.reload(); await settled(r, b)
        // It has that already, so there is nothing to do, and that is said.
        change(b, 0, "name", "Mine"); b.sql = "update users set plan = 'free' where id = \(id)"; b.run(); await settled(r, b); #expect(b.remark?.text == "It is like that already." && b.unsaved == 1 && b.sql == "update users set name = 'Mine' where id = \(id)" && b.history.first?.text == "update users set plan = 'free' where id = \(id)", "\(b.sql), \(said(b))")
        b.sql = "update users set plan = 'pro' where id = \(id)"; b.run(); await settled(r, b)
        #expect(person(name, id, "plan") == "pro" && person(name, id) != "Mine" && b.unsaved == 1 && b.sql == "update users set name = 'Mine' where id = \(id)" && b.remark?.text == "1 row changed", "the name is \(person(name, id)), \(b.unsaved) unsaved, \(b.sql), \(said(b))")
    }

    /// What waits is written back in the line to what it was. Then nothing waits any more, and nothing is sent.
    @Test func whatIsWrittenBackDoesntWait() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id), page = b.sql
        change(b, 0, "name", "Mine"); b.sql = "update users set name = '\(old)' where id = \(id)"; #expect(b.unsaved == 1); b.save(); await settled(r, b)
        #expect(b.unsaved == 0 && b.waiting.isEmpty && b.changed.isEmpty && b.remark?.text == "It is like that already." && b.remark?.button == nil && b.problem == nil && b.sql == page && column(b, "name")[0] == old, "\(b.unsaved) unsaved, \(b.sql), \(said(b))")
        // One of two, with Return.
        change(b, 0, "name", "Mine"); change(b, 1, "name", "Too"); let both = b.sql; b.sql = both.replacingOccurrences(of: "'Mine'", with: "'\(old)'"); b.run(); await settled(r, b)
        #expect(b.unsaved == 0 && person(name, id) == old && person(name, rowID(b, 1)) == "Too" && b.remark?.text == "1 row changed", "\(both) → \(b.unsaved) unsaved, \(said(b))")
    }

    /// Someone makes another row of it in the line. What waits isn't what they mean then, and the other one isn't what waits.
    @Test func commandSSavesNothingThatTheLineDoesntSay() async {
        let name = own("insert into empty values (1, 'a'), (2, 'b'), (3, 'c')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "empty"); func left() -> String { sql(name, "select string_agg(id::text, ' ' order by id) from empty") }
        b.deleteRows(at(b, "2")...at(b, "2")); #expect(b.sql == "delete from empty where id = 2"); b.sql = "delete from empty where id = 3"; b.save(); await settled(r, b)
        #expect(left() == "1 2 3" && b.unsaved == 1 && b.sql == "delete from empty where id = 3" && b.problem?.text == "This can’t be saved as it is written here." && b.problem?.hint == "Press Return to run it, or Esc to go back to what waits.", "\(left()) are left, \(said(b))")
        b.takeBackLast(); #expect(b.sql == "delete from empty where id = 2" && b.unsaved == 1 && b.problem == nil); b.sql = "delete from empty where id = 3"; b.run(); await settled(r, b); #expect(left() == "1 2" && b.unsaved == 1 && b.sql == "delete from empty where id = 2", "Return runs what stands there, and the other one goes on waiting: \(left()), \(said(b))")
        // What only reads is in nobody's way.
        b.sql = "select 1 as one"; b.save(); await settled(r, b); #expect(left() == "1" && b.unsaved == 0 && b.sql == "select 1 as one", "\(left()), \(said(b))")
    }

    @Test func puttingBackANewRowSaysWhatOthersHaveAdded() async {
        let name = own("create table team (id int generated by default as identity primary key, name text); create table member (id int primary key, team int references team on delete cascade); insert into team (name) values ('A')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "team"); b.duplicateRow(0); b.save(); await settled(r, b); #expect(b.remark?.button == "Put Back", "\(said(b))")
        _ = sql(name, "insert into member select i, (select max(id) from team) from generate_series(1, 3) i"); b.act(); await settled(r, b)
        #expect(count(name, "member") == "3" && count(name, "team") == "2" && b.problem?.text == "Putting this back also deletes 3 rows in member." && b.remark?.button == "Put Back", "\(count(name, "member")) of 3 members are left, \(count(name, "team")) teams, \(said(b))")
    }

    @Test func aChangeWhoseTriggerDeletesIsSaid() async {
        let name = own("create function clear() returns trigger language plpgsql as $$ begin if new.status = 'cancelled' then delete from order_items where order_id = new.id; end if; return new; end $$; create trigger clear after update on orders for each row execute function clear()")
        let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); change(b, 0, "status", "cancelled"); if column(b, "status")[0] == "cancelled" { change(b, 1, "status", "cancelled") }; b.save(); await settled(r, b)
        #expect(count(name, "order_items") == "3000" && b.problem?.text == "Changing this row also deletes 1 row in order_items." && b.problem?.hint == "Nothing has been saved yet, and there is no way back from this. Save again to go ahead, or press Esc to take it back.", "\(count(name, "order_items")) of 3000 items are left, \(said(b))")
    }
    /// A trigger that only runs at the very end.
    @Test func aDeferredTriggerIsSaid() async {
        let name = own("create function clear() returns trigger language plpgsql as $$ begin delete from plain; return null; end $$; insert into empty values (1, 'a'); create constraint trigger clear after delete on empty deferrable initially deferred for each row execute function clear()")
        let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "empty"); b.deleteRows(0...0); b.save(); await settled(r, b)
        #expect(count(name) == "30" && count(name, "empty") == "1" && b.problem?.text == "Deleting this row also deletes 30 rows in plain.", "\(count(name)) of 30 rows are left, \(said(b))")
    }
    @Test func aKeyChangeThatEmptiesLinksIsSaid() async {
        let name = own("create table team (id int primary key, name text); create table member (id int primary key, team int references team on update set null on delete cascade); insert into team values (1, 'A'); insert into member values (1, 1), (2, 1)")
        let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "team"); change(b, 0, "id", "5"); b.save(); await settled(r, b); func left() -> String { sql(name, "select count(*) from member where team is not null") }
        #expect(left() == "2" && b.problem?.text == "Changing this row also changes 2 rows in member.", "\(left()) of 2 members have a team, \(said(b))"); b.save(); await settled(r, b); #expect(left() == "0" && sql(name, "select id from team") == "5" && b.remark?.text == "1 row changed, and 2 rows in member changed", "\(said(b))")
    }

    /// The row is marked for deletion while something else in it is being saved, and someone has changed a third thing.
    @Test func aRowThatGoesAfterASaveIsStillTheOneOnScreen() async {
        let name = own("create table notes (id int primary key, word text, more text); insert into notes values (1, 'a', 'old'); create function slow() returns trigger language plpgsql as $$ begin perform pg_sleep(0.8); return new; end $$; create trigger slow before update of word on notes for each row execute function slow()")
        let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes"); _ = sql(name, "update notes set more = 'important' where id = 1"); change(b, 0, "word", "b"); b.save(); await r.pause(0.3); #expect(b.isSaving && column(b, "more") == ["old"]); b.deleteRows(0...0); await settled(r, b); let first = said(b), shown = column(b, "more")
        #expect(b.waiting.map(\.kind) == [.gone], "\(b.sql)"); b.save(); await settled(r, b); #expect(count(name, "notes") == "1" && b.problem?.text == "Someone has changed more meanwhile. It is “important” now." && sql(name, "select word from notes") == "b", "\(count(name, "notes")) of 1 row is left. First \(first), and the row showed \(shown). Then \(said(b))")
    }

    /// Two rows whose keys look the same, and are different for the server.
    @Test func keysThatLookTheSameAreTwoRows() async {
        let name = own("create table files (path text primary key, note text); insert into files values ('caf' || chr(233), 'one'), ('cafe' || chr(769), 'two')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "files"); #expect(b.page.rows.count == 2)
        let one = column(b, "note").firstIndex(of: "one")!, two = column(b, "note").firstIndex(of: "two")!; change(b, two, "note", "changed"); let marked = b.changed.keys.map(\.row).sorted(), line = b.sql; b.save(); await settled(r, b)
        #expect(marked == [two], "marked are \(marked), \(line)"); #expect(sql(name, "select string_agg(note, ' ' order by length(path)) from files") == "one changed", "\(sql(name, "select string_agg(note, ' ' order by length(path)) from files")), one is \(one), \(said(b))")
    }
    @Test func bothOfThemAreChanged() async {
        let name = own("create table files (path text primary key, note text); insert into files values ('caf' || chr(233), 'one'), ('cafe' || chr(769), 'two')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "files")
        let one = column(b, "note").firstIndex(of: "one")!, two = column(b, "note").firstIndex(of: "two")!; change(b, one, "note", "A"); change(b, two, "note", "B"); let line = b.sql, n = b.unsaved; b.save(); await settled(r, b); let now = sql(name, "select string_agg(note, ' ' order by length(path)) from files")
        #expect(now == "A B", "it is \(now), \(n) changes waited: \(line), \(said(b))")
    }
    @Test func bothOfThemAreDeleted() async {
        let name = own("create table files (path text primary key, note text); insert into files values ('caf' || chr(233), 'one'), ('cafe' || chr(769), 'two'), ('x', 'three')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "files")
        let one = column(b, "note").firstIndex(of: "one")!; b.deleteRows(one...one); let marked = b.going.sorted().map { column(b, "note")[$0] ?? "" }; #expect(marked == ["one"], "struck through are \(marked)"); b.save(); await settled(r, b); #expect(count(name, "files") == "2")
    }

    /// A row is changed, and goes along with another one that is deleted.
    @Test func aRowThatGoesAlongIsNotCalledGone() async {
        let name = own("create table team (id int primary key, name text); create table member (id int primary key, team int references team on delete cascade, name text); insert into team values (1, 'A'); insert into member values (1, 1, 'x'), (2, 1, 'y')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "team"); b.deleteRows(0...0); await go(r, b, "member"); change(b, at(b, "1"), "name", "Mine"); #expect(b.unsaved == 2); b.save(); await settled(r, b)
        #expect(count(name, "member") == "2"); #expect(b.problem?.text == "Deleting this row in team also deletes 2 rows in member." && b.unsaved == 2, "\(count(name, "member")) members are there, \(b.unsaved) unsaved, \(said(b))")
    }

    /// A conflict nobody has heard of yet, and one more change before that.
    @Test func escDoesWhatTheLateMessageSays() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), other = rowID(b, 1); change(b, 0, "name", "Mine"); _ = sql(name, "update users set name = 'Theirs' where id = \(id)")
        let slow = during(name, "lock table orders in access exclusive mode", 2.5); await r.pause(0.5); b.save(); b.go(to: b.catalog!.find(schema: nil, name: "orders")!); #expect(await r.wait { !b.isSaving }); #expect(b.page.table?.name == "users"); change(b, 1, "note", "another"); _ = await slow.value; await settled(r, b)
        #expect(b.problem?.text.contains("Theirs") == true && b.problem?.hint?.contains("Esc to leave it") == true, "\(said(b))"); let words = said(b); b.takeBackLast(); let left = b.waiting.map(\.sql); b.save(); await settled(r, b)
        #expect(person(name, id) == "Theirs" && person(name, other, "note") == "another", "\(words). After Esc waits: \(left). Saved: \(person(name, id)), \(person(name, other, "note"))")
    }

    @Test func rowsInACircleGoTogether() async {
        let name = own("create table loop (id int primary key, next int references loop); insert into loop values (1, null), (2, 1); update loop set next = 2 where id = 1"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "loop"); b.deleteRows(0...1); b.save(); await settled(r, b)
        #expect(count(name, "loop") == "0", "\(count(name, "loop")) of 2 are left, \(said(b)). In SQL: \(sql(name, "begin; delete from loop where id in (1, 2); select count(*) from loop; rollback"))")
    }

    @Test func aColumnThatIsOnlyIncludedIsNoKey() async {
        let name = own("create table cards (code text not null, word text not null, n int); create unique index cards_code on cards (code) include (word); insert into cards values ('a', 'one', 1), ('b', 'two', 2)"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "cards"); let row = at(b, "a", "code")
        change(b, row, "n", "5"); let line = b.sql; _ = sql(name, "update cards set word = 'theirs' where code = 'a'"); b.save(); await settled(r, b); #expect(b.problem == nil && b.unsaved == 0 && line == "update cards set n = 5 where code = 'a'" && sql(name, "select word || n from cards where code = 'a'") == "theirs5", "\(line) → \(b.unsaved) unsaved, \(said(b)), there it is: \(sql(name, "select * from cards where code = 'a'"))")
    }

    @Test func whatWasSavedIsOnScreen() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "Mine"); b.save(); b.sql = "select nothing"; b.run(); await settled(r, b)
        #expect(person(name, id) == "Mine"); #expect(column(b, "name")[0] == "Mine" && b.unsaved == 0 && b.problem?.text == "column \"nothing\" does not exist", "on screen is \(column(b, "name")[0] ?? "null"), \(b.unsaved) unsaved, \(said(b))")
    }

    @Test func allConflictsAreSaidAtOnce() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); for i in 0..<5 { change(b, i, "name", "Mine \(i)") }; _ = sql(name, "update users set name = name || ' Jr'"); b.save(); await settled(r, b); let ids = (0..<5).map { rowID(b, $0) }
        #expect(b.problem?.text == "Someone has changed 5 of these rows meanwhile. Now " + ids.map { "id \($0) has name “\(person(name, $0))”" }.formatted(.list(type: .and)) + "." && b.problem?.hint == "Nothing has been saved. Save again to write yours over them, or press Esc to leave them." && b.unsaved == 5, "\(said(b))")
        b.save(); await settled(r, b); #expect(b.unsaved == 0 && b.problem == nil && sql(name, "select count(*) from users where name like 'Mine %'") == "5", "\(said(b))")
    }
    @Test func aValueThatWaitsIsShownWhereItBelongs() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); b.sort(by: "id", isDown: false); await settled(r, b); change(b, 0, "name", "Mine"); #expect(rowID(b) == 1)
        await run(r, b, "select a.id, a.name, b.id as friend, b.name as friends_name from users a join users b on b.id = a.id + 1 order by 1 limit 3"); await r.pause(0.5); let shown = b.changed.filter { b.page.columns[$0.key.column].name == "friends_name" }
        #expect(shown.isEmpty, "\(b.page.rows[0]) shows \(shown)")
    }
    @Test func aCopyIsAsTheRowOnScreen() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "products"); change(b, 0, "name", "Changed"); b.duplicateRow(0); let new = b.waiting.first { $0.kind == .new }; #expect(new?.row["name"] == "Changed", "\(new?.sql ?? "")")
    }
    /// The way back is still there when it didn't work the first time.
    @Test func puttingBackCanBeTriedAgain() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id); change(b, 0, "name", "Mine"); b.save(); await settled(r, b); #expect(b.remark?.button == "Put Back")
        let other = during(name, "select id from users where id = \(id) for update", 12); await r.pause(0.5); b.act(); #expect(await r.wait(14) { !b.isBusy }); let words = said(b), button = b.remark?.button; _ = await other.value
        #expect(words.contains("Try again in a moment"), "\(words)"); #expect(button == "Put Back", "there is no way to try it again. It was \(old): \(words), and in the history: \(b.history.map(\.text))")
    }
    @Test func sameNamesInTwoSchemasAreToldApart() async {
        let name = own("insert into empty values (1, 'public'); create schema b; create table b.empty (id int primary key, word text); insert into b.empty values (1, 'b')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        b.go(to: b.catalog!.find(schema: "b", name: "empty")!); await settled(r, b); #expect(column(b, "word") == ["b"]); change(b, 0, "word", "Mine"); await go(r, b, "empty"); #expect(column(b, "word") == ["public"]); let bar = BottomBar.words(b.unsaved, b.places)
        _ = sql(name, "update b.empty set word = 'Theirs'"); b.save(); await settled(r, b); #expect(bar.contains("b.empty") && said(b).contains("b.empty"), "on screen is public.empty, the bar says “\(bar)”, and \(said(b))")
    }
    @Test func aTimeIsPutBackAsItWas() async {
        let name = own(); _ = sql("postgres", "alter database \(name) set timezone = 'Asia/Kolkata'; "); _ = sql("postgres", "alter database \(name) set datestyle = 'SQL, DMY'")
        let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = sql(name, "select extract(epoch from last_seen) from users where id = \(id)"), shown = column(b, "last_seen")[0]; change(b, 0, "last_seen", "01/01/2026 10:00:00"); b.save(); await settled(r, b); let first = said(b); b.act(); await settled(r, b)
        #expect(sql(name, "select extract(epoch from last_seen) from users where id = \(id)") == old, "it was \(shown ?? "") and is \(column(b, "last_seen")[0] ?? ""), \(first), then \(said(b))")
    }
    @Test func aChangeSavedWhileTheKeyChangesIsSaved() async {
        let name = own("create table notes (id int primary key, word text); insert into notes values (1, 'a'); create function slow() returns trigger language plpgsql as $$ begin perform pg_sleep(0.5); return new; end $$; create trigger slow before update on notes for each row execute function slow()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "notes"); change(b, 0, "id", "7"); b.save(); await r.pause(0.2); change(b, 0, "word", "b"); b.save(); await settled(r, b); #expect(sql(name, "select id || word from notes") == "7b" && b.unsaved == 0 && b.problem == nil, "\(sql(name, "select id || word from notes")), \(b.unsaved) unsaved, \(said(b))")
    }
    /// A row goes to another part of its table. That is no deletion.
    @Test func aRowThatMovesToAnotherPartIsNotCalledDeleted() async {
        let name = own("create table logs (id int, at date, word text, primary key (id, at)) partition by range (at); create table logs_a partition of logs for values from ('2025-01-01') to ('2026-01-01'); create table logs_b partition of logs for values from ('2026-01-01') to ('2027-01-01'); insert into logs values (1, '2025-05-05', 'x'), (2, '2025-06-06', 'y')")
        let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "logs"); change(b, at(b, "1"), "at", "2026-05-05"); b.deleteRows(at(b, "2")...at(b, "2")); b.save(); await settled(r, b); #expect(b.problem == nil && count(name, "logs") == "1", "\(count(name, "logs")), \(said(b))")
    }

    /// The question is there for a moment, and the next click wipes it away.
    @Test func aQuestionThatWasWipedAwayIsNoConsent() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end(); Browser.readingTime = 0 }; Browser.readingTime = 0.7
        await go(r, b, "orders"); b.deleteRows(0...0); b.save(); #expect(await r.wait { b.problem != nil }); await r.pause(0.03); await go(r, b, "users"); #expect(b.problem == nil, "it was there for 30 ms: \(said(b))"); await r.pause(0.8); b.save(); await settled(r, b)
        #expect(count(name, "orders") == "3000" && count(name, "order_items") == "3000", "\(count(name, "orders")) orders and \(count(name, "order_items")) items are left of 3000, \(said(b))")
    }
    @Test func theSameWithReturn() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); b.deleteRows(0...0)
        await go(r, b, "products"); b.duplicateRow(0); b.sql = b.sql.replacingOccurrences(of: "insert into products (name", with: "insert into products (id, name").replacingOccurrences(of: "values ('", with: "values (99, '"); b.run(); await settled(r, b)
        #expect(count(name, "orders") == "3000" && count(name, "order_items") == "3000" && count(name, "products") == "60" && b.unsaved == 2 && b.problem?.text == "Deleting this row in orders also deletes 1 row in order_items.", "\(count(name, "orders")) orders, \(count(name, "order_items")) items of 3000, \(b.unsaved) unsaved, \(said(b))")
    }

    private func through(_ bad: BadNetwork, _ name: String) async -> (Rig, Browser) {
        let r = Rig(); Browser.readingTime = 0; #expect(await r.wait { FileManager.default.fileExists(atPath: bad.folder + "/.s.PGSQL.5432") })
        r.home.write("config/databases.conf", "[dev]\nhost = \(bad.folder)\nuser = me\ndatabase = \(name)\n"); r.model.databases.refresh(); let b = r.model.databases.browse("dev"); #expect(await r.wait { b.phase == .open }, "\(b.phase)"); return (r, b)
    }
    /// The network hangs right when it is saved, and someone takes all of it back.
    @Test func takenBackWhileTheAnswerIsMissing() async {
        let name = own(), bad = BadNetwork(), (r, b) = await through(bad, name); defer { r.end(); bad.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id); change(b, 0, "name", "Mine")
        bad.rule("\"is\": \"commit\", \"mode\": \"hang\", \"cancels\": true"); b.save(); #expect(await r.wait { person(name, id) == "Mine" }, "\(bad.steps)"); #expect(b.isSaving); b.takeBack(); let start = Date(); #expect(await r.wait(50) { !b.isBusy })
        #expect(b.problem?.text == "The connection broke off just when this was being saved. Look whether it was." && b.unsaved == 0, "after \(Int(Date().timeIntervalSince(start))) s: it was \(old), in the database it is \(person(name, id)), on screen \(column(b, "name")[0] ?? ""), \(b.unsaved) unsaved, \(said(b))")
    }
    /// The network is gone without a word, also for what is meant to stop it.
    @Test func stopEndsItSoonAlsoWithoutANetwork() async {
        let name = own(), bad = BadNetwork(), (r, b) = await through(bad, name); defer { r.end(); bad.end() }; await go(r, b, "users"); change(b, 0, "name", "Mine")
        bad.rule("\"match\": \"lock_timeout\", \"mode\": \"hang\""); b.save(); await r.pause(0.5); #expect(b.isSaving); b.takeBackLast(); let start = Date(); #expect(await r.wait(50) { !b.isBusy }); let seconds = Date().timeIntervalSince(start)
        #expect(seconds < 8, "it took \(Int(seconds)) s until Esc had stopped it, \(said(b))")
    }
    /// The connection breaks at every step there is, before it arrives there or before the answer arrives here.
    @Test func wheneverTheConnectionBreaks() async {
        let name = own("create table team (id int primary key, name text unique, n int); insert into team values (1, 'A', 1), (2, 'B', 2), (3, 'C', 3)"), bad = BadNetwork(), (r, b) = await through(bad, name); defer { r.end(); bad.end() }
        func state() -> String { sql(name, "select string_agg(id || name || coalesce(n, 0), ' ' order by id) from team") }
        var said: [String] = [], wrong: [String] = []
        for mode in ["before", "after"] {
            for step in 1...16 {
                _ = sql(name, "delete from team; insert into team values (1, 'A', 1), (2, 'B', 2), (3, 'C', 3)"); b.takeBack(); await go(r, b, "team"); b.reload(); await settled(r, b); guard b.page.rows.count == 3 else { wrong.append("\(mode) \(step): it isn't there, \(self.said(b))"); continue }
                change(b, at(b, "1"), "n", "10"); b.deleteRows(at(b, "2")...at(b, "2")); change(b, at(b, "3"), "name", "B"); let before = b.unsaved
                bad.rule("\"step\": \(step), \"mode\": \"\(mode)\""); b.save(); #expect(await r.wait(20) { !b.isBusy }); let now = state(), hit = bad.steps.count >= step, words = self.said(b)
                said.append("\(mode) \(step)\(hit ? "" : " (not reached)"): \(now), \(b.unsaved) unsaved, \(words)")
                let isOld = now == "1A1 2B2 3C3", isNew = now == "1A10 3B3", knows = b.problem?.text.contains("just when this was being saved") == true
                if !isOld, !isNew { wrong.append("half of it: " + said.last!) }
                if isNew, !(b.unsaved == 0 && b.remark?.text.contains("changed") == true || b.unsaved == before && knows) { wrong.append("it was saved: " + said.last!) }
                if isOld, b.unsaved != before || b.problem == nil { wrong.append("it wasn't saved: " + said.last!) }
                if !hit { break }
            }
        }
        #expect(await r.wait { sql(name, "select count(*) from pg_stat_activity where datname = '\(name)' and state like 'idle in transaction%'") == "0" }, "a transaction is left open")
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
    }

    // MARK: The question before connecting anew

    /// A new password is no reason to lose anything, and the question has no "Save" in it when nothing is saved.
    @Test func whatWaitsOutlastsANewPassword() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; let d = r.model.databases; var asked: [String] = []; r.model.ask = { title, _, _, _, then in asked.append(title); then(true) }
        func form(_ change: (inout DatabaseForm) -> Void) -> Bool { d.change(d["dev"]!); change(&d.form!); return d.save() }
        func number() async -> String { await run(r, b, "select pg_backend_pid()"); return b.page.rows.first?.first.flatMap(\.self) ?? "" }
        let before = await number(); await go(r, b, "users"); let id = rowID(b), old = person(name, id); change(b, 0, "name", "Mine"); b.sql = "select half"
        #expect(form { $0.password = "secret" } && asked.isEmpty && d.shown === b && b.unsaved == 1 && d.form == nil && r.model.panel == nil && d["dev"]?.password == "secret", "\(asked)"); await settled(r, b)
        #expect(b.sql == "select half" && b.changed == [place(b, 0, "name"): "Mine"] && b.problem == nil && !b.isOutdated, "\(said(b))"); let after = await number(); #expect(!before.isEmpty && !after.isEmpty && before != after, "it has signed in anew"); await go(r, b, "users")
        // Whoever can't get in with that hears it at once, not only when it's time to save.
        #expect(form { $0.settings["channel_binding"] = "require" } && asked.isEmpty && d.shown === b); await settled(r, b); #expect(b.problem?.text.contains("channel binding") == true && b.unsaved == 1 && b.page.rows.count > 1, "\(said(b))"); #expect(form { $0.settings = [:] } && asked.isEmpty && d.shown === b); await settled(r, b); #expect(b.problem == nil && b.unsaved == 1, "\(said(b))")
        // Read-only holds at once, and nothing is lost with that either.
        #expect(form { $0.isCareful = true; $0.isDecided = true } && asked.isEmpty && d.shown === b && b.unsaved == 1); await settled(r, b); b.save(); await settled(r, b); #expect(b.problem?.hint == "Nothing has been saved." && person(name, id) == old && b.unsaved == 1, "\(said(b))")
        #expect(form { $0.isCareful = false; $0.isDecided = true } && asked.isEmpty && d.shown === b && b.unsaved == 1); await settled(r, b); b.save(); await settled(r, b); #expect(person(name, id) == "Mine" && b.unsaved == 0 && b.problem == nil, "\(said(b))")
        // What can't be said differently goes on as it is.
        await run(r, b, "begin"); await run(r, b, "update users set name = 'Kept' where id = \(id)"); #expect(form { $0.password = "another" } && asked.isEmpty && d.shown === b && b.isInTransaction); await settled(r, b); #expect(b.isInTransaction && b.problem == nil); b.endTransaction(keep: true); await settled(r, b); #expect(person(name, id) == "Kept", "\(said(b))")
        // Without anything that waits it is opened anew, as always.
        d.refresh(); #expect(await r.wait { d.shown !== b && d.shown?.phase == .open }, "nothing waits any more")
    }
    /// Also what waits in another database on the same server.
    @Test func theOthersOnThatServerStayToo() async {
        let one = own(), two = own(), (r, b) = await open("dev", ["dev": one]); defer { r.end() }; let d = r.model.databases; var asked: [String] = []; r.model.ask = { title, text, yes, _, then in asked.append("\(title) \(text) [\(yes ?? "")]"); then(false) }
        await go(r, b, "users"); d.browse("dev/" + two); #expect(await r.wait { d.shown !== b && d.shown?.phase == .open && d.shown?.isBusy == false }); let c = d.shown!; await go(r, c, "users"); change(c, 0, "name", "Two"); d.change(d["dev"]!); d.form?.password = "secret"; #expect(d.save() && asked.isEmpty && d.shown === c && c.unsaved == 1 && d.browser("dev") == nil, "\(asked)"); await settled(r, c)
        c.save(); await settled(r, c); #expect(c.unsaved == 0 && c.problem == nil && person(two, rowID(c)) == "Two", "\(said(c))"); change(c, 0, "name", "Three"); d.change(d["dev"]!); d.form?.user = "someone"; #expect(!d.save() && asked == ["Connect to “dev” anew? 1 change on “dev/\(two)” isn’t saved and will be lost. [Connect Anew]"] && c.unsaved == 1, "\(asked)")
    }
    @Test func readingTheTablesAgainLeavesTheRowsAsTheyAre() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await run(r, b, "select id, name from users where id < 4 order by id"); #expect(await r.wait { b.canChange(row: 0, column: 1) }); change(b, 1, "name", "Mine"); b.learnAgain(); await settled(r, b)
        #expect(b.canChange(row: 0, column: 1) && b.changed == [place(b, 1, "name"): "Mine"] && b.problem == nil, "\(b.changed), \(said(b))"); b.save(); await settled(r, b); #expect(person(name, 2) == "Mine", "\(said(b))")
    }
    @Test func connectingElsewhereSaysWhatIsLost() async {
        let name = own(), other = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), d = r.model.databases; change(b, 0, "name", "Mine"); var asked: [String] = [], answer = false
        r.model.ask = { title, text, yes, _, then in asked.append("\(title) \(text) [\(yes ?? "")]"); then(answer) }; let words = "Connect to “dev” anew? 1 change on “dev” isn’t saved and will be lost. [Connect Anew]"
        d.change(d["dev"]!); d.form?.name = "development"; #expect(!d.save() && asked == [words] && d.shown === b, "\(asked)"); d.cancel(); asked = []
        d.change(d["dev"]!); d.form?.database = other; #expect(!d.save() && asked == [words] && d.shown === b && b.unsaved == 1 && d.form?.database == other && d["dev"]?.database == name, "\(asked)"); answer = true; d.save()
        #expect(await r.wait { d.shown !== b && d.shown?.phase == .open }); #expect(d.shown?.unsaved == 0 && d.shown?.databaseName == other && person(name, id) != "Mine" && person(other, id) != "Mine")
    }

    // MARK: The line

    @Test func aStepBackInTheLineIsAboutWhatStandsThere() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); await r.pause(0.2); let v = r.main.browserView; v.show(b); await r.pause(0.1); r.window.makeFirstResponder(v.field.text); let t = v.field.text
        t.setSelectedRange(NSRange(location: 0, length: (t.string as NSString).length)); t.insertText("delete from plain where a = 1", replacementRange: t.selectedRange()); await r.pause(0.05); t.insertText("5", replacementRange: NSRange(location: 29, length: 0)); #expect(b.sql == "delete from plain where a = 15", "\(b.sql)"); await r.pause(0.05)
        b.sql = "delete from plain where a = 27"; await r.pause(0.1); #expect(t.string == b.sql); t.undoManager?.undo(); await r.pause(0.05); #expect(b.sql == "delete from plain where a = 27", "after ⌘Z it is: \(b.sql)")
    }
    @Test func nothingIsCutOffBeforeTheServerSeesIt() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; var asked = 0; r.model.ask = { _, _, _, _, then in asked += 1; then(false) }
        await run(r, b, "delete from plain\u{0} where a = 1"); #expect(count(name) == "30" && asked == 0 && b.problem?.text == "There’s an invisible character in this that would cut it off there, so it wasn’t sent.", "\(count(name)) of 30 rows are left, asked \(asked) times, \(said(b))")
    }

    // MARK: A cell that is opened while the rows are read again

    @Test func myOwnSaveIsNoConflict() async {
        let name = own("create function slow() returns trigger language plpgsql as $$ begin perform pg_sleep(0.5); return new; end $$; create trigger slow before update on users for each row execute function slow()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); await r.pause(0.2); let v = r.main.browserView; v.show(b); let id = rowID(b)
        change(b, 0, "name", "Jhon"); v.saveChanges(); await r.pause(0.1); b.page.cursor = place(b, 0, "name"); v.grid.edit(); #expect(v.grid.editor != nil); v.grid.editor?.text = "John"; await settled(r, b); #expect(person(name, id) == "Jhon" && b.unsaved == 0); v.saveChanges(); await settled(r, b)
        #expect(person(name, id) == "John", "it is \(person(name, id)), \(b.unsaved) unsaved, \(said(b))")
    }

    @Test func puttingBackWorksWhenATriggerFinishesTheRow() async {
        let name = own("create table notes (id int primary key, word text); insert into notes values (1, 'a'); create function upper_it() returns trigger language plpgsql as $$ begin if new.word <> upper(new.word) then update notes set word = upper(new.word) where id = new.id; end if; return null; end $$; create trigger upper_it after update on notes for each row execute function upper_it()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "notes"); change(b, 0, "word", "b"); b.save(); await settled(r, b); #expect(b.remark?.button == "Put Back" && column(b, "word") == ["B"], "\(said(b))"); b.act(); await settled(r, b); #expect(b.problem == nil, "\(sql(name, "select word from notes")), \(said(b))")
    }
    @Test func withoutCountsNothingGoesUnseen() async {
        let name = own(); _ = sql("postgres", "alter database \(name) set track_counts = off"); let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); b.deleteRows(0...0); b.save(); await settled(r, b)
        #expect(count(name, "order_items") == "3000" && b.problem?.text == "Deleting this row also deletes 1 row in order_items.", "whoever may switch it on does: \(count(name, "order_items")) of 3000 items are left, \(said(b))")
        // Anyone else is told that nobody knows.
        let someone = "someone_\(name)"; _ = sql(name, "create role \(someone) login; grant all on all tables in schema public to \(someone)"); r.home.write("config/databases.conf", "[dev]\nhost = \(LivePostgres.folder)\nuser = me\ndatabase = \(name)\n\n[theirs]\nhost = \(LivePostgres.folder)\nuser = \(someone)\ndatabase = \(name)\n"); r.model.databases.refresh(); let c = r.model.databases.browse("theirs"); #expect(await r.wait { c.phase == .open }, "\(c.phase)")
        await go(r, c, "orders"); c.deleteRows(0...0); c.save(); await settled(r, c); #expect(count(name, "orders") == "3000" && c.problem?.text == "Nobody can say whether deleting this row takes other rows along: the database doesn’t keep count." && c.problem?.hint == "Nothing has been saved yet, and there is no way back from this. Save again to go ahead, or press Esc to keep it.", "\(said(c))"); c.save(); await settled(r, c); #expect(count(name, "orders") == "2999" && c.problem == nil && c.remark?.text == "1 row deleted", "\(said(c))")
        // A change that nobody can follow is no reason to ask.
        change(c, 0, "status", "new"); c.save(); await settled(r, c); #expect(c.problem == nil && c.unsaved == 0, "\(said(c))")
    }
    @Test func showThemShowsThem() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); b.sort(by: "id", isDown: true); await settled(r, b); for i in 0..<31 { change(b, i, "status", "x\(i)") }; await go(r, b, "users"); #expect(b.hidden.count == 31)
        b.showHidden(); await settled(r, b); b.goBack(); await settled(r, b); await go(r, b, "orders"); let usual = b.hidden.count; b.showHidden(); await settled(r, b); #expect(b.hidden.isEmpty && b.page.rows.count == 31 && b.changed.count == 31, "of 31, \(b.hidden.count) are still not on screen after Show Them, \(usual) before, \(b.page.sql)")
    }
    @Test func aRowWithANumberOfItsOwnCanBeCopied() async {
        let name = own("create table notes (id uuid primary key default gen_random_uuid(), n bigint generated always as identity, word text, twice text generated always as (word || word) stored); insert into notes (word) values ('a'); create table pairs (a int, b int generated always as identity, word text, primary key (a, b)); insert into pairs (a, word) values (1, 'x')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "notes"); b.duplicateRow(0); b.save(); await settled(r, b); #expect(count(name, "notes") == "2", "\(said(b))"); b.act(); await settled(r, b); #expect(count(name, "notes") == "1", "\(said(b))")
        await go(r, b, "pairs"); b.duplicateRow(0); let line = b.sql; b.save(); await settled(r, b); #expect(count(name, "pairs") == "2", "\(line), \(said(b))")
    }

    /// The form for an entry lies over the rows, and has "Save and Open" in it.
    @Test func commandSInTheFormIsNotAboutTheRows() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); await r.pause(0.2); r.main.browserView.show(b); let id = rowID(b), old = person(name, id); change(b, 0, "name", "Mine")
        let app = AppDelegate(); app.use(r.model, r.main); let menu = Menus.make(app), d = r.model.databases; d.change(d["dev"]!); #expect(r.model.panel == .database && d.form != nil)
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: r.window.windowNumber, context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1)!
        let isTaken = menu.performKeyEquivalent(with: key); await settled(r, b)
        #expect(person(name, id) == old, "⌘S was \(isTaken ? "taken" : "not taken") by the menu while the form is open (\(r.model.panel == .database)), and the name is \(person(name, id)) now, \(said(b))")
    }
    /// Something is written differently in the line, and then one more cell is changed.
    @Test func whatIsWrittenInTheLineOutlastsTheNextChange() async {
        let name = own("create table cards (id int generated by default as identity primary key, word text); insert into cards (word) values ('a'), ('b')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "cards"); let one = at(b, "1")
        b.duplicateRow(one); b.sql = b.sql.replacingOccurrences(of: "'a'", with: "'corrected'"); let line = b.sql; change(b, at(b, "2"), "word", "c"); let after = b.sql; b.save(); await settled(r, b)
        #expect(sql(name, "select string_agg(word, ' ' order by id) from cards") == "a c corrected", "in the line was: \(line). Then \(after). Saved: \(sql(name, "select string_agg(word, ' ' order by id) from cards")), \(said(b)), in the history: \(b.history.map(\.text))")
    }
    /// A mistake in what was written differently. After it is put right, what was done already is done again.
    @Test func aMistakeInTheLineAddsNothingTwice() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "orders"); b.duplicateRow(0); await go(r, b, "users"); change(b, 0, "age", "40"); b.sql = b.sql.replacingOccurrences(of: "age = 40", with: "age = 'forty'"); b.save(); await settled(r, b); let first = said(b), then = b.sql
        b.sql = b.sql.replacingOccurrences(of: "'forty'", with: "41"); b.save(); await settled(r, b); #expect(count(name, "orders") == "3001", "\(count(name, "orders")) orders, one was to be added to 3000. First \(first), and in the line was still: \(then). Then \(said(b))")
    }
    @Test func aSignThatEndsTheTextIsNotWhatTheLineMeans() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; var asked = 0; r.model.ask = { _, _, _, _, then in asked += 1; then(false) }; await r.pause(0.2); let v = r.main.browserView; v.show(b); r.window.makeFirstResponder(v.field.text)
        v.field.text.insertText("delete from plain\u{0} where a = 1", replacementRange: v.field.text.selectedRange()); await r.pause(0.1); r.key("\r", 36); await settled(r, b); #expect(count(name) == "30" || count(name) == "29" && !b.history.contains { $0.text.utf8.contains(0) }, "\(count(name)) of 30 rows are left, asked \(asked) times, the line has \(b.sql.debugDescription), \(said(b))")
    }
    @Test func aVeryLongValueDoesntStopTheApp() async {
        let name = own("create table long (id int primary key, word text, doc jsonb); insert into long select 1, string_agg(md5(i::text), ' '), jsonb_agg(jsonb_build_object('n', i, 'w', md5(i::text))) from generate_series(1, 60000) i"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "long"); await r.pause(0.2); let v = r.main.browserView; v.show(b); r.window.contentView?.layoutSubtreeIfNeeded(); await r.pause(0.2); let old = column(b, "word")[0]!, clock = ContinuousClock(); var times: [String] = []
        func time(_ what: String, _ body: () -> Void) async { let t = clock.now; body(); r.window.contentView?.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(1)); let d = clock.now - t; times.append("\(what) \(Double(Int(Double(d.components.attoseconds) / 1e16 + Double(d.components.seconds) * 100)) / 100) s") }
        await time("change \(old.utf8.count / 1000) kB") { b.change(row: 0, column: 1, to: old + " more") }; await time("change something else") { b.change(row: 0, column: 1, to: old + " again") }; await time("take back") { b.takeBackLast() }; await time("another page") { b.go(to: b.catalog!.find(schema: nil, name: "users")!) }; await settled(r, b); await time("save") { b.save() }; await settled(r, b)
        #expect(sql(name, "select word = (select string_agg(md5(i::text), ' ') from generate_series(1, 60000) i) || ' more' from long") == "t", "\(said(b))"); #expect(times.allSatisfy { Double($0.split(separator: " ").dropLast().last!)! < 1 }, "\(times)")
    }

    // MARK: Two people at the same rows, at random

    struct Luck: RandomNumberGenerator { var state: UInt64; init(_ seed: Int) { state = UInt64(seed) &* 0x9E3779B97F4A7C15 &+ 0x1234567 }; mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state } }
    private static let logged = """
    create table notes (id int primary key, a text, b text, c text); insert into notes select i, 'a' || i, 'b' || i, 'c' || i from generate_series(1, 6) i;
    create table kid (id int primary key, note int references notes on delete cascade, w text); insert into kid select i, 1 + i % 6, 'w' || i from generate_series(1, 9) i;
    create table log (n bigint generated always as identity primary key, who text, op text, what text, id int, old jsonb, new jsonb);
    create function keep_log() returns trigger language plpgsql as $$ begin insert into log (who, op, what, id, old, new) values (current_setting('application_name'), tg_op, tg_table_name, coalesce(new.id, old.id), to_jsonb(old), to_jsonb(new)); return null; end $$;
    create trigger keep_log after insert or update or delete on notes for each row execute function keep_log(); create trigger keep_log after insert or update or delete on kid for each row execute function keep_log();
    create function slow() returns trigger language plpgsql as $$ begin if current_setting('application_name') = 'Linger' then perform pg_sleep(0.04); end if; return coalesce(new, old); end $$;
    create trigger slow before update or delete on notes for each row execute function slow();
    """
    /// `isCalm`: whoever works there waits for the answer to each save before doing anything else, so what is known to go wrong in a hurry doesn't count.
    private func play(_ seed: Int, isCalm: Bool, steps: Int = 60) async -> [String] {
        var luck = Luck(seed); let name = own(Self.logged), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes")
        var trace: [String] = [], wrong: [String] = [], n = 0, agreed: [String: Set<String?>] = [:], told = "", row: [Int: [String: Set<String?>]] = [:], lastLog = 0
        func value(_ r: Int, _ c: String) -> String? { b.page.rows[r][place(b, r, c).column] }
        // A yes is about what the question said. When that was only which columns others change in rows that are to go, or that they keep changing, it is about whatever is in them, in all of these rows.
        var known: Set<String> = []
        func answer() { if let p = b.problem, let q = p.question, !q.isBack, p.text.contains("keeps changing") || !(p.text.contains("“") || p.text.contains("null")) { let columns = Set(q.news.filter { $0.change.kind == .gone }.flatMap(\.now.keys)); for c in q.about where c.kind == .gone { for n in columns { known.insert("\((c.row["id"] ?? nil) ?? "") \(n)") } } } }
        func hear() { if let p = b.problem { told += " " + p.text }; if let m = b.remark { told += " " + m.text } }
        func look() {
            // What has Linger done since?
            let new = sql(name, "select coalesce(json_agg(json_build_object('n', n, 'op', op, 'what', what, 'id', id, 'old', old, 'new', new) order by n), '[]') from log where who = 'Linger' and n > \(lastLog)")
            for e in (try? JSONSerialization.jsonObject(with: Data(new.utf8)) as? [[String: Any]]) ?? [] {
                lastLog = max(lastLog, e["n"] as! Int); let id = e["id"] as! Int, old = e["old"] as? [String: Any] ?? [:], now = e["new"] as? [String: Any] ?? [:], what = e["what"] as! String
                if e["op"] as! String == "UPDATE", what == "notes" { for c in ["a", "b", "c"] { let o = old[c] as? String, w = now[c] as? String; if o != w, o?.hasPrefix("M") != true, !(agreed["\(id) \(c)"] ?? []).contains(o), !(o.map { told.contains("“\($0)”") } ?? told.contains("null")) { wrong.append("\(id).\(c) was \(o ?? "null") and nobody had seen that. It is \(w ?? "null") now. Seen: \(agreed["\(id) \(c)"] ?? [])") } } }
                if e["op"] as! String == "DELETE", what == "notes" { for c in ["a", "b", "c"] { let o = old[c] as? String; if !known.contains("\(id) \(c)"), !(row[id]?[c] ?? []).contains(o), !(o.map { told.contains("“\($0)”") } ?? told.contains("null")) { wrong.append("\(id) is deleted, and its \(c) was \(o ?? "null"), which nobody had seen: \(row[id]?[c] ?? [])") } } }
                if e["op"] as! String == "DELETE", what == "kid", !told.contains("kid"), row[-id] == nil { wrong.append("kid \(id) is deleted, and nobody had heard of that") }
            }
        }
        for step in 0..<steps where wrong.isEmpty {
            let isNotes = b.page.table?.name == "notes" && !b.page.rows.isEmpty; var what = ""
            switch Int.random(in: 0..<100, using: &luck) {
            case 0..<26 where isNotes:
                let i = Int.random(in: 0..<b.page.rows.count, using: &luck), c = ["a", "b", "c"].randomElement(using: &luck)!, id = value(i, "id")!; n += 1; what = "I change \(id).\(c) from \(value(i, c) ?? "null") to M\(n)"
                if !b.going.contains(i) { agreed["\(id) \(c)", default: []].insert(value(i, c)) }; change(b, i, c, "M\(n)")
            case 26..<34 where isNotes:
                let i = Int.random(in: 0..<b.page.rows.count, using: &luck), id = value(i, "id")!; what = "I delete \(id)"; for c in ["a", "b", "c"] { if !b.going.contains(i) { known.remove("\(id) \(c)") }; row[Int(id)!, default: [:]][c, default: []].insert(value(i, c)) }; b.deleteRows(i...i)
            case 34..<37 where isNotes: let i = Int.random(in: 0..<b.page.rows.count, using: &luck); what = "I keep \(value(i, "id")!)"; b.keepRows(b.lines(i...i))
            case 37..<44: what = "Esc"; b.takeBackLast()
            case 44..<45: what = "Take All Back"; b.takeBack()
            case 45..<63: what = "⌘S"; answer(); b.save(); if isCalm { #expect(await r.wait(20) { !b.isBusy }) }
            case 63..<66: what = "Reload"; b.reload(); if isCalm { await settled(r, b) }
            case 66..<70: what = "Another page"; let t = isNotes ? "kid" : "notes"; b.go(to: b.catalog!.find(schema: nil, name: t)!); await settled(r, b)
            case 70..<73: if b.remark?.button == "Put Back" { what = "Put Back"; for (k, _) in agreed { agreed[k]!.formUnion((0...n).map { "M\($0)" }) }; b.act(); if isCalm { #expect(await r.wait(20) { !b.isBusy }) } }
            case 73..<90: n += 1; let id = Int.random(in: 1...6, using: &luck), c = ["a", "b", "c"].randomElement(using: &luck)!; what = "They change \(id).\(c) to T\(n)"; _ = sql(name, "update notes set \(c) = 'T\(n)' where id = \(id)")
            case 90..<93: let id = Int.random(in: 1...6, using: &luck); what = "They delete \(id)"; _ = sql(name, "delete from notes where id = \(id)")
            case 93..<96: n += 1; let id = Int.random(in: 1...6, using: &luck); what = "They add \(id)"; _ = sql(name, "insert into notes values (\(id), 'T\(n)', 'T\(n)', 'T\(n)') on conflict do nothing; insert into kid values (\(100 + n), \(id), 'x') on conflict do nothing")
            default: what = "wait"; await settled(r, b)
            }
            if what.isEmpty { continue }
            await r.pause(Double.random(in: 0...0.05, using: &luck)); hear(); trace.append("\(step). \(what)  [\(b.unsaved) unsaved, \(said(b))]"); look()
        }
        #expect(await r.wait(20) { !b.isBusy }); hear(); look(); let kept = b.waiting.count
        if wrong.isEmpty, isCalm { var m = 0; while b.unsaved > 0, m < 40 { answer(); b.save(); #expect(await r.wait(20) { !b.isBusy }); hear(); look(); trace.append("end. ⌘S [\(b.unsaved) unsaved, \(said(b))]"); m += 1 }; if b.unsaved > 0 { wrong.append("after \(m) times ⌘S, \(b.unsaved) of \(kept) changes still can't be saved") } }
        if b.unsaved == 0, wrong.isEmpty, isCalm { if b.page.table?.name != "notes" { await go(r, b, "notes") }; b.reload(); await settled(r, b); let here = b.page.rows.map { $0.map { $0 ?? "" }.joined(separator: "|") }.sorted().joined(separator: " "), there = sql(name, "select string_agg(id || '|' || a || '|' || b || '|' || c, ' ' order by id) from notes"); if here != there { wrong.append("on screen \(here), there \(there)") } }
        return wrong.isEmpty ? [] : wrong + trace
    }
    @Test(arguments: [5, 20]) func nothingGoesUnseen(seed: Int) async { let wrong = await play(seed, isCalm: true); #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))") }
    @Test(arguments: [128, 145]) func nothingGoesUnseenInAHurry(seed: Int) async { let wrong = await play(seed, isCalm: false); #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))") }

    /// As many as someone has time for: `LINGER_SEEDS=300`, and others than usual with `LINGER_FROM=5000`.
    static func seeds(_ first: Int) -> Range<Int> { func n(_ name: String) -> Int? { ProcessInfo.processInfo.environment[name].flatMap(Int.init) }; let from = n("LINGER_FROM") ?? first; return from..<from + (n("LINGER_SEEDS") ?? 0) }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGER_SEEDS"] != nil)) func nothingEverGoesUnseen() async {
        for seed in Self.seeds(1000) { let wrong = await play(seed, isCalm: seed % 2 == 0); #expect(wrong.isEmpty, "seed \(seed): \(wrong.joined(separator: "\n"))") }
    }

    /// Someone has heard of one change to a row that is to go. Whatever happens to the row after that is news again.
    @Test func everyLaterChangeToARowThatGoesIsNoticed() async {
        let name = own("create table notes (id int primary key, word text, text text); insert into notes values (1, 'a', 'b'), (2, 'c', 'd')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes"); b.deleteRows(at(b, "1")...at(b, "1"))
        _ = sql(name, "update notes set word = 'x' where id = 1"); b.save(); await settled(r, b); let first = said(b); #expect(b.problem?.code == Postgres.Problem.changed, "\(first)")
        _ = sql(name, "update notes set text = 'very important' where id = 1"); b.save(); await settled(r, b)
        #expect(sql(name, "select text from notes where id = 1") == "very important", "the row is \(sql(name, "select count(*) from notes where id = 1") == "0" ? "gone" : "there"). First \(first). Then \(said(b))")
    }
    /// The same, when quite something else was done in between, and the rows were read again.
    @Test func alsoMuchLater() async {
        let name = own("create table notes (id int primary key, word text, text text); insert into notes values (1, 'a', 'b'), (2, 'c', 'd')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes"); b.deleteRows(at(b, "1")...at(b, "1"))
        _ = sql(name, "update notes set word = 'x' where id = 1"); b.save(); await settled(r, b); #expect(b.problem?.code == Postgres.Problem.changed)
        await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "Mine"); #expect(b.problem == nil); _ = sql(name, "update notes set word = 'y', text = 'very important' where id = 1"); b.save(); await settled(r, b)
        #expect(sql(name, "select text from notes where id = 1") == "very important", "the row is \(sql(name, "select count(*) from notes where id = 1") == "0" ? "gone" : "there"), \(person(name, id)), \(said(b))")
    }
    /// In each of these rows, a program says every few seconds that it is still there. `others`: what else someone does in between.
    private func busy(_ others: (String, Browser, Rig) async -> Void) async {
        let name = own("create table session (id int primary key, note text, last_seen timestamptz); insert into session select i, 'n' || i, now() from generate_series(1, 120) i"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "session"); #expect(b.page.rows.count == 120); b.deleteRows(0...119)
        _ = sql(name, "update session set last_seen = clock_timestamp() where id < 9"); b.save(); await settled(r, b)
        #expect(count(name, "session") == "120" && b.problem?.text == "Someone has changed last_seen in 8 of these rows meanwhile." && b.problem?.hint == "Nothing has been saved. Save again to delete all 120, whatever last_seen is by then, or press Esc to keep those 8.", "\(said(b))"); await others(name, b, r)
    }
    /// Having heard of that once is enough, for all of these rows and for what happens in them from then on.
    @Test func manyRowsOfABusyTableCanBeDeleted() async {
        await busy { name, b, r in _ = sql(name, "update session set last_seen = clock_timestamp() where id between 5 and 25"); b.save(); await settled(r, b); #expect(b.unsaved == 0 && count(name, "session") == "0" && b.remark?.text == "120 rows deleted", "\(count(name, "session")) are left, \(said(b))") }
    }
    /// Few rows are asked about with what is in them, and the yes is about that. When they change again, it is about whatever is in them by then, or they could never be deleted.
    @Test func fewRowsOfABusyTableCanBeDeleted() async {
        let name = own("create table session (id int primary key, note text, last_seen int); insert into session select i, 'n' || i, 0 from generate_series(1, 5) i"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "session"); let end = "Nothing has been saved. Save again to delete "
        func save(_ n: Int, _ rows: String) async { _ = sql(name, "update session set last_seen = \(n) where id in (\(rows))"); b.save(); await settled(r, b) }
        func mark(_ id: Int) { b.deleteRows(at(b, "\(id)")...at(b, "\(id)")) }
        mark(1); await save(1, "1"); #expect(b.problem?.text == "Someone has changed last_seen meanwhile. It is “1” now." && b.problem?.hint == end + "the row all the same, or press Esc to keep it.", "\(said(b))")
        await save(2, "1"); #expect(count(name, "session") == "5" && b.problem?.text == "Someone keeps changing last_seen. It is “2” now." && b.problem?.hint == end + "the row, whatever last_seen is by then, or press Esc to keep it.", "\(said(b))"); await save(3, "1"); #expect(count(name, "session") == "4" && b.unsaved == 0, "\(said(b))")
        // The same for a few together. What else waits is asked about after that.
        for i in 2...4 { mark(i) }; change(b, at(b, "5"), "last_seen", "100"); await save(1, "2, 3"); #expect(b.problem?.text == "Someone has changed 2 of these rows meanwhile. Now id 2 has last_seen “1” and id 3 has last_seen “1”.", "\(said(b))")
        await save(2, "3, 4, 5"); #expect(count(name, "session") == "4" && b.problem?.text == "Someone keeps changing last_seen in these rows." && b.problem?.hint == end + "all 3, whatever last_seen is by then, or press Esc to keep the 2 that have changed. The others come after that.", "\(said(b))")
        await save(3, "2, 3, 4"); #expect(count(name, "session") == "4" && b.problem?.text == "Someone has changed last_seen meanwhile. It is “2” now." && b.problem?.hint?.contains("write yours over it") == true, "\(said(b))"); b.save(); await settled(r, b); #expect(sql(name, "select string_agg(id || ' ' || last_seen, ',') from session") == "5 100" && b.unsaved == 0, "\(said(b))")
    }
    /// The yes is about those that have been named. If there are too many of them for one question, the others are asked about after that.
    @Test func aYesIsAboutTheColumnsThatWereNamed() async {
        let columns = (1...12).map { "a_rather_long_name_\($0)" }, name = own("create table wide (id int primary key, \(columns.map { $0 + " text" }.joined(separator: ", "))); insert into wide (id) select generate_series(1, 30)"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "wide"); b.deleteRows(0...29)
        _ = sql(name, "update wide set \(columns.map { $0 + " = 'x'" }.joined(separator: ", ")) where id < 9"); var said: [String] = []; b.save(); await settled(r, b)
        while let p = b.problem, p.question != nil, said.count < 12 { said.append(p.text); #expect(p.text.count < 260 && p.hint?.contains("Save again to delete all 30, whatever those are by then, or press Esc to keep those 8.") == true && p.hint?.hasSuffix(columns.allSatisfy(said.joined().contains) ? "those 8." : "The others come after that.") == true, "\(p.hint ?? "")"); b.save(); await settled(r, b) }
        #expect(said.count > 1 && columns.allSatisfy { c in said.count { $0.contains(c + " ") || $0.contains(c + ",") } == 1 } && count(name, "wide") == "0", "\(said)")
    }
    /// There are two of them, and only one has been changed so far. The question says that the yes is about both.
    @Test func whatKeepsChangingIsAskedAboutForAllOfThem() async {
        let name = own("create table offer (id int primary key, status text); insert into offer select i, 'draft' from generate_series(1, 3) i"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "offer"); for id in ["1", "2"] { b.deleteRows(at(b, id)...at(b, id)) }
        for s in ["sent", "read"] { _ = sql(name, "update offer set status = '\(s)' where id = 1"); b.save(); await settled(r, b) }
        #expect(b.problem?.text == "Someone keeps changing status in these rows." && b.problem?.hint == "Nothing has been saved. Save again to delete both, whatever status is by then, or press Esc to keep the one that has changed.", "\(said(b))"); b.takeBackLast(); #expect(b.waiting.map(\.sql) == ["delete from offer where id = 2"])
    }
    /// The yes didn't lead to anything, because something else was in the way. Some time later, it doesn't count any more.
    @Test func aYesCountsForAsLongAsSomeoneGoesOn() async {
        let name = own("create table offer (id int primary key, status text); insert into offer select i, 'draft' from generate_series(1, 3) i; create table line (id int primary key, offer int references offer); insert into line values (1, 1)"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "offer"); b.deleteRows(at(b, "1")...at(b, "1"))
        for s in ["sent", "read", "read again"] { _ = sql(name, "update offer set status = '\(s)' where id = 1"); b.save(); await settled(r, b) }; #expect(b.unsaved == 1 && count(name, "offer") == "3" && b.problem?.question == nil && b.problem != nil, "\(said(b))")
        _ = sql(name, "delete from line; update offer set status = 'signed' where id = 1"); await go(r, b, "users"); await go(r, b, "offer"); b.save(); await settled(r, b); #expect(count(name, "offer where id = 1") == "1" && b.problem?.text == "Someone has changed status meanwhile. It is “signed” now.", "\(said(b))")
    }
    /// A row isn't there any more, and whoever saves again goes on. What they said yes to before still counts.
    @Test func aYesCountsAfterARowIsGone() async {
        let name = own("create table offer (id int primary key, status text); insert into offer select i, 'draft' from generate_series(1, 3) i"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "offer")
        for id in ["1", "2"] { change(b, at(b, id), "status", "mine") }; for s in ["sent", "read"] { _ = sql(name, "update offer set status = '\(s)' where id = 1"); b.save(); await settled(r, b) }
        #expect(b.problem?.text.hasPrefix("Someone keeps changing status") == true, "\(said(b))"); _ = sql(name, "update offer set status = 'read again' where id = 1; delete from offer where id = 2"); b.save(); await settled(r, b)
        #expect(b.problem?.text == "One of these rows isn’t there any more.", "\(said(b))"); _ = sql(name, "update offer set status = 'and again' where id = 1"); b.save(); await settled(r, b)
        #expect(sql(name, "select status from offer where id = 1") == "mine" && b.unsaved == 0, "\(said(b))")
    }
    /// A program counts up all the time, and someone wants it to begin at 0 again. Nobody knows what was there at that moment, so there is no way back.
    @Test func aCounterCanBeSetBack() async {
        let name = own("create table visits (id int primary key, hits int); insert into visits values (1, 5000), (2, 5000), (3, 5000)"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "visits"); var said: [String] = []
        func save() async { _ = sql(name, "update visits set hits = hits + 1"); b.save(); await settled(r, b); said.append(self.said(b)) }
        change(b, at(b, "1"), "hits", "0"); for _ in 1...3 { await save() }
        #expect(said == ["it says: Someone has changed hits meanwhile. It is “5001” now. / Nothing has been saved. Save again to write yours over it, or press Esc to leave it.", "it says: Someone keeps changing hits. It is “5002” now. / Nothing has been saved. Save again to write yours over it, whatever it is by then, or press Esc to leave it.", "it says: 1 row changed"] && sql(name, "select hits from visits where id = 1") == "0", "\(said)")
        // Another value is another decision. And the same for several of them.
        said = []; change(b, at(b, "1"), "hits", "7"); await save(); change(b, at(b, "1"), "hits", "8"); await save(); #expect(said.allSatisfy { $0.contains("Someone has changed hits meanwhile.") }, "\(said)"); b.takeBack()
        said = []; for i in ["2", "3"] { change(b, at(b, i), "hits", "0") }; for _ in 1...3 { await save() }; #expect(said[1] == "it says: Someone keeps changing hits in these rows. / Nothing has been saved. Save again to write yours over both, whatever hits is by then, or press Esc to leave them." && said[2] == "it says: 2 rows changed", "\(said)")
    }
    /// Each answer counts, so it comes to an end, and nobody hears the same twice.
    @Test func rowsThatKeepChangingAndTakeOthersAlong() async {
        let name = own("create table session (id int primary key, seen int); insert into session select i, 0 from generate_series(1, 4) i; create table event (id int primary key, session int references session on delete cascade); insert into event select i, 1 + i % 4 from generate_series(1, 8) i"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "session"); b.deleteRows(0...2); var all: [String] = []
        while b.unsaved > 0, all.count < 8 { _ = sql(name, "update session set seen = seen + 1"); b.save(); await settled(r, b); all.append(b.problem?.text ?? b.remark?.text ?? "") }
        #expect(all.count == 4 && all[0].hasPrefix("Someone has changed 3 of these rows") && all[1] == "Someone keeps changing seen in these rows." && all[2] == "Deleting these 3 rows also deletes 6 rows in event." && count(name, "session") == "1" && count(name, "event") == "2", "\(all)")
    }
    /// Anything else in those rows is news all the same.
    @Test func anotherValueInARowThatGoesIsStillNews() async {
        await busy { name, b, r in
            _ = sql(name, "update session set note = 'important', last_seen = clock_timestamp() where id = 50"); b.save(); await settled(r, b); #expect(count(name, "session") == "120" && b.problem?.text == "Someone has changed note meanwhile. It is “important” now.", "\(count(name, "session")) are left, \(said(b))")
            b.takeBackLast(); #expect(b.unsaved == 119); b.save(); await settled(r, b); #expect(sql(name, "select string_agg(id || note, ',') from session") == "50important" && b.unsaved == 0, "\(said(b))")
        }
    }
    @Test func aNoKeepsTheRowsOthersAreIn() async {
        await busy { name, b, r in b.takeBackLast(); #expect(b.unsaved == 112 && b.problem == nil); b.save(); await settled(r, b); #expect(sql(name, "select string_agg(id::text, ',' order by id) from session") == "1,2,3,4,5,6,7,8" && b.unsaved == 0, "\(said(b))") }
    }
    /// When there is too much for one question, it is first about what goes. The rest is asked after that.
    @Test func whatGoesIsAskedAboutFirst() async {
        let name = own("create table notes (id int primary key, word text); insert into notes select i, 'a' || i from generate_series(1, 20) i"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes")
        for i in 1...8 { change(b, at(b, "\(i)"), "word", "mine") }; for i in 11...18 { b.deleteRows(at(b, "\(i)")...at(b, "\(i)")) }; _ = sql(name, "update notes set word = 'theirs'"); b.save(); await settled(r, b)
        #expect(b.problem?.text == "Someone has changed word in 8 of these rows meanwhile." && b.problem?.hint == "Nothing has been saved. Save again to delete all 8, whatever word is by then, or press Esc to keep them. The others come after that.", "\(said(b))")
        b.save(); await settled(r, b); #expect(count(name, "notes") == "20" && b.problem?.text.hasPrefix("Someone has changed 8 of these rows meanwhile. The first ") == true, "\(said(b))"); b.save(); await settled(r, b); b.save(); await settled(r, b)
        #expect(count(name, "notes") == "12" && sql(name, "select count(*) from notes where word = 'mine'") == "8" && b.unsaved == 0, "\(said(b))")
    }
    /// Someone keeps changing both a row that is to go and one that is changed. It is about the one that goes first.
    @Test func whatGoesComesFirstAlsoWhenItKeepsChanging() async {
        let name = own("create table notes (id int primary key, word text); insert into notes select i, 'a' || i from generate_series(1, 3) i"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes")
        change(b, at(b, "1"), "word", "mine"); b.deleteRows(at(b, "2")...at(b, "2")); for s in ["t1", "t2"] { _ = sql(name, "update notes set word = '\(s)' where id < 3"); b.save(); await settled(r, b) }
        #expect(b.problem?.hint?.hasPrefix("Nothing has been saved. Save again to delete the row, whatever word is by then") == true, "\(said(b))")
    }
    /// Emptying a table isn't counted as deleting.
    @Test func aTriggerThatEmptiesATableIsSaid() async {
        let name = own("create table one (id int primary key); insert into one values (1), (2); create function wipe() returns trigger language plpgsql as $$ begin truncate plain; return null; end $$; create trigger wipe after delete on one for each row execute function wipe()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "one"); b.deleteRows(0...0); b.save(); await settled(r, b)
        #expect(count(name) == "30" && count(name, "one") == "2" && b.problem?.text == "Deleting this row also empties plain.", "\(count(name)) of 30 rows are left, \(said(b))"); b.save(); await settled(r, b); #expect(count(name) == "0" && count(name, "one") == "1" && b.remark?.text == "1 row deleted, and plain emptied", "\(said(b))")
    }
    /// A table that is worked out anew each time, as a summary often is. There are rows in it again, but what someone had put in there by hand is gone.
    @Test func aTableThatIsFilledAnewWasEmptiedToo() async {
        let name = own("create table one (id int primary key, word text); insert into one values (1, 'a'), (2, 'b'), (3, 'c'); create function refill() returns trigger language plpgsql as $$ begin truncate plain; insert into plain values (1, 'x'); return null; end $$; create trigger refill after delete or update on one for each statement execute function refill()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "one"); b.deleteRows(at(b, "1")...at(b, "1")); b.save(); await settled(r, b); #expect(count(name) == "30" && count(name, "one") == "3" && b.problem?.text == "Deleting this row also empties plain.", "\(count(name)) of 30 rows are left, \(said(b))")
        b.save(); await settled(r, b); #expect(count(name) == "1" && count(name, "one") == "2" && b.remark?.text == "1 row deleted, and plain emptied", "\(said(b))")
        // In someone's own transaction, where it has been emptied before.
        await run(r, b, "begin"); await go(r, b, "one")
        for id in ["2", "3"] { change(b, at(b, id), "word", "new"); b.save(); await settled(r, b); #expect(b.problem?.text == "Changing this row also empties plain.", "\(id): \(said(b))"); b.save(); await settled(r, b); #expect(b.remark?.text == "1 row changed, and plain emptied" && b.unsaved == 0, "\(id): \(said(b))") }
        await run(r, b, "commit"); #expect(sql(name, "select string_agg(word, ',' order by id) from one") == "new,new")
    }
    /// A trigger keeps what was there. Then nothing has changed, and nobody says so.
    @Test func whatTheDatabaseLeavesAsItWasIsSaid() async {
        let name = own("create function keeps() returns trigger language plpgsql as $$ begin new.email := old.email; if new.age > 100 then new.age := old.age; end if; return new; end $$; create trigger k before update on users for each row execute function keeps()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "users"); let id = rowID(b), old = person(name, id, "email"); change(b, 0, "email", "new@example.com"); b.save(); await settled(r, b)
        #expect(person(name, id, "email") == old && b.unsaved == 0 && b.remark?.text == "The database left email as it was." && b.remark?.button == nil, "\(said(b))")
        change(b, 0, "email", "new@example.com"); change(b, 0, "name", "Anna"); change(b, 1, "age", "33"); change(b, 2, "age", "101"); b.save(); await settled(r, b); #expect(person(name, id) == "Anna" && b.unsaved == 0 && b.remark?.text == "2 rows changed. The database left email and age as they were in 2 rows.", "\(said(b))")
        b.act(); await settled(r, b); #expect(person(name, id) != "Anna", "\(said(b))")
    }
    /// Each link that is lost counts by itself, and the server doesn't say how many rows that were.
    @Test func severalLinksFromOneTableAreCountedWithCare() async {
        let name = own("create table person (id int primary key, name text); insert into person values (1, 'a'), (2, 'b'), (3, 'c'); create table task (id int primary key, made_by int references person on delete set null, done_by int references person on delete set null); insert into task values (1, 1, 1), (2, 1, 2), (3, 2, 3)"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "person"); b.deleteRows(at(b, "1")...at(b, "1")); b.save(); await settled(r, b); #expect(b.problem?.text == "Deleting this row also changes up to 3 rows in task.", "\(said(b))")
        b.save(); await settled(r, b); #expect(b.remark?.text == "1 row deleted, and up to 3 rows in task changed" && sql(name, "select count(*) from task where made_by is null") == "2", "\(said(b))")
        // One change is one row, however many links there are.
        b.deleteRows(at(b, "3")...at(b, "3")); b.save(); await settled(r, b); #expect(b.problem?.text == "Deleting this row also changes 1 row in task.", "\(said(b))")
    }
    // MARK: In the right order

    private static let files = "create table folder (id int primary key, name text); create table file (id int primary key, folder_id int references folder, name text); insert into folder values (1, 'a'), (2, 'b'); insert into file values (1, 1, 'x')"

    /// A row gets a new folder, and that one is only made after it.
    @Test func aNewRowComesBeforeWhoNamesIt() async {
        let name = own(Self.files), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "file"); change(b, 0, "folder_id", "3"); await go(r, b, "folder"); b.duplicateRow(0)
        b.sql = b.sql.replacingOccurrences(of: "insert into folder (name) values (", with: "insert into folder (id, name) values (3, "); b.save(); await settled(r, b); #expect(sql(name, "select folder_id from file") == "3" && b.unsaved == 0, "\(said(b)), in the line: \(b.sql)")
    }
    /// The same when only these two of three are to be saved, and stand in the line the other way round.
    @Test func aPartInTheLineIsSavedInTheRightOrder() async {
        let name = own(Self.files), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "file"); change(b, 0, "folder_id", "3"); await go(r, b, "folder"); change(b, at(b, "2"), "name", "later"); b.duplicateRow(at(b, "1"))
        b.sql = "update file set folder_id = 3 where id = 1;\ninsert into folder (id, name) values (3, 'a')"; b.save(); await settled(r, b); #expect(sql(name, "select folder_id from file") == "3" && b.waiting.map(\.sql) == ["update folder set name = 'later' where id = 2"], "\(b.waiting.map(\.sql)), \(said(b)), in the line: \(b.sql)")
    }
    @Test func whoNamesARowGoesBeforeItsKeyChanges() async {
        let name = own(Self.files), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "folder"); change(b, at(b, "1"), "id", "9"); await go(r, b, "file"); b.deleteRows(0...0); b.save(); await settled(r, b)
        #expect(sql(name, "select string_agg(id::text, ',' order by id) from folder") == "2,9" && count(name, "file") == "0" && b.unsaved == 0, "\(said(b)), in the line: \(b.sql)")
    }

    /// Every word the server knows, as the name of a column.
    @Test func everyWordCanBeAColumn() async {
        let name = own("do $$ begin execute (select 'create table words (id int primary key, ' || string_agg(quote_ident(word) || ' text', ', ' order by word) || ')' from pg_get_keywords() where word <> 'id'); end $$; insert into words (id) values (1), (2); create table \"select\" (\"from\" int primary key, \"order\" text, \"Group By\" text, \"a\"\"b\" text); insert into \"select\" values (1, 'a', 'b', 'c')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "words"); let names = b.page.columns.compactMap { $0.column?.name }.filter { $0 != "id" }, row = at(b, "1"); #expect(names.count > 400); for n in names { change(b, row, n, "v_" + n) }; #expect(b.unsaved == names.count); b.save(); await settled(r, b); #expect(b.unsaved == 0 && b.problem == nil, "\(said(b))")
        #expect(sql(name, "select count(*) from words w, jsonb_each_text(to_jsonb(w)) e where w.id = 1 and e.value = 'v_' || e.key") == "\(names.count)")
        b.act(); await settled(r, b); #expect(sql(name, "select count(*) from words w, jsonb_each_text(to_jsonb(w)) e where w.id = 1 and e.value is null") == "\(names.count)", "\(said(b))")
        await go(r, b, "select"); for n in ["order", "Group By", "a\"b"] { change(b, 0, n, "new") }; b.duplicateRow(0); b.deleteRows(0...0); func rows() -> String { sql(name, "select string_agg(concat_ws(' ', \"from\", \"order\", \"Group By\", \"a\"\"b\"), ', ') from \"select\"") }
        // Nothing gives the copy a key of its own, so that has to be written there.
        b.save(); await settled(r, b); #expect(rows() == "1 a b c" && b.problem?.text == "null value in column \"from\" of relation \"select\" violates not-null constraint" && b.problem?.hint == "Nothing has been saved.", "\(b.sql), \(said(b)), \(rows())")
        b.sql = b.sql.replacingOccurrences(of: "(\"order\"", with: "(\"from\", \"order\"").replacingOccurrences(of: "values (", with: "values (2, "); b.save(); await settled(r, b); #expect(rows() == "2 new new new" && b.unsaved == 0 && b.problem == nil, "\(b.sql), \(said(b)), \(rows())")
    }
    /// A value of every kind, changed and put back, is what it was.
    @Test func everyKindOfValueIsPutBackAsItWas() async {
        let kinds = [("smallint", "'-3'", "7"), ("integer", "-2147483648", "2147483647"), ("bigint", "9223372036854775807", "-9223372036854775808"), ("numeric", "0.10000000000000000000001", "-12345678901234567890.5"), ("numeric(8,3)", "1.500", "2.25"), ("real", "0.1", "3.4e+38"), ("double precision", "0.1::float8 + 0.2", "1e-300"), ("money", "'$1,234.50'", "5.25"), ("text", "e'a\\tb\\nc\\\\d''e'", "o'r \\ n"), ("varchar(8)", "'  x '", "y  "), ("char(6)", "'ab'", "cd"), ("\"char\"", "'z'", "q"), ("name", "'n'", "m"), ("boolean", "true", "false"), ("date", "'infinity'", "0044-03-15 BC"), ("time", "'23:59:59.999999'", "00:00"), ("timetz", "'12:00+05:30'", "13:00-08"), ("timestamp", "'2024-02-29 12:34:56.123456'", "-infinity"), ("timestamptz", "'2024-02-29 12:34:56.123456+02'", "1999-12-31 23:59:59+00"), ("interval", "'1 year 2 mons -3 days 04:05:06.7'", "-1 day"), ("uuid", "'a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11'", "00000000-0000-0000-0000-000000000000"), ("json", "'{\"b\":1,  \"a\":2}'", "[1, 2]"), ("jsonb", "'{\"b\":1,\"a\":\"x\\\\n''\"}'", "{\"k\": null}"), ("bytea", "'\\xdeadbeef00'", "\\x00ff"), ("inet", "'10.0.0.1/8'", "::1"), ("cidr", "'10.0.0.0/8'", "192.168.0.0/16"), ("macaddr", "'08:00:2b:01:02:03'", "08:00:2b:01:02:04"), ("bit(5)", "b'10101'", "00000"), ("varbit", "b'101'", "1"), ("point", "'(1.5,2)'", "(0,0)"), ("box", "'(1,1),(0,0)'", "(2,2),(1,1)"), ("tsvector", "'fat cat'::tsvector", "'a' 'b'"), ("tsquery", "'a & b'::tsquery", "'c' | 'd'"), ("xml", "'<a>1</a>'", "<b/>"), ("int4range", "'[1,5)'", "[2,9)"), ("tstzrange", "'[2024-01-01 00:00+00,)'", "empty"), ("int[]", "'{1,NULL,3}'", "{4,5}"), ("text[]", "array['a,b', 'c\"d', null, '', 'NULL', 'e\\f']", "{x,\"y z\"}"), ("int[][]", "'{{1,2},{3,4}}'", "{{9}}"), ("own_pair", "row(1, 'a,b')::own_pair", "(2,c)"), ("own_mood", "'sad'", "happy"), ("own_posint", "5", "6"), ("oid", "4294967295", "1"), ("regclass", "'users'::regclass", "orders"), ("pg_lsn", "'16/B374D848'", "0/0"), ("own_word", "'x'", "y")]
        let name = own(), setup = sql(name, "create type own_pair as (n int, w text); create type own_mood as enum ('sad', 'happy'); create domain own_posint as int check (value > 0); create domain own_word as text; create table kinds (id int primary key, " + kinds.enumerated().map { "c\($0) \($1.0)" }.joined(separator: ", ") + "); insert into kinds values (1, " + kinds.map(\.1).joined(separator: ", ") + ")"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; guard b.catalog?.find(schema: nil, name: "kinds") != nil else { Issue.record("my own table is missing: \(setup)"); return }
        await go(r, b, "kinds"); guard b.page.rows.count == 1 else { Issue.record("\(said(b)) \(sql(name, "select count(*) from kinds"))"); return }; var wrong: [String] = []
        for (i, k) in kinds.enumerated() {
            let was = sql(name, "select c\(i)::text from kinds"); change(b, 0, "c\(i)", k.2); b.save(); await settled(r, b); let now = sql(name, "select c\(i)::text from kinds"), button = b.remark?.button
            if was == now || b.problem != nil || button != "Put Back" { wrong.append("\(k.0): \(was) → \(now), \(said(b))"); b.takeBack(); continue }
            b.act(); await settled(r, b); let back = sql(name, "select c\(i)::text from kinds"); if back != was || b.problem != nil { wrong.append("\(k.0) is put back as \(back), and it was \(was), \(said(b))") }
            b.reload(); await settled(r, b)
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
    }
    /// Someone else is in the middle of changing the row. It waits for them, and then sees what they have made of it.
    @Test func whoIsChangingItIsWaitedFor() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), gone = rowID(b, 1), old = person(name, id); change(b, 0, "name", "Mine")
        var other = during(name, "update users set name = 'Theirs' where id = \(id)", 1.5); await r.pause(0.5); b.save(); _ = await other.value; await settled(r, b); #expect(person(name, id) == "Theirs" && b.problem?.code == Postgres.Problem.changed && b.unsaved == 1, "\(old) → \(person(name, id)), \(said(b))")
        b.takeBack(); await settled(r, b); b.reload(); await settled(r, b); let n = at(b, "\(gone)"); b.deleteRows(n...n); other = during(name, "update users set name = 'Theirs' where id = \(gone)", 1.5); await r.pause(0.5); b.save(); _ = await other.value; await settled(r, b)
        #expect(person(name, gone) == "Theirs" && b.problem?.code == Postgres.Problem.changed && b.unsaved == 1, "\(person(name, gone)), \(said(b))")
    }

    /// A statement waits in the line for Return. Then the same row is changed in its cell instead, and saved from there.
    @Test func commandSRunsNothingThatWasOnlyTyped() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); await r.pause(0.2); let v = r.main.browserView; v.show(b); r.window.contentView?.layoutSubtreeIfNeeded(); let id = rowID(b), age = person(name, id, "age")
        b.sql = "update users set age = 99 where id = \(id)"; b.page.cursor = place(b, 0, "age"); v.grid.edit(); #expect(v.grid.editor != nil); v.grid.editor?.text = "41"; v.saveChanges(); await settled(r, b)
        #expect(person(name, id, "age") == "41", "it was \(age). In the cell was 41, in the line 99 and nobody pressed Return. It is \(person(name, id, "age")), \(b.unsaved) unsaved, \(said(b)), in the history: \(b.history.map(\.text))")
    }
    /// The same, when they are two values of it, and there is more in the line.
    @Test func commandSRunsNothingElseEither() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); await r.pause(0.2); let v = r.main.browserView; v.show(b); r.window.contentView?.layoutSubtreeIfNeeded(); let id = rowID(b)
        b.sql = "delete from plain where a < 10; update users set age = 99 where id = \(id)"; b.page.cursor = place(b, 0, "name"); v.grid.edit(); v.grid.editor?.text = "Mine"; v.saveChanges(); await settled(r, b)
        #expect(person(name, id) == "Mine" && count(name) == "30", "\(person(name, id)), \(count(name)) of 30 rows are left in plain, \(b.unsaved) unsaved, \(said(b))")
    }
    /// What someone typed themselves, with the connection breaking at every step.
    @Test func aStatementRunsOnceWheneverTheConnectionBreaks() async {
        let name = own("create table sums (id int primary key, n int); insert into sums values (1, 0)"), bad = BadNetwork(), (r, b) = await through(bad, name); defer { r.end(); bad.end() }; var said: [String] = [], wrong: [String] = [], n = 0
        for (text, isInside) in [("update sums set n = n + 1 where id = 1", false), ("begin; update sums set n = n + 1 where id = 1; commit", true)] {
            for mode in ["before", "after"] {
                for step in 1...8 {
                    await run(r, b, "select 1"); bad.rule("\"step\": \(step), \"mode\": \"\(mode)\""); await run(r, b, text); #expect(await r.wait(20) { !b.isBusy }); let now = Int(sql(name, "select n from sums"))!, hit = bad.steps.count >= step, more = now - n; n = now
                    said.append("\(isInside ? "inside" : "alone") \(mode) \(step)\(hit ? "" : " (not reached)"): +\(more), \(self.said(b))"); let unknown = b.problem?.text.contains("Look whether") == true, nothing = b.problem?.text.contains("Nothing") == true
                    if more > 1 { wrong.append("twice: " + said.last!) }; if more == 1, b.problem != nil, !unknown { wrong.append("it was done: " + said.last!) }; if more == 0, b.problem == nil { wrong.append("it wasn't done: " + said.last!) }; if more == 1, nothing { wrong.append("it was done: " + said.last!) }
                    if b.isInTransaction { await run(r, b, "rollback") }; if !hit { break }
                }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
    }
}
