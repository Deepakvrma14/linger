import AppKit
import LingerCore
import Testing
@testable import Linger

/// The same text can be another day, once someone has set for the connection how dates are written. What waits means what it meant when it was changed.
extension Windows.BrowserTests {
    private func said(_ b: Browser) -> String { "it says: " + [b.problem?.text, b.problem?.hint, b.remark?.text, b.remark?.button].compactMap(\.self).joined(separator: " / ") }
    private func at(_ b: Browser, _ id: String, _ key: String = "id") -> Int { column(b, key).firstIndex(of: id) ?? 0 }
    private func sql(_ name: String, _ text: String) -> String { LivePostgres.psql(name, text) }
    private func save(_ r: Rig, _ b: Browser) async { b.save(); await settled(r, b) }
    /// Each of these days is the other one when the month comes first.
    private static let shifts = "create table shift (day date primary key, who text, until timestamptz); insert into shift values ('2026-02-01', null, '2026-02-01 09:00+00'), ('2026-01-02', null, '2026-01-02 09:00+00')"
    private static let tasks = "create table task (id int primary key, name text, due date, at timestamptz); insert into task values (1, 'a', '2026-02-01', '2026-12-17 09:00+00'), (2, 'b', '2026-01-02', '2026-12-17 10:00+00'), (3, 'c', null, null)"
    private func tasks(_ name: String) -> String { sql(name, "select string_agg(concat_ws(' ', id, name, due, extract(epoch from at)::bigint - 1797498000), ', ' order by id) from task") }
    private func shifts(_ name: String) -> String { sql(name, "select string_agg(concat_ws(' ', to_char(day, 'YYYY-MM-DD'), who), ', ' order by day) from shift") }

