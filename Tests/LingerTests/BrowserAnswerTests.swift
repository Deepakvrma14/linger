import AppKit
import LingerCore
import Testing
@testable import Linger

/// Someone is asked something while what waits is being saved, and the line or the rows say something else by the time they answer. And what ⌘S, Return and Esc are about then.
extension Windows.BrowserTests {
    private func rowID(_ b: Browser, _ row: Int = 0) -> Int { Int(column(b, "id")[row]!)! }
    private func said(_ b: Browser) -> String { "it says: " + [b.problem?.text, b.problem?.hint, b.remark?.text, b.remark?.button].compactMap(\.self).joined(separator: " / ") }
    private func at(_ b: Browser, _ id: String, _ key: String = "id") -> Int { column(b, key).firstIndex(of: id) ?? 0 }
    private func sql(_ name: String, _ text: String) -> String { LivePostgres.psql(name, text) }
    private func waits(_ b: Browser) -> String { "waiting: " + (b.waiting.isEmpty ? "nothing" : b.waiting.map(\.sql).joined(separator: "; ")) + ", in the line: " + b.sql }
    private static let tasks = "create table task (id int primary key, name text); insert into task values (1, 'a'), (2, 'b'), (3, 'c')"
    private static let files = "create table folder (id int primary key, name text); create table file (id int primary key, folder_id int references folder on update cascade, name text); insert into folder values (1, 'a'), (2, 'b'); insert into file values (1, 1, 'x'), (2, 1, 'y')"

    /// ⌘S, and someone else keeps the row for a moment. What is done in between comes before the question.
    private func meanwhile(_ r: Rig, _ b: Browser, _ name: String, _ theirs: String, _ body: () -> Void) async {
        let other = Task.detached { LivePostgres.psql(name, "begin; \(theirs); select pg_sleep(0.9); commit") }
        await r.pause(0.35); b.save(); await r.pause(0.2); #expect(b.isSaving, "\(said(b))"); body(); _ = await other.value; await settled(r, b)
    }

    // MARK: Yes

