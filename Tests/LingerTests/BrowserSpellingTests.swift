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
        await run(r, b, "reset datestyle"); change(b, at(b, "2"), "due", "2026-07-08"); b.takeBackLast(); if b.unsaved == 1 { b.takeBackLast() }; await save(r, b)
        #expect(tasks(name).hasPrefix("1 x 2026-06-05 0, 2 b 2026-01-02"), "\(tasks(name)), \(said(b))")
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
        change(b, at(b, "2026-02-01", "day"), "who", "Two"); await save(r, b); await run(r, b, "set datestyle to 'SQL, DMY'"); change(b, at(b, "01/02/2026", "day"), "who", "Three"); await save(r, b); cut(name); b.act(); await settled(r, b); if b.remark?.button == "Put Back" { b.act(); await settled(r, b) }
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
        let name = own(Self.tasks), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        await go(r, b, "task"); change(b, at(b, "1"), "name", "x"); await run(r, b, "set datestyle to 'SQL, DMY'"); await go(r, b, "task"); change(b, at(b, "1"), "name", "y"); #expect(b.sql == "update task set name = 'y' where id = 1"); b.sql = "update task set name = 'y', due = '05/06/2026' where id = 1"
        await save(r, b); if b.problem?.question != nil { await save(r, b) }; #expect(tasks(name) == "1 y 2026-06-05 0, 2 b 2026-01-02 3600, 3 c", "\(tasks(name)), \(said(b))")
        change(b, at(b, "2"), "name", "z"); b.sql = "update task set name = 'z', due = '07/08/2026' where id = 2"; await go(r, b, "users"); await run(r, b, "reset datestyle"); await save(r, b); if b.problem?.question != nil { await save(r, b) }; #expect(tasks(name) == "1 y 2026-06-05 0, 2 z 2026-08-07 3600, 3 c", "\(tasks(name)), \(said(b))")
    }
}