    @Test func aKeyMeansTheDayItMeant() async {
        let name = own(Self.shifts), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await run(r, b, "set datestyle to 'SQL, DMY'"); await go(r, b, "shift"); change(b, at(b, "01/02/2026", "day"), "who", "Mine"); await run(r, b, "reset datestyle"); #expect(b.unsaved == 1); await save(r, b)
        #expect(shifts(name) == "2026-01-02, 2026-02-01 Mine" && b.unsaved == 0, "\(shifts(name)), \(said(b))")
        // The way back, too.
        #expect(b.remark?.button == "Put Back"); b.act(); await settled(r, b); #expect(shifts(name) == "2026-01-02, 2026-02-01", "\(shifts(name)), \(said(b))")
    }
    @Test func aRowThatGoesIsTheOneThatWasMeant() async {
        let name = own(Self.shifts), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "shift"); let i = at(b, "2026-02-01", "day"); await run(r, b, "set datestyle to 'SQL, DMY'"); #expect(column(b, "day")[i] == "01/02/2026", "\(column(b, "day"))"); b.deleteRows(i...i); await run(r, b, "set datestyle to 'SQL, MDY'"); #expect(b.unsaved == 1 && b.going.isEmpty, "01/02/2026 is another day on screen by now: \(b.going)")
        await save(r, b); #expect(shifts(name) == "2026-01-02", "\(shifts(name)), \(said(b))")
    }
    /// What someone has typed means what it meant on the page they were looking at.
    @Test func aValueMeansTheDayItMeant() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await run(r, b, "set datestyle to 'SQL, DMY'; set timezone to 'Asia/Kolkata'"); await go(r, b, "task"); change(b, at(b, "3"), "due", "03/04/2026"); change(b, at(b, "3"), "at", "17/12/2026 14:30"); await run(r, b, "reset datestyle; reset timezone"); await save(r, b)
        #expect(tasks(name) == "1 a 2026-02-01 0, 2 b 2026-01-02 3600, 3 c 2026-04-03 0" && b.unsaved == 0, "\(tasks(name)), \(said(b))")
    }
    /// Nobody has changed the row. It only looks different.
    @Test func anotherTimeZoneIsNobodyElse() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "task"); b.deleteRows(at(b, "1")...at(b, "1")); await run(r, b, "set timezone to 'Asia/Kolkata'"); #expect(b.going == [at(b, "1")], "it is still clear which row that is"); await save(r, b); #expect(b.problem == nil && count(name, "task") == "2", "\(said(b))")
        // And when someone has, it is said, and it can still be deleted.
        b.deleteRows(at(b, "2")...at(b, "2")); await run(r, b, "reset timezone"); _ = sql(name, "update task set name = 'Theirs' where id = 2"); await save(r, b); #expect(b.problem?.text == "Someone has changed name meanwhile. It is “Theirs” now.", "\(said(b))"); await save(r, b); #expect(b.problem == nil && count(name, "task") == "1", "\(said(b))")
    }
    /// The rows on screen are written like everything else.
    @Test func whatIsOnScreenIsReadAgain() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "task"); let i = at(b, "1"); #expect(column(b, "at")[i] == "2026-12-17 09:00:00+00"); await run(r, b, "set timezone to 'Asia/Kolkata'"); #expect(column(b, "at")[i] == "2026-12-17 14:30:00+05:30" && b.problem == nil, "\(column(b, "at")), \(said(b))")
        await go(r, b, "users"); await run(r, b, "reset timezone"); b.goBack(); await settled(r, b); if b.page.table?.name != "task" { b.goBack(); await settled(r, b) }; #expect(b.page.table?.name == "task" && column(b, "at")[i] == "2026-12-17 09:00:00+00", "\(b.page.sql), \(b.page.table?.name == "task" ? column(b, "at") : [])")
        await run(r, b, "select id, at from task order by id"); #expect(column(b, "at")[0] == "2026-12-17 09:00:00+00"); b.sql = "set timezone to 'Asia/Tokyo'"; b.run(); await settled(r, b); #expect(b.page.columns.isEmpty || column(b, "at")[0] == "2026-12-17 18:00:00+09", "\(b.page.rows)")
    }
    /// Two ways of writing in one list can't be told apart afterwards.
    @Test func twoWaysOfWritingDontMix() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; let grid = r.main.browserView.grid
        await go(r, b, "task"); change(b, at(b, "3"), "due", "2026-04-03"); await run(r, b, "set datestyle to 'SQL, DMY'"); let i = at(b, "1"), before = b.waiting.map(\.sql)
        change(b, i, "due", "05/06/2026"); b.deleteRows(i...i); b.duplicateRow(i); change(b, i, "name", "x"); #expect(b.waiting.map(\.sql) == before, "\(b.waiting.map(\.sql))"); b.page.cursor = place(b, i, "due"); _ = await r.wait { grid.page === b.page }; grid.edit()
        #expect(grid.editor == nil && b.remark?.text == "Dates are written differently here than in what waits. Save that first, or take it back.", "\(said(b))")
        await save(r, b); #expect(tasks(name) == "1 a 2026-02-01 0, 2 b 2026-01-02 3600, 3 c 2026-04-03" && b.unsaved == 0, "\(tasks(name)), \(said(b))")
        change(b, i, "due", "05/06/2026"); await save(r, b); #expect(tasks(name) == "1 a 2026-06-05 0, 2 b 2026-01-02 3600, 3 c 2026-04-03", "\(tasks(name)), \(said(b))")
    }
    /// A name is a name, however dates are written.
    @Test func whatHasNoDatesInItGoesWithAnything() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "task"); change(b, at(b, "1"), "name", "x"); await run(r, b, "set datestyle to 'SQL, DMY'"); change(b, at(b, "1"), "due", "05/06/2026"); change(b, at(b, "2"), "name", "y"); #expect(b.unsaved == 3, "\(said(b))"); await run(r, b, "reset datestyle")
        await save(r, b); #expect(tasks(name) == "1 x 2026-06-05 0, 2 y 2026-01-02 3600, 3 c" && b.unsaved == 0, "\(tasks(name)), \(said(b))")
    }
    /// What has been taken back by hand can come back with ⌘Z, and then it means what it meant.
    @Test func aStepBackCountsToo() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await run(r, b, "set datestyle to 'SQL, DMY'"); await go(r, b, "task"); change(b, at(b, "1"), "name", "x"); change(b, at(b, "1"), "due", "05/06/2026"); b.leave([b.cell(place(b, at(b, "1"), "due"))!]); #expect(b.unsaved == 1)
        await run(r, b, "reset datestyle"); b.takeBackLast(); #expect(b.unsaved == 2); await save(r, b); #expect(tasks(name).hasPrefix("1 x 2026-06-05 0, 2 b 2026-01-02"), "\(tasks(name)), \(said(b))")
    }
    /// What has been set back by hand doesn't wait any more, so it is in nobody's way.
    @Test func nothingIsRefusedWhenNothingWaits() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "task"); change(b, at(b, "1"), "due", "2026-07-08"); change(b, at(b, "1"), "due", "2026-02-01"); change(b, at(b, "2"), "name", "x"); await save(r, b); #expect(b.unsaved == 0); await run(r, b, "set datestyle to 'SQL, DMY'"); change(b, at(b, "2"), "due", "05/06/2026"); #expect(b.unsaved == 1, "\(said(b))")
        b.takeBackLast(); b.takeBackLast(); #expect(b.unsaved == 0, "\(b.sql)"); change(b, at(b, "2"), "due", "05/06/2026"); await save(r, b); #expect(tasks(name).hasPrefix("1 a 2026-02-01 0, 2 x 2026-06-05"), "\(tasks(name)), \(said(b))")
    }
    /// In someone's own transaction, everything is afterwards as they have set it.
    @Test func whatIsSetStaysSet() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; func style() async -> String? { await run(r, b, "show datestyle"); return b.page.rows.first?.first ?? nil }
        await go(r, b, "task"); change(b, at(b, "3"), "due", "2026-04-03"); await run(r, b, "set datestyle to 'SQL, DMY'"); await run(r, b, "begin"); await save(r, b); #expect(b.unsaved == 0 && b.isInTransaction, "\(said(b))")
        #expect(await style() == "SQL, DMY"); await run(r, b, "update task set due = '05/06/2026' where id = 1"); await run(r, b, "commit"); #expect(await style() == "SQL, DMY"); #expect(tasks(name) == "1 a 2026-06-05 0, 2 b 2026-01-02 3600, 3 c 2026-04-03", "\(tasks(name)), \(said(b))")
        await go(r, b, "task"); change(b, at(b, "2"), "due", "07/08/2026"); await run(r, b, "set datestyle to 'ISO, MDY'"); await save(r, b); #expect(await style() == "ISO, MDY"); #expect(tasks(name) == "1 a 2026-06-05 0, 2 b 2026-08-07 3600, 3 c 2026-04-03", "\(tasks(name)), \(said(b))")
    }
    /// What was set is gone with the connection, and nobody has said so.
    @Test func aConnectionThatBrokeOffWritesDifferently() async {
        let name = own(Self.shifts), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await run(r, b, "set datestyle to 'SQL, DMY'"); await go(r, b, "shift"); change(b, at(b, "01/02/2026", "day"), "who", "Mine"); cut(name); await save(r, b); #expect(shifts(name) == "2026-01-02, 2026-02-01" && b.unsaved == 1, "\(shifts(name)), \(said(b))")
        await save(r, b); #expect(shifts(name) == "2026-01-02, 2026-02-01 Mine" && b.unsaved == 0, "\(shifts(name)), \(said(b))"); #expect(column(b, "day").contains("2026-02-01"), "\(column(b, "day"))")
        change(b, at(b, "2026-02-01", "day"), "who", "Two"); await save(r, b); await run(r, b, "set datestyle to 'SQL, DMY'"); change(b, at(b, "01/02/2026", "day"), "who", "Three"); await save(r, b); cut(name); b.act(); await settled(r, b); #expect(b.remark?.button == "Put Back" && column(b, "day").contains("2026-02-01"), "\(said(b))")
        // The same value again is no change. The way back is still about the day it was about.
        change(b, 0, "who", column(b, "who")[0]); #expect(b.unsaved == 0 && b.remark?.button == "Put Back"); b.act(); await settled(r, b)
        #expect(shifts(name) == "2026-01-02, 2026-02-01 Two", "\(shifts(name)), \(said(b))")
    }
    /// In the line, it is written as it was when it was changed. Whatever isn't just that is run as it stands there, and would be about another day.
    @Test func theLineIsNotRunForAnotherDay() async {
        let name = own(Self.shifts), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await run(r, b, "set datestyle to 'SQL, DMY'"); await go(r, b, "shift"); change(b, at(b, "01/02/2026", "day"), "who", "Mine"); await run(r, b, "reset datestyle"); change(b, 0, "who", "y"); b.takeBack()
        await run(r, b, "set datestyle to 'SQL, DMY'"); await go(r, b, "shift"); change(b, at(b, "01/02/2026", "day"), "who", "Mine"); let line = b.sql; #expect(line.contains("01/02/2026")); await run(r, b, "reset datestyle"); b.showHidden(); await settled(r, b)
        #expect(b.page.table?.name == "shift" && b.page.rows.count == 2, "the server would look for another day: \(b.page.sql)"); let typed = line.replacingOccurrences(of: "'Mine'", with: "upper('mine')")
        b.sql = typed; b.run(); await settled(r, b); #expect(shifts(name) == "2026-01-02, 2026-02-01" && b.problem?.text == "Dates are written differently by now, so this could be about other rows.", "\(typed) → \(shifts(name)), \(said(b))"); #expect(b.unsaved == 1)
        // Whoever sets it as it was means that.
        b.sql = "set datestyle to 'SQL, DMY'; " + typed; b.run(); await settled(r, b); #expect(shifts(name) == "2026-01-02, 2026-02-01 MINE", "\(shifts(name)), \(said(b))")
    }
    /// The same with a connection that has only just been opened.
    @Test func norWithANewConnection() async {
        let name = own(Self.shifts), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await run(r, b, "set datestyle to 'SQL, DMY'"); await go(r, b, "shift"); change(b, at(b, "01/02/2026", "day"), "who", "Mine"); let typed = b.sql.replacingOccurrences(of: "'Mine'", with: "upper('mine')"); cut(name)
        for _ in 0..<3 { b.sql = typed; b.run(); await settled(r, b); #expect(shifts(name) == "2026-01-02, 2026-02-01", "\(shifts(name)), \(said(b))") }; #expect(b.unsaved == 1); b.takeBackLast(); await save(r, b); #expect(shifts(name) == "2026-01-02, 2026-02-01 Mine", "\(shifts(name)), \(said(b))")
    }
    /// In this database, the month comes first. So a text on screen can be that of another row.
    @Test func theRowOnScreenIsNotAnotherOne() async {
        let name = own(Self.shifts); _ = sql("postgres", "alter database \(name) set datestyle = 'SQL, MDY'"); let (r, b) = await open("dev", ["dev": name]); defer { r.end() }; let grid = r.main.browserView.grid
        await run(r, b, "set datestyle to 'SQL, DMY'"); await go(r, b, "shift"); b.deleteRows(at(b, "01/02/2026", "day")...at(b, "01/02/2026", "day")); await run(r, b, "reset datestyle"); #expect(b.going.isEmpty); b.page.cursor = nil; _ = sql(name, "update shift set who = 'Theirs' where day = '2026-02-01'"); await save(r, b)
        #expect(b.problem?.text == "Someone has changed who meanwhile. It is “Theirs” now." && b.page.cursor == nil, "the question is about \(b.page.cursor.map { column(b, "day")[$0.row] ?? "" } ?? "nothing on screen"), \(said(b))"); b.takeBackLast(); #expect(b.unsaved == 0)
        // A cell is open while the rows are read again, with a connection in which nothing is set.
        await run(r, b, "set datestyle to 'SQL, DMY'"); await go(r, b, "shift"); b.page.cursor = place(b, at(b, "01/02/2026", "day"), "who"); _ = await r.wait { grid.page === b.page }; grid.edit(); #expect(grid.editor != nil); grid.editor?.text = "Mine"; cut(name); b.reload(); await settled(r, b); b.reload(); await settled(r, b)
        #expect(await r.wait { grid.editor == nil } && column(b, "day").contains("02/01/2026"), "\(column(b, "day"))"); await save(r, b); #expect(shifts(name) == "2026-01-02, 2026-02-01 Mine", "\(shifts(name)), \(said(b))")
    }
    /// What is typed in the line is written like what is on screen.
    @Test func aDayInTheLineIsWrittenLikeThoseOnScreen() async {
        let name = own(Self.tasks + "; create function slowly() returns trigger language plpgsql as 'begin perform pg_sleep(0.5); return new; end'; create trigger s before update on task for each row when (new.name = 'slow') execute function slowly()"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "task"); change(b, at(b, "1"), "name", "x"); await run(r, b, "set datestyle to 'SQL, DMY'"); #expect(b.sql == "update task set name = 'x' where id = 1", "\(b.sql)"); b.sql = "update task set name = 'y', due = '05/06/2026' where id = 1"
        await save(r, b); if b.problem?.question != nil { await save(r, b) }; #expect(tasks(name) == "1 y 2026-06-05 0, 2 b 2026-01-02 3600, 3 c", "\(tasks(name)), \(said(b))")
        // While something is being saved, too.
        await run(r, b, "reset datestyle"); change(b, at(b, "2"), "name", "slow"); await run(r, b, "set datestyle to 'SQL, DMY'"); let line = b.sql; b.save(); await r.pause(0.2); #expect(b.isSaving); b.sql = line.replacingOccurrences(of: " where", with: ", due = '07/08/2026' where"); await settled(r, b); #expect(b.unsaved == 1, "\(said(b))")
        await save(r, b); if b.problem?.question != nil { await save(r, b) }; #expect(tasks(name) == "1 y 2026-06-05 0, 2 slow 2026-08-07 3600, 3 c", "\(tasks(name)), \(said(b))")
    }
    // MARK: In the line

    private static let times = "create table task (id int primary key, name text, due date, at timestamptz); insert into task values (1, 'a', '2026-02-01', '2026-12-17 09:00+00'), (2, 'b', '2026-01-02', '2026-12-17 10:00+00'), (3, 'c', null, null)"
    /// What waits says it in one way, and the rows on screen in another. Nobody can tell which one somebody means who writes another day there.
    @Test func aDayInTheLineIsNotAnotherDay() async {
        let name = own(Self.times), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; func due() -> String { sql(name, "select name || ' ' || to_char(due, 'YYYY-MM-DD') from task where id = 3") }
        await go(r, b, "task"); change(b, at(b, "3"), "due", "2026-04-03"); await run(r, b, "set datestyle to 'SQL, DMY'"); #expect(column(b, "due")[at(b, "1")] == "01/02/2026"); let old = b.sql, typed = old.replacingOccurrences(of: "2026-04-03", with: "05/06/2026"); b.sql = typed; await save(r, b)
        #expect(due() == "" && b.sql == typed && b.problem?.text == "Dates are written differently here than in what waits." && b.problem?.hint == "Press Esc to go back to what waits, and save that first.", "\(due()), \(said(b))")
        b.takeBackLast(); #expect(b.sql == old && b.history.first?.text == typed, "\(b.sql)")
        // Whoever goes elsewhere finds it with ↑. And another change doesn't make it count either.
        b.sql = typed + " "; await go(r, b, "users"); #expect(b.waiting.map(\.sql) == [old] && b.history.first?.text == typed, "\(b.waiting.map(\.sql))"); await go(r, b, "task"); await save(r, b); #expect(due() == "c 2026-04-03" && b.unsaved == 0, "\(due()), \(said(b))")
        // Anything else in it can be put right, because the day is the same one.
        await run(r, b, "reset datestyle"); change(b, at(b, "3"), "due", "2026-04-05"); await run(r, b, "set datestyle to 'SQL, DMY'"); #expect(b.sql == "update task set due = '2026-04-05' where id = 3", "\(b.sql)")
        b.sql = b.sql.replacingOccurrences(of: "set due", with: "set name = 'new', due"); await save(r, b); #expect(due() == "new 2026-04-05" && b.unsaved == 0, "\(due()), \(said(b))")
    }
    @Test func aTimeInTheLineIsNotAnotherTime() async {
        let name = own(Self.times), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; func time() -> String { sql(name, "select to_char(at at time zone 'UTC', 'HH24:MI') from task where id = 3") }
        await go(r, b, "task"); change(b, at(b, "3"), "at", "2026-12-18 10:00"); await run(r, b, "set timezone to 'Asia/Kolkata'"); #expect(column(b, "at")[at(b, "1")] == "2026-12-17 14:30:00+05:30"); b.sql = b.sql.replacingOccurrences(of: "10:00", with: "16:30"); await save(r, b); #expect(time() == "" && b.unsaved == 1, "\(time()), \(said(b))")
        b.takeBackLast(); await save(r, b); #expect(time() == "10:00", "\(said(b))")
        // What is written while it is being saved comes after it, and then it is about the rows as they are by then.
        change(b, at(b, "3"), "at", "2026-12-18 18:00"); await run(r, b, "reset timezone"); let other = Task.detached { LivePostgres.psql(name, "begin; update task set name = 'x' where id = 3; select pg_sleep(0.8); commit") }; await r.pause(0.3); b.save(); await r.pause(0.2); #expect(b.isSaving)
        let typed = b.sql.replacingOccurrences(of: "18:00", with: "09:00"); b.sql = typed; _ = await other.value; await settled(r, b); #expect(time() == "12:30" && b.unsaved == 0 && b.sql == typed, "18:00 in Kolkata: \(time()), \(b.sql), \(said(b))"); b.run(); await settled(r, b); #expect(time() == "09:00", "\(time()), \(said(b))")
    }
    /// The day is put right in the line, and then they go elsewhere. That can't be taken, and they are told so.
    @Test(arguments: ["another table", "back"]) func aDayPutRightIsNotLeftBehindUnseen(how: String) async {
        let name = own(Self.times), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        if how == "back" { await go(r, b, "users") }; await go(r, b, "task"); change(b, at(b, "3"), "due", "2026-04-03"); await run(r, b, "set datestyle to 'SQL, DMY'"); let old = b.sql, typed = old.replacingOccurrences(of: "2026-04-03", with: "05/06/2026"); b.sql = typed
        if how == "back" { b.goBack() } else { await go(r, b, "users") }; await settled(r, b)
        #expect(b.problem?.text == "What was written above the rows hasn’t been taken: dates are written differently there than in what waits." && b.history.first?.text == typed && b.waiting.map(\.sql) == [old], "\(said(b)), \(b.waiting.map(\.sql))")
    }
    /// What has been put right next to something that has to be run is taken over. A date there has to be clear, too.
    @Test func aDayNextToSomethingElseIsNotAnotherDay() async {
        let name = own(Self.times), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "task"); change(b, at(b, "3"), "due", "2026-04-03"); await run(r, b, "set datestyle to 'SQL, DMY'"); let typed = b.sql.replacingOccurrences(of: "2026-04-03", with: "05/06/2026") + ";\nupdate task set name = 'x' where id = 1"
        b.sql = typed; b.run(); await settled(r, b); #expect(tasks(name).hasPrefix("1 a ") && b.sql == typed && b.problem?.text == "Dates are written differently here than in what waits." && b.unsaved == 1, "\(tasks(name)), \(said(b))")
    }
    /// The server's own advice is to set how dates are written. That would change nothing for what waits.
    @Test func theAdviceAboutDatesHelps() async {
        let name = own(Self.times), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "task"); change(b, at(b, "3"), "due", "18/12/2026"); await save(r, b); #expect(b.problem?.text.contains("18/12/2026") == true && b.problem?.hint == "Write it like 2026-12-31. Nothing has been saved.", "\(said(b))")
        change(b, at(b, "3"), "due", "2026-12-18"); await save(r, b); #expect(sql(name, "select due from task where id = 3") == "2026-12-18" && b.unsaved == 0, "\(said(b))"); await run(r, b, "set datestyle to 'SQL, DMY'"); change(b, at(b, "3"), "due", "12/18/2026"); await save(r, b); #expect(b.problem?.hint == "Write it like 2026-12-31. Nothing has been saved.", "\(said(b))")
        change(b, at(b, "3"), "due", "2026-12-19"); await save(r, b); #expect(sql(name, "select due from task where id = 3") == "2026-12-19" && column(b, "due")[at(b, "3")] == "19/12/2026", "that is always understood: \(said(b))")
    }
    /// Someone at the server sets it for everyone while this connection is open. It only hears of that with the next answer.
    @Test func whatIsSetAtTheServerDoesNotCountEither() async {
        let server = LivePostgres.another(); defer { server.end() }; server.psql(Self.times); let r = Rig(); defer { r.end() }; Browser.readingTime = 0; r.home.write("config/databases.conf", "[own]\nhost = \(server.folder)\nuser = me\ndatabase = postgres\n")
        r.model.databases.refresh(); let b = r.model.databases.browse("own"); #expect(await r.wait { b.phase == .open }, "\(b.phase)"); await go(r, b, "task"); change(b, at(b, "3"), "due", "04/03/2026"); server.psql("alter system set datestyle = 'ISO, DMY'"); server.psql("select pg_reload_conf()"); await r.pause(0.5); await save(r, b)
        #expect(server.psql("select to_char(due, 'YYYY-MM-DD') from task where id = 3") == "2026-04-03", "the month came first where it was typed: \(said(b))")
    }

    /// The same in someone's own transaction. Afterwards, everything there is as it was just before.
    @Test func whatIsSetAtTheServerDoesNotCountInATransactionEither() async {
        let server = LivePostgres.another(); defer { server.end() }; server.psql(Self.times); let r = Rig(); defer { r.end() }; Browser.readingTime = 0; r.home.write("config/databases.conf", "[own]\nhost = \(server.folder)\nuser = me\ndatabase = postgres\n")
        r.model.databases.refresh(); let b = r.model.databases.browse("own"); #expect(await r.wait { b.phase == .open }, "\(b.phase)"); await go(r, b, "task"); await run(r, b, "begin"); change(b, at(b, "3"), "due", "04/03/2026")
        server.psql("alter system set datestyle = 'ISO, DMY'"); server.psql("select pg_reload_conf()"); await r.pause(0.5); await save(r, b); await run(r, b, "show datestyle"); let style = b.page.rows.first?.first ?? nil; await run(r, b, "commit")
        #expect(server.psql("select to_char(due, 'YYYY-MM-DD') from task where id = 3") == "2026-04-03" && style == "ISO, DMY", "the month came first where it was typed, and the server says \(style ?? "?") afterwards: \(said(b))")
    }

    // MARK: All ways of writing

    /// A copy of a row has the same values, and the way back leads to what was there, however all of it is written.
    /// A few of all 48 ways, and all of them with `LINGER_SEEDS`.
    @Test(arguments: [false, true]) func everyWayOfWritingLeadsBack(isInside: Bool) async {
        let isWhole = ProcessInfo.processInfo.environment["LINGER_SEEDS"] != nil, columns = ["d date", "ts timestamp", "tz timestamptz", "t time", "ttz timetz", "i interval", "dr daterange", "tr tstzrange", "da date[]", "tza timestamptz[]", "ia interval[]"], names = columns.map { String($0.split(separator: " ")[0]) }
        let rows = ["'2026-02-01', '2026-02-01 03:04:05.678901', '2026-11-01 05:30:00+00', '03:04:05.000001', '03:04:05+05:30', '1 year 2 mons -3 days 04:05:06.789', '[2026-02-01,2026-03-04)', '[2026-11-01 05:30+00,2026-11-01 06:30+00]', '{2026-02-01,null,2026-01-02}', '{2026-11-01 06:30+00,2026-11-01 05:30+00}', '{-1 day +02:03:04,1 mon}'",
                    "'0044-03-15 BC', '0044-03-15 01:02:03 BC', '1800-01-01 00:00:00+00', '24:00', '00:00:00-12:34:56', '-1 day +02:03:04', '(,2026-03-04)', '[1800-01-01 00:00+00,infinity)', '{0044-03-15 BC}', '{1800-01-01 00:00+00,infinity,-infinity}', '{-00:00:00.5,-1 year -2 mons}'",
                    "'infinity', '-infinity', '2012-06-01 12:00+00', '00:00', '23:59:59.999999+14', '-1 day -02:03:04', 'empty', '(2012-06-01 12:00+00,2012-06-01 13:00+00)', '{}', '{2012-06-01 12:00+00}', '{}'",
                    "'12026-02-03', '12026-02-03 01:00', '1943-07-01 00:00+00', '12:00', '12:00+00', '-10 mons +3 days -04:05:06', '[1943-07-01,infinity)', '[1943-07-01 00:00+00,1943-07-01 00:00+00]', '{12026-02-03}', '{1943-07-01 00:00+00}', '{00:00:00}'"]
        let name = own("create table kinds (id int generated by default as identity (start with 100) primary key, name text, \(columns.joined(separator: ", "))); insert into kinds (id, name, \(names.joined(separator: ", "))) values \(rows.enumerated().map { "(\($0 + 1), 'r', \($1))" }.joined(separator: ", ")); create table before as select * from kinds"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        let different = "select string_agg(b.id || ': ' || (select string_agg(k.key || ' ' || coalesce(k.value, 'null') || ' instead of ' || coalesce(to_json(b) ->> k.key, 'null'), ', ') from json_each_text(to_json(a)) k where k.key <> 'id' and k.value is distinct from to_json(b) ->> k.key), '; ') from before b left join kinds a on a.name = 'c' || b.id where a is null or (\(names.map { "a." + $0 }.joined(separator: ", "))) is distinct from (\(names.map { "b." + $0 }.joined(separator: ", ")))"
        let styles = ["ISO, MDY", "ISO, DMY", "SQL, DMY", "SQL, MDY", "German, DMY", "Postgres, DMY", "Postgres, MDY", "ISO, YMD"], zones = ["UTC", "Asia/Kolkata", "America/New_York", "Europe/Moscow", "Africa/Monrovia", "<+05:30>-05:30"], spans = ["postgres", "sql_standard", "iso_8601", "postgres_verbose"]; var wrong: [String] = [], n = 0
        for (i, style) in styles.enumerated() { for (j, zone) in zones.enumerated() where isWhole || (i * 6 + j) % 16 == (isInside ? 3 : 11) {
            let span = spans[(i + j) % 4], other = (styles[(i + 3) % 8], zones[(j + 1) % 6], spans[(i + j + 1) % 4]); n += 1
            await run(r, b, "set datestyle to '\(style)'; set timezone to '\(zone)'; set intervalstyle to '\(span)'"); await go(r, b, "kinds"); guard b.page.rows.count == 4 else { wrong.append("\(style), \(zone): \(b.page.rows.count) rows, \(said(b))"); break }
            // A copy of each, saved after it has been set differently.
            for k in 0..<4 { let id = column(b, "id")[k]!; b.duplicateRow(k); b.sql = b.sql.replacingOccurrences(of: "('r', ", with: "('c\(id)', ") }; await go(r, b, "kinds")
            await run(r, b, "\(isInside ? "begin; " : "")set datestyle to '\(other.0)'; set timezone to '\(other.1)'; set intervalstyle to '\(other.2)'"); b.save(); await settled(r, b)
            if isInside { let said = said(b); b.sql = "select current_setting('datestyle') || '/' || current_setting('timezone') || '/' || current_setting('intervalstyle') as now"; b.run(); await settled(r, b); let now = b.page.rows.first?.first ?? nil; if now != "\(other.0)/\(other.1)/\(other.2)" { wrong.append("\(style), \(zone), \(span): the settings are \(now ?? "null") and were \(other)") }; if !said.contains("4 rows added") { wrong.append(said) }; await run(r, b, "commit") }
            if b.unsaved > 0 { wrong.append("\(style), \(zone), \(span): not saved, \(said(b))"); b.takeBack() }
            let d = sql(name, different); if !d.isEmpty { wrong.append("\(style), \(zone), \(span): \(d)") }; _ = sql(name, "delete from kinds where name <> 'r'")
            // All of it changed to nothing, and back.
            await run(r, b, "set datestyle to '\(style)'; set timezone to '\(zone)'; set intervalstyle to '\(span)'"); await go(r, b, "kinds"); for k in 0..<4 { for c in names { change(b, k, c, nil) } }; b.save(); await settled(r, b); if b.unsaved > 0 { wrong.append("\(style), \(zone), \(span): not emptied, \(said(b))"); b.takeBack() }
            b.act(); await settled(r, b); let left = sql(name, "select string_agg(a.id::text, ', ') from kinds a join before b using (id) where (\(names.map { "a." + $0 }.joined(separator: ", "))) is distinct from (\(names.map { "b." + $0 }.joined(separator: ", ")))"); if !left.isEmpty { wrong.append("\(style), \(zone), \(span): the way back is wrong for \(left), \(said(b))"); _ = sql(name, "delete from kinds; insert into kinds select * from before") }
        } }
        #expect(wrong.isEmpty && n == (isWhole ? 48 : 3), "\(wrong.joined(separator: "\n"))")
    }

    /// In such a result, the same text is two different days.
    @Test func aResultThatSetsItItselfStaysAsItIs() async {
        let name = own(Self.shifts), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "shift")
        await run(r, b, "select set_config('DateStyle', case when day < '2026-02-01' then 'SQL, DMY' else 'SQL, MDY' end, false) as s, day, who from shift order by day"); #expect(column(b, "day") == ["02/01/2026", "02/01/2026"], "\(b.page.rows)"); change(b, 1, "who", "Mine"); #expect(!b.canChange(row: 1) && b.unsaved == 0, "\(b.sql)")
        await run(r, b, "select day, who from shift order by day"); #expect(b.canChange(row: 1, column: 1)); change(b, 1, "who", "Mine"); await save(r, b); #expect(shifts(name) == "2026-01-02, 2026-02-01 Mine", "\(shifts(name)), \(said(b))")
    }
    /// A menu can be open for a row while the rows are read again.
    @Test func aRowFromBeforeIsRefusedToo() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "task"); let old = b.lines(at(b, "1")...at(b, "1")), cell = b.cell(place(b, at(b, "1"), "due"))!
        await run(r, b, "set datestyle to 'SQL, DMY'"); change(b, at(b, "2"), "due", "07/08/2026"); let waits = b.sql; b.deleteRows(old); #expect(b.sql == waits && b.remark?.text.hasPrefix("Dates are written differently") == true, "\(b.sql), \(said(b))"); b.change([cell], to: "2026-05-06"); #expect(b.sql == waits, "\(b.sql)"); b.duplicateRow(old[0]); #expect(b.sql == waits, "\(b.sql)")
        b.takeBack(); b.change([cell], to: "2026-05-06"); await save(r, b); #expect(tasks(name).hasPrefix("1 a 2026-05-06 0, 2 b 2026-01-02"), "\(tasks(name)), \(said(b))")
    }
    /// All rows of a page are written in the same way, also those that come later, and those from before.
    @Test func noPageIsHalfAndHalf() async {
        let name = own("create table day (id int primary key, due date); insert into day select i, '2026-01-01'::date + i from generate_series(1, 450) i"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; func isAll(_ sign: Character, _ n: Int) -> Bool { b.page.table?.name == "day" && b.page.rows.count >= n && column(b, "due").allSatisfy { $0?.contains(sign) == true } }
        await go(r, b, "day"); #expect(isAll("-", 200)); _ = sql("postgres", "alter database \(name) set datestyle = 'SQL, DMY'"); cut(name); b.more(); await settled(r, b); if b.page.rows.count == 200 { b.more(); await settled(r, b) }; #expect(isAll("/", 200), "\(b.page.rows.count) rows, \(said(b))"); b.more(); await settled(r, b); #expect(isAll("/", 400), "\(b.page.rows.count) rows, \(said(b))")
        // Set without a word of its own for it.
        await run(r, b, "select set_config('DateStyle', 'ISO, MDY', false)"); b.goBack(); await settled(r, b); #expect(isAll("-", 200), "\(b.page.rows.first ?? []), \(said(b))")
        // What was set is gone with the connection.
        await go(r, b, "users"); cut(name); b.reload(); await settled(r, b); b.reload(); await settled(r, b); b.goBack(); await settled(r, b); #expect(isAll("/", 200), "\(b.page.rows.first ?? []), \(said(b))")
    }
    /// A result that took long isn't read again. It shows as much of it as is certain.
    @Test func aSlowResultFollowsAsFarAsItCan() async {
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await run(r, b, "set datestyle to 'SQL, DMY'"); await go(r, b, "task"); change(b, at(b, "1"), "due", "05/06/2026"); change(b, at(b, "1"), "name", "x"); b.deleteRows(at(b, "2")...at(b, "2")); await run(r, b, "set datestyle to 'ISO, MDY'")
        await run(r, b, "select id, name, due from task where pg_sleep(0.7) is not null order by id"); #expect(b.page.look == nil && b.page.seconds > 2 && b.changed.count == 2 && b.going == [1], "\(b.page.rows), \(b.changed), \(said(b))"); await save(r, b); #expect(b.unsaved == 0 && tasks(name) == "1 x 2026-06-05 0, 3 c", "\(tasks(name)), \(said(b))")
        #expect(b.page.rows.map { $0.map { $0 ?? "" } } == [["1", "x", "2026-02-01"], ["3", "c", ""]], "\(b.page.rows)")
    }

    // MARK: Whatever happens

    /// Someone works for a while, and sets now and then how dates are written. The connection breaks off, too. Each change is about the day they saw, and means what they saw when they typed it.
    private func work(_ seed: Int, steps: Int = 70) async -> [String] {
        typealias Row = [String: String]
        var luck = Luck(seed); let days = (1...4).flatMap { m in (1...4).map { "2026-0\(m)-0\($0)" } }, later = (5...8).flatMap { m in (5...8).map { "2026-0\(m)-0\($0)" } }
        let name = own("create table shift (day date primary key, who text, due date, at timestamptz); insert into shift select d::date, 'w', d::date, (d || ' 00:00+00')::timestamptz from unnest(array[\(days.map { "'\($0)'" }.joined(separator: ", "))]) d"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        func read() -> [String: Row] { (try? JSONDecoder().decode([String: Row].self, from: Data(sql(name, "select json_object_agg(to_char(day, 'YYYY-MM-DD'), json_build_object('who', who, 'due', to_char(due, 'YYYY-MM-DD'), 'at', extract(epoch from at)::bigint::text)) from shift").utf8))) ?? [:] }
        /// The same day as it is written on screen.
        func written(_ day: String, _ s: Spelling) -> String {
            let p = day.split(separator: "-").map(String.init), sign = s.dates.hasPrefix("SQL") ? "/" : s.dates.hasPrefix("German") ? "." : "-"
            return s.dates.hasPrefix("ISO") ? day : (s.dates.hasSuffix("DMY") ? [p[2], p[1], p[0]] : [p[1], p[2], p[0]]).joined(separator: sign)
        }
        func moment(_ day: String, _ hour: Int, _ s: Spelling) -> String { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: s.zone)!; let p = day.split(separator: "-").map { Int($0)! }; return String(Int(c.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: hour))!.timeIntervalSince1970)) }
        // What is there, what waits for each day, what waited before each step, and which day each row on screen is.
        var there = read(), mine: [String: Row?] = [:], past: [(day: String, old: Row??)] = [], kept: [String: Row]?, before: [String: Row]?, rows: [String] = [], trace: [String] = [], wrong: [String] = [], n = 0, free = later
        await go(r, b, "shift"); b.sort(by: "day", isDown: false); await settled(r, b)
        func look(_ what: String) {
            if b.page.table?.name == "shift" {
                rows = there.keys.sorted(); let shown = column(b, "day"); trace.append("\(what)  [\(b.page.spelling?.dates ?? "?") \(b.page.spelling?.zone ?? "?"), \(b.unsaved) unsaved, \(said(b))]")
                if let s = b.page.spelling, shown != rows.map({ written($0, s) }) { wrong.append("on screen \(shown), there is \(rows), written as \(s)"); return }
                for i in b.going where mine[rows[i]] != .some(nil) { wrong.append("\(rows[i]) looks as if it would be deleted") }
                for p in b.changed.keys where (mine[rows[p.row]] ?? nil)?[b.page.columns[p.column].name] == nil { wrong.append("\(rows[p.row]).\(b.page.columns[p.column].name) looks changed") }
            } else { trace.append("\(what)  [on \(b.page.table?.name ?? "another page"), \(b.unsaved) unsaved, \(said(b))]") }
            let now = read(), expected = kept ?? there; if now != expected { wrong.append("there is \(now.filter { expected[$0.key] != $0.value }) instead of \(expected.filter { now[$0.key] != $0.value })") }
        }
        /// Something someone does to what waits. When it makes no difference, it is no step.
        func step(_ day: String, _ body: () -> Void, _ model: (inout [String: Row?]) -> Void) -> Bool { let old = b.waiting.map(\.sql); body(); guard b.waiting.map(\.sql) != old else { return false }; past.append((day, mine[day])); model(&mine); return true }
        func save() async {
            b.save(); await settled(r, b); if b.problem?.text.hasPrefix("This can’t be saved as it is written") == true { b.takeBackLast(); b.save(); await settled(r, b) }; if b.problem?.question != nil { wrong.append("nobody else has changed anything") }
            guard b.unsaved == 0, !mine.isEmpty else { return }
            before = mine.values.contains { $0 == nil } ? nil : there
            for (day, row) in mine { guard let row else { there[day] = nil; continue }; let new = there[day]!.merging(row) { $1 }; there[day] = nil; there[row["day"] ?? day] = new.filter { $0.key != "day" } }
            past.removeAll { mine.keys.contains($0.day) }; mine = [:]
        }
        look("begin")
        for i in 0..<steps where wrong.isEmpty {
            let isHere = b.page.table?.name == "shift", s = b.page.spelling ?? Spelling(), k = isHere ? Int.random(in: 0..<rows.count, using: &luck) : 0, day = isHere ? rows[k] : ""; var what = "", isStep = true; n += 1
            if b.remark?.button != "Put Back" { before = nil }
            switch Int.random(in: 0..<100, using: &luck) {
            case 0..<20 where isHere: what = "\(day).who = M\(n)"; isStep = step(day) { change(b, k, "who", "M\(n)") } _: { $0[day, default: [:]]?["who"] = "M\(n)" }
            case 20..<34 where isHere: let due = days.randomElement(using: &luck)!; what = "\(day).due = \(written(due, s))"; isStep = step(day) { change(b, k, "due", written(due, s)) } _: { $0[day, default: [:]]?["due"] = due }
            case 34..<44 where isHere: let d = days.randomElement(using: &luck)!, h = Int.random(in: 0...23, using: &luck), text = written(d, s) + (h < 10 ? " 0" : " ") + "\(h):00"; what = "\(day).at = \(text)"; isStep = step(day) { change(b, k, "at", text) } _: { $0[day, default: [:]]?["at"] = moment(d, h, s) }
            case 44..<48 where isHere && !free.isEmpty: let d = free.remove(at: Int.random(in: 0..<free.count, using: &luck)); what = "\(day).day = \(written(d, s))"; isStep = step(day) { change(b, k, "day", written(d, s)) } _: { $0[day, default: [:]]?["day"] = d }
            case 48..<53 where isHere && rows.count > 8: what = "delete \(day)"; isStep = step(day) { b.deleteRows(k...k) } _: { $0.updateValue(nil, forKey: day) }
            case 53..<58: let old = b.waiting.map(\.sql); b.takeBackLast(); what = "Esc"; if b.waiting.map(\.sql) != old, let p = past.popLast() { mine[p.day] = p.old }
            case 58..<70: let d = ["ISO, MDY", "ISO, DMY", "SQL, DMY", "SQL, MDY", "German, DMY", "Postgres, DMY", "Postgres, MDY"].randomElement(using: &luck)!; what = "set datestyle to '\(d)'"; await run(r, b, what)
            case 70..<76: let z = ["UTC", "Asia/Kolkata", "America/New_York"].randomElement(using: &luck)!; what = "set timezone to '\(z)'"; await run(r, b, what)
            case 76..<88: what = "⌘S"; await save()
            case 88..<91 where !b.isInTransaction: what = "the connection breaks off"; cut(name)
            case 91..<94: what = "another page"; if isHere { await go(r, b, "users") } else { b.goBack(); await settled(r, b); if b.problem != nil { b.reload(); await settled(r, b) } }
            case 94..<96 where !b.isInTransaction: what = "begin"; await run(r, b, what); if b.isInTransaction { kept = there }
            case 96..<98 where b.isInTransaction: let isKept = !mine.isEmpty || Bool.random(using: &luck); what = isKept ? "commit" : "rollback"; await run(r, b, what); if !isKept { there = kept! }; kept = nil; before = nil
            case 98..<100 where b.remark?.button == "Put Back" && before != nil && mine.isEmpty:
                let isCut = !b.isInTransaction && Bool.random(using: &luck); what = isCut ? "the connection breaks off, Put Back" : "Put Back"; if isCut { cut(name) }; let old = before!; b.act(); await settled(r, b); if b.remark?.button == "Put Back" { b.act(); await settled(r, b) }; there = old; before = nil
            default: continue
            }
            look("\(i). \(what)\(isStep ? "" : " (no difference)")")
        }
        for _ in 0..<5 where wrong.isEmpty && b.unsaved > 0 { await save(); if b.page.table?.name != "shift" { b.goBack(); await settled(r, b) }; look("end. ⌘S") }
        if b.unsaved > 0, wrong.isEmpty { wrong.append("\(b.unsaved) changes can’t be saved") }
        return wrong.isEmpty ? [] : wrong + trace
    }
    @Test(arguments: 1...4) func whateverIsSetEachDayIsTheOneThatWasMeant(seed: Int) async { let wrong = await work(seed); #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))") }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGER_SEEDS"] != nil)) func nothingIsEverMeantForAnotherDay() async {
        for seed in Self.seeds(2000) { let wrong = await work(seed); #expect(wrong.isEmpty, "seed \(seed): \(wrong.joined(separator: "\n"))") }
    }
}