    /// The question is about the name, whatever it is going to be. What has been put right in the line by then is what is saved.
    @Test(arguments: [true, false]) func aYesSavesWhatTheLineSaysByThen(isReturn: Bool) async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "Asha Roa")
        await meanwhile(r, b, name, "update users set name = 'Theirs' where id = \(id)") { b.sql = b.sql.replacingOccurrences(of: "Roa", with: "Rao") }
        #expect(b.problem?.question != nil && b.sql == "update users set name = 'Asha Rao' where id = \(id)", "\(b.sql), \(said(b))"); if isReturn { b.run() } else { b.save() }; await settled(r, b); #expect(person(name, id) == "Asha Rao" && b.unsaved == 0, "\(person(name, id)), \(waits(b)), \(said(b))")
    }
    /// No, not that one: it is taken out of the line at once. The question after that is about another row.
    @Test(arguments: [true, false]) func aRowTakenOutOfTheLineMeanwhileStays(isReturn: Bool) async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "task"); change(b, at(b, "1"), "name", "mine"); b.deleteRows(at(b, "3")...at(b, "3"))
        await meanwhile(r, b, name, "update task set name = 'theirs' where id = 1") { b.sql = "update task set name = 'mine' where id = 1" }; #expect(b.problem?.question != nil, "\(said(b))")
        if isReturn { b.run() } else { b.save() }; await settled(r, b); #expect(sql(name, "select string_agg(name, ',' order by id) from task") == "mine,b,c" && b.waiting.map(\.kind) == [.gone], "\(waits(b)), \(said(b))")
    }
    /// The same cell has been changed again in the rows.
    @Test func aYesIsAboutWhatIsWantedByThen() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), two = rowID(b, 1), old = person(name, two); change(b, 0, "name", "Asha Roa")
        await meanwhile(r, b, name, "update users set name = 'Theirs' where id = \(id)") { change(b, 0, "name", "Asha Rao"); change(b, 1, "name", "Later") }
        #expect(b.problem?.text == "Someone has changed name meanwhile. It is “Theirs” now.", "\(said(b))"); b.save(); await settled(r, b); #expect(person(name, id) == "Asha Rao" && person(name, two) == old && b.unsaved == 1, "the other one hasn't been asked about: \(person(name, id)), \(person(name, two)), \(waits(b)), \(said(b))")
    }
    /// Nothing of what was asked about is wanted any more. So this saves what the line says.
    @Test func nothingIsAnsweredWhenItIsAboutSomethingElseByThen() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "task"); change(b, at(b, "1"), "name", "mine"); b.deleteRows(at(b, "3")...at(b, "3"))
        await meanwhile(r, b, name, "update task set name = 'theirs' where id = 1") { b.sql = "delete from task where id = 3" }; b.save(); await settled(r, b)
        #expect(sql(name, "select string_agg(id || name, ',' order by id) from task") == "1theirs,2b" && b.waiting.map(\.sql) == ["update task set name = 'mine' where id = 1"], "\(waits(b)), \(said(b))"); b.save(); await settled(r, b); #expect(b.problem?.question != nil && sql(name, "select name from task where id = 1") == "theirs", "nobody has said yes to that: \(said(b))")
    }
    /// Nobody else is at work here. It only takes a server that isn't next door.
    @Test func aYesAboutOtherRowsSavesWhatTheLineSaysByThen() async {
        let name = own(Self.files + "; create function slow() returns trigger language plpgsql as $$ begin perform pg_sleep(0.4); return coalesce(new, old); end $$; create trigger slow before delete on folder for each row execute function slow(); alter table file drop constraint file_folder_id_fkey, add foreign key (folder_id) references folder on delete cascade"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "folder")
        change(b, at(b, "2"), "name", "Asha Roa"); b.deleteRows(at(b, "1")...at(b, "1")); b.save(); await r.pause(0.15); #expect(b.isSaving, "\(said(b))"); b.sql = b.sql.replacingOccurrences(of: "Roa", with: "Rao"); await settled(r, b); #expect(b.problem?.question != nil && b.sql.contains("Rao"), "\(said(b)), \(b.sql)")
        b.save(); await settled(r, b); if b.unsaved > 0 { #expect(b.waiting.map(\.sql).joined().contains("Rao"), "\(waits(b))"); b.save(); await settled(r, b) }; #expect(sql(name, "select string_agg(id || name, ',') from folder") == "2Asha Rao" && b.unsaved == 0, "\(waits(b)), \(said(b))")
    }
    /// The first save went wrong, and the second one was already on its way. Nothing has been done, and that is said.
    @Test func twoSavesInAHurrySaySomething() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "Asha Roa")
        await meanwhile(r, b, name, "update users set name = 'Theirs' where id = \(id)") { change(b, 0, "name", "Asha Rao"); b.save() }
        #expect(person(name, id) == "Theirs" && b.problem?.text == "Someone has changed name in users meanwhile. It is “Theirs” now.", "there is \(person(name, id)), \(waits(b)), \(said(b))"); b.save(); await settled(r, b); #expect(person(name, id) == "Asha Rao", "\(said(b))")
    }

    /// The first save was about a row that has been put back meanwhile. That is in nobody's way.
    @Test func aSaveAboutWhatIsBackIsInNobodysWay() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), other = rowID(b, 1), was = column(b, "name")[0]; change(b, 0, "name", "Asha Roa")
        await meanwhile(r, b, name, "update users set name = 'Theirs' where id = \(id)") { change(b, 0, "name", was); change(b, 1, "name", "Mine"); b.save() }
        #expect(person(name, other) == "Mine" && person(name, id) == "Theirs" && b.unsaved == 0, "\(waits(b)), \(said(b))")
    }
    /// They have written in the line what the others have written meanwhile. Then it is like that already.
    @Test func aYesToWhatIsThereAlreadySaysSo() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "Asha Roa")
        await meanwhile(r, b, name, "update users set name = 'Theirs' where id = \(id)") { b.sql = b.sql.replacingOccurrences(of: "Asha Roa", with: "Theirs") }; #expect(b.isAsking && b.sql.contains("Theirs"), "\(said(b))")
        b.save(); await settled(r, b); #expect(b.unsaved == 0 && !b.isAsking && b.remark?.text == "It is like that already." && person(name, id) == "Theirs", "\(waits(b)), \(said(b))")
    }
    /// Return runs what stands there. They had looked for an earlier statement about that row when they were asked, and that is the answer.
    @Test func returnRunsAnEarlierStatement() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), earlier = "update users set name = 'Earlier' where id = \(id)"
        await run(r, b, earlier); _ = sql(name, "update users set name = 'Old' where id = \(id)"); await go(r, b, "users"); change(b, at(b, "\(id)"), "name", "Mine")
        await meanwhile(r, b, name, "update users set name = 'Theirs' where id = \(id)") { while b.sql != earlier, b.earlier() != nil {} }; #expect(b.problem?.question != nil && b.isRecalled && b.sql == earlier, "\(said(b))")
        b.run(); await settled(r, b); #expect(person(name, id) == "Earlier" && b.unsaved == 0, "\(person(name, id)), \(waits(b)), \(said(b))")
    }

    // MARK: No

    /// The no is about the first row. What has been put right in the second one has nothing to do with it.
    @Test func aNoLeavesTheRestOfTheLine() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), two = rowID(b, 1); change(b, 0, "name", "First"); change(b, 1, "name", "Secnod")
        await meanwhile(r, b, name, "update users set name = 'Theirs' where id = \(id)") { b.sql = b.sql.replacingOccurrences(of: "Secnod", with: "Second") }; #expect(b.problem?.question != nil, "\(said(b))"); b.takeBackLast()
        #expect(b.waiting.map(\.sql) == ["update users set name = 'Second' where id = \(two)"] && b.showsChanges, "\(waits(b)), \(said(b))")
    }
    /// "Press Esc to take it back" is about what was asked. Something else has been changed since, or wasn't in the line.
    @Test(arguments: [true, false]) func escTakesBackWhatWasAsked(isPart: Bool) async {
        let name = own(Self.files), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "folder"); func other() { change(b, at(b, "2"), "name", "a long text that took a while") }
        change(b, at(b, "1"), "id", "9"); if isPart { other(); b.sql = "update folder set id = 9 where id = 1"; b.save(); await settled(r, b) } else { await meanwhile(r, b, name, "update folder set name = name where id = 1", other) }
        #expect(b.problem?.question != nil && b.problem?.hint?.contains("press Esc to take it back") == true, "\(said(b))"); b.takeBackLast(); #expect(b.waiting.map(\.sql) == ["update folder set name = 'a long text that took a while' where id = 2"], "\(waits(b))")
    }
    /// They have begun to write something else there. It stays where it is, whatever the answer. If it changes something itself, ⌘S could be taken for that, so it is no answer then.
    @Test(arguments: [true, false], ["select * from orders where total > 100 and status in ('open', 'paid')", "delete from empty where id = 5"]) func anAnswerLeavesWhatIsBeingWritten(isYes: Bool, text: String) async {
        let isClear = !isYes || text.hasPrefix("select")
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "Mine")
        await meanwhile(r, b, name, "update users set name = 'Theirs' where id = \(id)") { b.sql = text }; #expect(b.problem?.question != nil && b.sql == text, "\(said(b))"); if isYes { b.save() } else { b.takeBackLast() }; await settled(r, b)
        #expect(b.sql == text && b.unsaved == (isClear ? 0 : 1) && person(name, id) == (isYes && isClear ? "Mine" : "Theirs") && (b.problem?.hint?.hasPrefix("Press Return to run it") == true) == !isClear, "\(person(name, id)), \(waits(b)), \(said(b))")
    }
    /// They were only looking at an earlier statement when they were asked. What they had put right before that counts.
    @Test func anEarlierStatementIsNoAnswer() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await run(r, b, "select 1 as one"); await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "Asha Roa")
        await meanwhile(r, b, name, "update users set name = 'Theirs' where id = \(id)") { b.sql = b.sql.replacingOccurrences(of: "Roa", with: "Rao"); b.earlier() }; #expect(b.problem?.question != nil && b.isRecalled, "\(said(b))"); b.save(); await settled(r, b); #expect(person(name, id) == "Asha Rao", "\(person(name, id)), \(waits(b)), \(said(b))")
    }

    // MARK: ⌘S and Return, when something else stands in the line

    /// What waits is in another table, from a while ago. Saving that would look as if this had been done.
    @Test(arguments: [true, false]) func savingDoesNotPassForWhatStandsInTheLine(isRecalled: Bool) async {
        let name = own("insert into empty values (1, 'keep me')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; let typed = "delete from plain where a = 1"; if isRecalled { await run(r, b, "begin"); await run(r, b, typed); await run(r, b, "rollback") }
        await go(r, b, "empty"); b.deleteRows(0...0); await go(r, b, "users"); if isRecalled { while b.sql != typed, b.earlier() != nil {} } else { b.sql = typed }; #expect(b.sql == typed); b.save(); await settled(r, b)
        #expect(count(name, "empty") == "1" && count(name, "plain where a = 1") != "0" && b.sql == typed && b.problem?.hint?.hasPrefix("Press Return to run it") == true, "\(count(name, "empty")) of 1 in empty, \(said(b))")
        b.takeBackLast(); b.save(); await settled(r, b); #expect(count(name, "empty") == "0" && b.unsaved == 0, "after Esc, it is about what waits: \(said(b))")
    }
    /// A question of one's own is in nobody's way.
    @Test func whatOnlyReadsStaysInTheLine() async {
        let name = own("insert into empty values (1, 'a')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "empty"); b.deleteRows(0...0); await go(r, b, "users"); b.sql = "select 5 as five"; b.save(); await settled(r, b); #expect(count(name, "empty") == "0" && b.sql == "select 5 as five", "\(said(b))")
    }
    /// One of them can only be run, because it works something out. The other one has been put right, and Return is what it says to press.
    @Test func whatIsPutRightNextToSomethingElseStays() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let one = rowID(b), two = rowID(b, 1), age = Int(person(name, two, "age")) ?? -9; change(b, 0, "name", "Asha Roa"); change(b, 1, "age", "40")
        b.sql = b.sql.replacingOccurrences(of: "Roa", with: "Rao").replacingOccurrences(of: "= 40", with: "= age + 1"); #expect(b.sql.contains("age + 1"), "\(b.sql)"); b.save(); await settled(r, b); #expect(b.problem?.hint?.hasPrefix("Press Return to run it") == true, "\(said(b))")
        b.run(); await settled(r, b); #expect(Int(person(name, two, "age")) == age + 1 && b.sql == "update users set name = 'Asha Rao' where id = \(one)", "\(person(name, two, "age")), \(waits(b)), \(said(b))"); b.save(); await settled(r, b); #expect(person(name, one) == "Asha Rao" && b.unsaved == 0, "\(said(b))")
    }
    /// A script from before is run again. One of its rows happens to wait here.
    @Test func anEarlierScriptIsRunAsAWhole() async {
        let name = own("insert into empty values (1, 'a'), (2, 'b')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; let script = "update empty set word = 'x' where id = 1;\nupdate empty set word = 'y' where id = 2"
        await run(r, b, script); _ = sql(name, "update empty set word = 'again'"); await go(r, b, "empty"); change(b, at(b, "1"), "word", "better"); while b.sql != script, b.earlier() != nil {}; #expect(b.sql == script && b.isRecalled); b.run(); await settled(r, b)
        #expect(sql(name, "select string_agg(word, ',' order by id) from empty") == "x,y" && b.sql == "update empty set word = 'better' where id = 1", "\(waits(b)), \(said(b))"); b.save(); await settled(r, b); #expect(b.problem?.text == "Someone has changed word meanwhile. It is “x” now.", "\(said(b))")
    }

    /// They had put something right in the line, looked at an earlier statement instead and run that.
    @Test func whatWasPutRightBeforeAnEarlierStatementStays() async {
        let name = own("insert into empty values (1, 'a')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; let typed = "update plain set b = 'x' where a = 1"; await run(r, b, typed); _ = sql(name, "update plain set b = 'y' where a = 1"); await go(r, b, "empty"); change(b, 0, "word", "better")
        b.sql = b.sql.replacingOccurrences(of: "better", with: "best"); while b.sql != typed, b.earlier() != nil {}; b.run(); await settled(r, b); #expect(sql(name, "select b from plain where a = 1") == "x" && b.sql == "update empty set word = 'best' where id = 1" && b.showsChanges, "\(waits(b)), \(said(b))")
    }
    /// Above another page, an earlier statement is in nobody's way when it's only looked at. But it never passes for what is saved.
    @Test func anEarlierStatementStaysWhereItIs() async {
        let name = own("insert into empty values (1, 'a')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; let typed = "update plain set b = 'x' where a = 1"; await run(r, b, typed); await go(r, b, "empty"); change(b, 0, "word", "better"); await go(r, b, "users")
        b.sql = "delete from plain"; change(b, 0, "name", "Mine"); while b.sql != typed, b.earlier() != nil {}; b.save(); await settled(r, b); #expect(b.unsaved == 2 && b.problem?.text == "An earlier statement stands here, and not what waits." && b.sql == typed, "\(waits(b)), \(said(b))")
        // What they had begun to write before they changed the row isn't what they mean, also after they have looked at something else.
        b.takeBackLast(); #expect(b.sql == "delete from plain" && b.unsaved == 2); b.save(); await settled(r, b); #expect(b.unsaved == 0 && count(name, "plain") == "30" && b.sql == "delete from plain", "\(waits(b)), \(said(b))")
        change(b, 1, "name", "Mine"); while b.sql != typed, b.earlier() != nil {}; b.takeBack(); #expect(b.unsaved == 0 && b.sql == typed && b.isRecalled, "\(waits(b))")
    }

    /// "Take it back" is about all of that row. With more rows, it is about the last one of those that were asked about.
    @Test func escTakesBackTheRowOrTheLastOne() async {
        let name = own(Self.files + "; insert into folder values (3, 'c')"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "folder")
        change(b, at(b, "1"), "name", "first"); change(b, at(b, "1"), "id", "9"); b.save(); await settled(r, b); #expect(b.problem?.hint?.hasSuffix("press Esc to take it back.") == true, "\(said(b))"); b.takeBackLast(); #expect(b.unsaved == 0, "\(waits(b))")
        change(b, at(b, "1"), "id", "9"); change(b, at(b, "2"), "id", "8"); change(b, at(b, "3"), "name", "other"); b.sql = "update folder set id = 9 where id = 1;\nupdate folder set id = 8 where id = 2"; b.save(); await settled(r, b)
        #expect(b.problem?.hint?.hasSuffix("press Esc to take the last one back.") == true, "\(said(b))"); b.takeBackLast(); #expect(b.waiting.map(\.sql) == ["update folder set id = 9 where id = 1", "update folder set name = 'other' where id = 3"], "\(waits(b))")
    }
    /// Something else has been begun where what waits stood. Taking back all that waits leaves it there.
    @Test func takingBackAllLeavesWhatIsBeingWritten() async {
        let name = own(), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); change(b, 0, "name", "Mine"); let text = "select * from orders where total > 100"
        b.sql = text; b.takeBack(); #expect(b.unsaved == 0 && b.sql == text, "\(waits(b))")
    }
    /// After an earlier script, the line shows what waits again. A ⌘S at that very moment was meant for something else.
    @Test func whatWaitsIsSeenAgainBeforeItIsSaved() async {
        let name = own("insert into empty values (1, 'a'), (2, 'b')"), (r, b) = await open("dev", ["dev": name]); defer { r.end(); Browser.readingTime = 0 }; let script = "update empty set word = 'x' where id = 1;\nupdate empty set word = 'y' where id = 2"
        await run(r, b, script); await go(r, b, "empty"); change(b, at(b, "1"), "word", "better"); while b.sql != script, b.earlier() != nil {}; Browser.readingTime = 0.7; b.run(); await settled(r, b)
        b.save(); await settled(r, b); #expect(b.unsaved == 1 && b.problem == nil, "\(waits(b)), \(said(b))"); await r.pause(0.8); b.save(); await settled(r, b); #expect(sql(name, "select word from empty where id = 1") == "better", "\(said(b))")
    }

    // MARK: At random

    private static let logged = """
    create table notes (id int primary key, a text, b text); insert into notes select i, 'a' || i, 'b' || i from generate_series(1, 6) i; create table kid (id int primary key, w text); insert into kid select i, 'w' || i from generate_series(1, 4) i;
    create schema shadow; create table shadow.notes (like notes including all); create table shadow.kid (like kid including all);
    """
    /// Someone works with the line and the history, calmly: they wait for each answer. Whatever is saved has to be what psql makes of the same text, and nothing they have entered may get lost.
    private func linePlay(_ seed: Int, steps: Int = 45) async -> [String] {
        var luck = Luck(seed); let name = own(Self.logged), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes")
        var trace: [String] = [], wrong: [String] = [], n = 0, entered: [String: String] = [:], edits = false
        func there(_ schema: String = "public") -> String { sql(name, "select (select coalesce(string_agg(concat_ws('|', id, coalesce(a, '-'), coalesce(b, '-')), ' ' order by id, a, b), '') from \(schema).notes) || ' / ' || (select coalesce(string_agg(id || w, ' ' order by id), '') from \(schema).kid)") }
        func shadow(_ text: String) -> String { _ = sql(name, "delete from shadow.notes; delete from shadow.kid; insert into shadow.notes select * from notes; insert into shadow.kid select * from kid"); _ = sql(name, "set search_path = shadow, public; begin; \(text)\n; commit"); return there("shadow") }
        func isHere() -> Bool { b.page.table?.name == "notes" && b.page.look != nil && !b.page.rows.isEmpty }
        func value(_ i: Int, _ c: String) -> String { (b.page.rows[i][place(b, i, c).column]) ?? "" }
        /// Where everything is that someone has entered.
        func everything() -> String { b.waiting.map(\.sql).joined() + b.sql + b.history.map(\.text).joined() + there() }
        func forget() { entered = entered.filter { everything().contains("'\($0.value)'") && b.waiting.map(\.sql).joined().contains("'\($0.value)'") } }
        func save(_ isReturn: Bool) async -> String {
            let isQuestion = b.problem?.question != nil, line = b.sql, before = there(), own = b.waiting.map(\.sql).joined(separator: ";\n"), isRecalled = b.isRecalled, left = b.unsaved
            let isAbout = b.savesFromLine || line.contains("update notes") || line.contains("delete from notes") || line.contains("insert into notes"), expected = shadow(isReturn || isAbout ? line : own), all = shadow(own), old = b.problem?.text
            if isReturn { b.run() } else { b.save() }; await settled(r, b); let now = there()
            if now != before, now != expected, !(isQuestion && now == all) { wrong.append("\(isReturn ? "Return" : "⌘S")\(isQuestion ? " (yes)" : "")\(isRecalled ? " (recalled)" : "") on “\(line)” (waiting: \(own)) made of \(before) → \(now), and psql makes of it \(expected)") }
            if now == before, expected != before, b.problem == nil, b.remark == nil, left > 0 { wrong.append("nothing was said about “\(line)”, before: \(old ?? "nothing")") }
            if now != before { edits = false }
            entered = entered.filter { !now.contains($0.value) }
            return "\(isReturn ? "Return" : "⌘S")\(isQuestion ? " (yes)" : "") on “\(line.replacingOccurrences(of: "\n", with: " "))”"
        }
        for step in 0..<steps where wrong.isEmpty {
            var what = ""; let isAbout = b.showsChanges || edits && b.savesFromLine && !b.isRecalled, texts = SQLText(b.sql).statements.map(\.text)
            switch Int.random(in: 0..<100, using: &luck) {
            case 0..<18 where isHere():
                let i = Int.random(in: 0..<b.page.rows.count, using: &luck), c = ["a", "b"].randomElement(using: &luck)!; n += 1; let v = ["M\(n)", "M\(n) it''s", "M\(n);--x", "M\(n)é\\", "M\(n) /*"].randomElement(using: &luck)!.replacingOccurrences(of: "''", with: "'"); if b.going.contains(i) { continue }
                what = "\(value(i, "id")).\(c) = \(v)"; change(b, i, c, v); entered["\(value(i, "id")).\(c)"] = "M\(n)"; edits = false; if !b.waiting.map(\.sql).joined().contains("M\(n)") { wrong.append("\(what) doesn't wait") }
            case 18..<23 where isHere(): let i = Int.random(in: 0..<b.page.rows.count, using: &luck), id = value(i, "id"); what = "delete \(id)"; b.deleteRows(i...i); entered = entered.filter { !$0.key.hasPrefix(id + ".") }; edits = false
            case 23..<26 where isHere(): let i = Int.random(in: 0..<b.page.rows.count, using: &luck); n += 1; what = "copy \(value(i, "id")) as \(100 + n)"; b.duplicateRow(i); let old = b.sql; b.sql = old.replacingOccurrences(of: "insert into notes (a, b) values (", with: "insert into notes (id, a, b) values (\(100 + n), "); edits = b.sql != old
            case 26..<40 where isAbout && b.problem?.question == nil:
                guard let at = b.sql.range(of: "'M[0-9]+[^']*'", options: .regularExpression) else { continue }; n += 1; let old = String(b.sql[at]); what = "in the line, \(old) → M\(n)"; if b.sql[..<at.lowerBound].contains("/*"), !b.sql[..<at.lowerBound].contains("*/") { continue }; b.sql = b.sql.replacingCharacters(in: at, with: "'M\(n)'"); edits = true; if let k = entered.first(where: { old.hasPrefix("'" + $0.value) && !old.dropFirst($0.value.count + 1).first!.isNumber })?.key { entered[k] = "M\(n)" }
            case 40..<44 where isAbout && texts.count > 1 && b.problem?.question == nil: let i = Int.random(in: 0..<texts.count, using: &luck); var t = texts; let gone = t.remove(at: i); what = "take “\(gone)” out of the line"; b.sql = t.joined(separator: ";\n"); edits = true; entered = entered.filter { (b.waiting.map(\.sql).joined() + b.sql).contains("'" + $0.value) }
            case 44..<46 where isAbout && texts.count > 1 && b.problem?.question == nil: let i = Int.random(in: 0..<texts.count, using: &luck); var t = texts; t[i] = "/* \(t[i].replacingOccurrences(of: "/*", with: "").replacingOccurrences(of: "*/", with: "")) */"; if b.sql.contains("/*") { continue }; what = "comment out \(i)"; b.sql = t.enumerated().map { $0.offset == i ? $0.element : $0.element + ";" }.joined(separator: "\n"); edits = true
            case 46..<48 where isAbout && b.problem?.question == nil: what = "write it differently"; b.sql = b.sql.replacingOccurrences(of: "update notes set", with: "UPDATE  notes\n  SET").replacingOccurrences(of: " where id = ", with: "\nwhere id="); edits = true
            case 48..<51 where b.problem?.question == nil: what = "type a select"; if b.isDraft, !b.isRecalled { continue }; b.sql = "select \(n) as x"
            case 51..<60 where b.problem?.question == nil: let k = Int.random(in: 1...4, using: &luck); what = "↑ \(k)"; for _ in 0..<k { b.earlier() }; if Bool.random(using: &luck) { b.later(); what += " ↓" }; what += " “\(b.sql.prefix(60).replacingOccurrences(of: "\n", with: " "))”"
            case 60..<66: what = "Esc"; b.takeBackLast(); forget(); edits = false
            case 66..<80: if b.sql.allSatisfy(\.isWhitespace) || !b.sql.hasPrefix("select") && !isHere() { continue }; what = await save(false)
            case 80..<84: let read = SQLText(b.sql).statements; if read.count > 1, !b.savesFromLine { continue }; if b.problem?.question == nil || b.savesFromLine { what = await save(true) } else { continue }
            case 84..<89: let t = ["kid", "users", "notes"].randomElement(using: &luck)!; what = "go to \(t)"; await go(r, b, t); edits = false
            case 89..<91: what = "back"; b.goBack(); await settled(r, b); edits = false
            case 91..<92: what = "sort"; b.sort(by: "id"); await settled(r, b); edits = false
            case 92..<96: n += 1; let id = Int.random(in: 1...6, using: &luck); what = "they change \(id).a to T\(n)"; _ = sql(name, "update notes set a = 'T\(n)' where id = \(id)")
            case 96..<97: what = "the connection breaks off"; cut(name)
            case 97..<99 where b.remark?.button == "Put Back": what = "Put Back"; b.act(); await settled(r, b); entered = entered.filter { b.waiting.map(\.sql).joined().contains($0.value) }
            default: continue
            }
            trace.append("\(step). \(what)  [\(b.waiting.map(\.sql).joined(separator: "; ")) | \(b.sql.prefix(160).replacingOccurrences(of: "\n", with: " ")) | \(said(b))]")
            if !b.isRecalled { let all = everything(); for (k, v) in entered where !all.contains("'" + v) && !all.contains("|" + v) { wrong.append("\(k) = \(v) is nowhere any more") } }
        }
        if ProcessInfo.processInfo.environment["LINGER_TRACE"] != nil { print("TRACE \(seed):\n  " + trace.joined(separator: "\n  ")) }
        return wrong.isEmpty ? [] : wrong + trace
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGER_SEEDS"] != nil)) func linePlays() async {
        var bad = 0; for seed in Self.seeds(1) { let wrong = await linePlay(seed); if !wrong.isEmpty { bad += 1; print("PLAY \(seed):", wrong.joined(separator: "\n  ")) }; if bad > 5 { break } }; print("PLAYS bad:", bad); #expect(bad == 0)
    }

    private static let slowed = """
    create table notes (id int primary key, a text, b text); insert into notes select i, 'a' || i, 'b' || i from generate_series(1, 5) i; create table kid (id int primary key, w text); insert into kid values (1, 'w');
    create table seen (n serial, v text); create function keep() returns trigger language plpgsql as $$ begin insert into public.seen (v) values (new.a), (new.b); return new; end $$; create trigger keep after insert or update on notes for each row execute function keep();
    create function slow() returns trigger language plpgsql as $$ begin if current_setting('application_name') = 'Linger' then perform pg_sleep(random() * 0.1); end if; return coalesce(new, old); end $$; create trigger slow before insert or update or delete on notes for each row execute function slow();
    """
    /// Nobody waits for an answer. Whatever is written in the line or in the rows while something is on its way has to be somewhere, and only what stood there at some ⌘S may be saved.
    private func hurryPlay(_ seed: Int, steps: Int = 60) async -> [String] {
        var luck = Luck(seed); let name = own(Self.slowed), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes")
        var trace: [String] = [], wrong: [String] = [], n = 0, entered: [String: String] = [:], meant: Set<String> = []
        func tokens(_ t: String) -> Set<String> { Set(t.matches(of: /M[0-9]+/).map { String($0.output) }) }
        func stored() -> Set<String> { tokens(sql(name, "select string_agg(v, ' ') from seen")) }
        func held() -> Set<String> { tokens(b.waiting.map(\.sql).joined(separator: " ") + " " + b.sql + " " + b.history.map(\.text).joined(separator: " ")) }
        func isHere() -> Bool { b.page.table?.name == "notes" && b.page.look != nil && !b.page.rows.isEmpty }
        func isAbout() -> Bool { b.sql.contains("notes set") && !b.isRecalled }
        for step in 0..<steps where wrong.isEmpty {
            var what = ""
            switch Int.random(in: 0..<100, using: &luck) {
            case 0..<24 where isHere(): let i = Int.random(in: 0..<b.page.rows.count, using: &luck), c = ["a", "b"].randomElement(using: &luck)!, id = b.page.rows[i][place(b, i, "id").column]!; n += 1; what = "\(id).\(c) = M\(n)"; change(b, i, c, "M\(n)"); entered["\(id).\(c)"] = "M\(n)"
            case 24..<44 where isAbout():
                let all = b.sql.matches(of: /'M[0-9]+'/); guard let m = all.randomElement(using: &luck) else { continue }; n += 1; let old = String(m.output.dropFirst().dropLast()); what = "in the line, \(old) → M\(n)"; b.sql = b.sql.replacingCharacters(in: m.range, with: "'M\(n)'")
                for (k, v) in entered where v == old { entered[k] = "M\(n)" }
            case 44..<66: let isQuestion = b.problem?.question != nil; meant.formUnion(tokens(isAbout() ? b.sql : b.waiting.map(\.sql).joined(separator: " "))); what = "⌘S\(isQuestion ? " (yes)" : "")"; b.save()
            case 66..<71:
                let q = b.problem?.question, about = tokens(q?.about.map(\.sql).joined() ?? ""), before = stored().union(held()); what = "Esc\(q == nil ? "" : " (no)")"; b.takeBackLast(); let gone = before.subtracting(stored().union(held())).intersection(Set(entered.values))
                if q == nil ? gone.count > 1 : !gone.isSubset(of: about) { wrong.append("\(what) has thrown away \(gone.sorted())") }; entered = entered.filter { !gone.contains($0.value) }
            case 71..<86: n += 1; let id = Int.random(in: 1...5, using: &luck), c = ["a", "b"].randomElement(using: &luck)!; what = "they change \(id).\(c) to T\(n)"; _ = sql(name, "update notes set \(c) = 'T\(n)' where id = \(id)")
            case 86..<91: let t = isHere() ? "kid" : "notes"; what = "go to \(t)"; b.go(to: b.catalog!.find(schema: nil, name: t)!)
            case 91..<93: what = "the connection breaks off"; cut(name)
            default: what = "wait"; await settled(r, b)
            }
            if what.isEmpty { continue }
            await r.pause(Double.random(in: 0...0.07, using: &luck)); trace.append("\(step). \(what)  [\(b.isSaving ? "saving " : "")\(b.waiting.map(\.sql).joined(separator: "; ")) | \(b.sql.prefix(200).replacingOccurrences(of: "\n", with: " ")) | \(said(b))]")
            let hold = held(), there = stored(); for (k, v) in entered where !hold.contains(v) && !there.contains(v) { wrong.append("\(k) = \(v) is nowhere any more") }
            let odd = there.subtracting(meant); if !odd.isEmpty { wrong.append("\(odd.sorted()) has been saved, and nobody meant that") }
        }
        // In the end, everything is saved, and then it is there.
        await settled(r, b); var m = 0; if wrong.isEmpty { b.sql += " "; while b.unsaved > 0, m < 30 { b.save(); await settled(r, b); trace.append("end. ⌘S [\(b.waiting.map(\.sql).joined(separator: "; ")) | \(said(b))]"); m += 1 }; let there = stored(), last = b.history.map(\.text).joined(); if b.unsaved > 0 { wrong.append("\(b.unsaved) can't be saved") }; for (k, v) in entered where !there.contains(v) && !last.contains(v) { wrong.append("\(k) = \(v) was never saved") } }
        if ProcessInfo.processInfo.environment["LINGER_TRACE"] != nil { print("TRACE \(seed):\n  " + trace.joined(separator: "\n  ")) }
        return wrong.isEmpty ? [] : wrong + trace
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGER_SEEDS"] != nil)) func hurryPlays() async {
        var bad = 0; for seed in Self.seeds(1) { let wrong = await hurryPlay(seed); if !wrong.isEmpty { bad += 1; print("PLAY \(seed):", wrong.joined(separator: "\n  ")) }; if bad > 4 { break } }; print("PLAYS bad:", bad); #expect(bad == 0)
    }
}
