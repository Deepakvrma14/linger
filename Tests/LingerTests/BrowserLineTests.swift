import AppKit
import LingerCore
import Testing
@testable import Linger

/// What stands in the line above the rows, and what that means for the changes that wait. Nothing may be saved that nobody meant, and nothing someone has entered may disappear.
extension Windows.BrowserTests {
    private func rowID(_ b: Browser, _ row: Int = 0) -> Int { Int(column(b, "id")[row]!)! }
    private func said(_ b: Browser) -> String { "it says: " + [b.problem?.text, b.problem?.hint, b.remark?.text, b.remark?.button].compactMap(\.self).joined(separator: " / ") }
    private func at(_ b: Browser, _ id: String, _ key: String = "id") -> Int { column(b, key).firstIndex(of: id) ?? 0 }
    private func sql(_ name: String, _ text: String) -> String { LivePostgres.psql(name, text) }
    private func table(_ b: Browser, _ name: String) -> Relation { b.catalog!.find(schema: nil, name: name)! }
    private func waits(_ b: Browser) -> [String] { b.waiting.map(\.sql) }
    private func words(_ name: String) -> String { sql(name, "select string_agg(id || ' ' || word, ', ' order by id) from empty") }
    private static let two = "insert into empty values (1, 'a'), (2, 'b')"

    // MARK: Looking through the history

    /// A deletion that was typed once and taken back. With ↑ someone only looks at it.
    private func recalled(_ r: Rig, _ b: Browser) async {
        await run(r, b, "begin"); await run(r, b, "delete from empty where id = 1"); await run(r, b, "rollback"); await go(r, b, "empty"); change(b, at(b, "1"), "word", "better")
        #expect(waits(b) == ["update empty set word = 'better' where id = 1"]); lookUp(b)
    }
    private func lookUp(_ b: Browser) { while b.sql != "delete from empty where id = 1", b.earlier() != nil {}; #expect(b.sql == "delete from empty where id = 1" && b.isRecalled) }

    @Test func lookingThroughTheHistoryLeavesWhatWaits() async {
        let name = own(Self.two), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await recalled(r, b)
        b.sort(by: "word"); await settled(r, b); #expect(waits(b) == ["update empty set word = 'better' where id = 1"], "a click on a column: \(waits(b))")
        // Another change while it stands there. It is in the history anyway, so the line says what waits.
        lookUp(b); change(b, at(b, "2"), "word", "new"); #expect(waits(b) == ["update empty set word = 'better' where id = 1", "update empty set word = 'new' where id = 2"] && b.showsChanges, "\(waits(b)), in the line: \(b.sql)")
        b.save(); await settled(r, b); #expect(words(name) == "1 better, 2 new" && b.unsaved == 0, "\(words(name)), \(said(b))")
    }
    /// ⌘S is about what waits, and something else stands there. So it is said, and nothing is done.
    @Test func savingWhileAnEarlierStatementStandsThereDoesNothing() async {
        let name = own(Self.two), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await recalled(r, b)
        b.save(); await settled(r, b); #expect(words(name) == "1 a, 2 b" && b.unsaved == 1 && b.problem?.text == "An earlier statement stands here, and not what waits." && b.problem?.hint == "Press Return to run it, or Esc to go back to what waits.", "\(words(name)), \(said(b))")
        b.takeBackLast(); #expect(b.showsChanges && waits(b) == ["update empty set word = 'better' where id = 1"], "\(b.sql)"); b.save(); await settled(r, b); #expect(words(name) == "1 better, 2 b", "\(words(name)), \(said(b))")
    }
    /// Whoever runs it means it. It is about a row that waits, so it takes that place.
    @Test func runningAnEarlierStatementDoesWhatItSays() async {
        let name = own(Self.two), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await recalled(r, b)
        b.run(); await settled(r, b); #expect(words(name) == "2 b" && b.unsaved == 0, "\(words(name)), \(waits(b)), \(said(b))")
    }
    /// What someone was writing when they began to look isn't lost either.
    @Test func whatWasBeingWrittenOutlastsALookAtTheHistory() async {
        let name = own(Self.two), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await recalled(r, b); b.takeBackLast()
        b.sql = b.sql.replacingOccurrences(of: "better", with: "best"); lookUp(b); b.sort(by: "word"); await settled(r, b); #expect(waits(b) == ["update empty set word = 'best' where id = 1"], "\(waits(b))")
        b.sql = "select 1 as begun"; lookUp(b); b.sort(by: "id"); await settled(r, b); #expect(b.history.first?.text == "select 1 as begun" && b.unsaved == 1, "\(b.history.prefix(2).map(\.text))")
        // Going on from an old statement makes it someone's own.
        change(b, at(b, "2"), "word", "new"); #expect(b.showsChanges); lookUp(b); b.sql = "update empty set word = 'mine' where id = 1"; b.sort(by: "word"); await settled(r, b); #expect(waits(b) == ["update empty set word = 'mine' where id = 1", "update empty set word = 'new' where id = 2"], "\(waits(b))")
    }
    /// The same list as a menu.
    @Test func theHistoryInTheMenuIsOnlyLookedAtToo() async {
        let name = own(Self.two), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await recalled(r, b); b.takeBackLast()
        b.recall(b.history.firstIndex { $0.text == "delete from empty where id = 1" }!); #expect(b.sql == "delete from empty where id = 1" && b.isRecalled)
        b.sort(by: "word"); await settled(r, b); #expect(waits(b) == ["update empty set word = 'better' where id = 1"], "\(waits(b))")
    }

    /// A page is on its way when someone presses ↑. The old statement stays there when it arrives, and is still only looked at.
    @Test func lookingThroughTheHistoryWhileAPageLoads() async {
        let name = own(Self.two), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await recalled(r, b); b.takeBackLast(); #expect(b.showsChanges)
        let other = Task.detached { LivePostgres.psql(name, "begin; lock table users in access exclusive mode; select pg_sleep(0.8); commit") }; await r.pause(0.3); b.go(to: table(b, "users")); await r.pause(0.1); lookUp(b); _ = await other.value; await settled(r, b)
        #expect(b.page.table?.name == "users" && b.sql == "delete from empty where id = 1" && b.isRecalled, "\(b.sql)"); await go(r, b, "plain"); #expect(waits(b) == ["update empty set word = 'better' where id = 1"] && b.sql == b.page.sql, "\(waits(b)), \(b.sql)")
    }
    /// Esc leads out of the history first, and the keyboard stays with what had been begun.
    @Test func escFromTheHistoryLeadsBackToWhatWasBegun() async {
        let name = own(Self.two), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await run(r, b, "select 1 as one"); await go(r, b, "empty"); await r.pause(0.2); let v = r.main.browserView; v.show(b); r.window.contentView?.layoutSubtreeIfNeeded(); r.window.makeFirstResponder(v.field.text)
        v.field.text.insertText("select 2 as be", replacementRange: NSRange(location: 0, length: (v.field.text.string as NSString).length)); #expect(b.sql == "select 2 as be"); b.earlier(); #expect(b.sql == "select 1 as one"); await r.pause(0.1)
        r.key("\u{1b}", 53); await r.pause(0.1); #expect(b.sql == "select 2 as be" && r.window.firstResponder === v.field.text, "\(b.sql), \(String(describing: r.window.firstResponder))"); r.key("\u{1b}", 53); await r.pause(0.1); #expect(b.sql == b.page.sql && b.history.first?.text == "select 2 as be", "\(b.sql), \(b.history.prefix(2).map(\.text))")
    }

    // MARK: Nothing in it

    @Test func whatIsCommentedOutIsNotSaved() async {
        let name = own(Self.two), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "empty"); for id in ["1", "2"] { let n = at(b, id); b.deleteRows(n...n) }; let text = b.sql
        for line in ["-- " + text.replacingOccurrences(of: "\n", with: "\n-- "), "/* not now\n\(text)\n*/"] {
            b.sql = line; b.save(); await settled(r, b)
            #expect(words(name) == "1 a, 2 b" && b.unsaved == 2 && b.sql == line && b.problem?.text == "All of this is commented out, so nothing has been saved." && b.problem?.hint == "Everything goes on waiting. Press Esc to go back to it.", "\(line) → \(words(name)), \(said(b))")
        }
        // Return runs what isn't there just as little, and Esc leads back.
        b.run(); await settled(r, b); #expect(words(name) == "1 a, 2 b" && b.unsaved == 2, "\(said(b))"); b.takeBackLast(); #expect(b.sql == text && b.showsChanges, "\(b.sql)")
    }
    @Test func anEmptiedLineShowsFirstWhatWaits() async {
        let name = own(Self.two), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "empty"); let n = at(b, "1"); b.deleteRows(n...n); let text = b.sql
        b.sql = " \n"; b.save(); await settled(r, b); #expect(words(name) == "1 a, 2 b" && b.sql == text && b.showsChanges && b.remark?.text == "This is what waits. Save again to save it.", "\(words(name)), \(b.sql), \(said(b))")
        b.save(); await settled(r, b); #expect(words(name) == "2 b" && b.unsaved == 0, "\(words(name)), \(said(b))")
    }

    // MARK: A yes

    /// Two changes wait, and only one of them is in the line. The question about it arrives on another page, where the line doesn't say that any more.
    @Test func aYesIsOnlyAboutWhatWasAsked() async {
        let name = own("insert into empty values (1, 'keep me')"), (r, b) = await open("dev", ["dev": name]); defer { r.end(); Browser.readingTime = 0 }; Browser.readingTime = 0.7
        await go(r, b, "empty"); b.deleteRows(0...0); await go(r, b, "users"); let id = rowID(b); change(b, 0, "name", "Mine")
        b.sql = waits(b).first { $0.contains("Mine") }!; _ = sql(name, "update users set name = 'Theirs' where id = \(id)"); b.save(); b.go(to: table(b, "products")); await settled(r, b)
        #expect(b.problem?.text.contains("Someone has changed name") == true, "\(said(b))"); await r.pause(0.8); b.save(); await settled(r, b)
        #expect(person(name, id) == "Mine" && words(name) == "1 keep me" && waits(b) == ["delete from empty where id = 1"], "\(person(name, id)), \(words(name)), \(waits(b)), \(said(b))")
    }

    // MARK: Keys that the server gives out by itself

    private static let team = "create table team (id int generated always as identity primary key, name text); insert into team (name) values ('Old'), ('Other')"

    @Test func aRowWithAnIdentityIsSavedFromTheLineLikeAnyOther() async {
        let name = own(Self.team), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; func team() -> String { sql(name, "select name from team where id = 1") }
        await go(r, b, "team"); change(b, at(b, "1"), "name", "Mine"); b.sql = b.sql.replacingOccurrences(of: "Mine", with: "Ours"); #expect(b.savesFromLine); b.save(); await settled(r, b); #expect(team() == "Ours" && b.unsaved == 0, "\(team()), \(waits(b)), \(said(b))")
        // And someone else's value isn't written over without a word, with Return just as little.
        change(b, at(b, "1"), "name", "Mine"); _ = sql(name, "update team set name = 'Theirs' where id = 1"); b.sql = b.sql.replacingOccurrences(of: "Mine", with: "Again"); b.run(); await settled(r, b)
        #expect(team() == "Theirs" && b.problem?.question != nil && b.unsaved == 1, "\(team()), \(said(b))"); b.save(); await settled(r, b); #expect(team() == "Again" && b.unsaved == 0, "\(team()), \(waits(b)), \(said(b))")
    }

    // MARK: Put right while it is being saved

    private static func slow(_ name: String, _ what: String) -> String { "create function \(name)_waits() returns trigger language plpgsql as 'begin perform pg_sleep(1); return new; end'; create trigger w before \(what) on \(name) for each row execute function \(name)_waits()" }
    private static let notes = "create table notes (id int generated by default as identity primary key, word text); insert into notes (word) values ('a'); " + slow("notes", "insert")
    private func notes(_ name: String) -> String { sql(name, "select string_agg(id || ' ' || word, ', ' order by id) from notes") }

    @Test func whatIsPutRightDuringItsSaveWaitsAgain() async {
        let name = own(Self.slow("users", "update")), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b)
        change(b, 0, "name", "Asha Roa"); b.save(); await r.pause(0.4); #expect(b.isSaving, "\(said(b))"); b.sql = b.sql.replacingOccurrences(of: "Roa", with: "Rao"); #expect(await r.wait { !b.isSaving && !b.isBusy })
        #expect(person(name, id) == "Asha Roa" && waits(b) == ["update users set name = 'Asha Rao' where id = \(id)"] && b.showsChanges, "\(person(name, id)), \(waits(b)), in the line: \(b.sql), \(said(b))")
        b.save(); await settled(r, b); #expect(person(name, id) == "Asha Rao" && b.unsaved == 0, "\(person(name, id)), \(said(b))")
    }
    @Test func soDoesWhatIsPutRightDuringTheSaveOfSomethingElse() async {
        let name = own(Self.slow("users", "update")), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b, 1)
        change(b, 0, "name", "First"); b.save(); await r.pause(0.3); #expect(b.isSaving, "\(said(b))"); change(b, 1, "name", "Secnod"); b.sql = b.sql.replacingOccurrences(of: "Secnod", with: "Second"); #expect(await r.wait { !b.isSaving && !b.isBusy })
        #expect(waits(b) == ["update users set name = 'Second' where id = \(id)"] && b.showsChanges, "\(waits(b)), in the line: \(b.sql)"); await go(r, b, "plain"); b.save(); await settled(r, b); #expect(person(name, id) == "Second" && b.unsaved == 0, "\(person(name, id)), \(said(b))")
    }
    /// The new row is there by then, so what has been put right is a change to it, and not one more row.
    @Test func aCopyPutRightDuringItsSaveIsChangedAfterwards() async {
        let name = own(Self.notes), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes"); b.duplicateRow(0); b.save(); await r.pause(0.4); #expect(b.isSaving, "\(said(b))")
        b.sql = b.sql.replacingOccurrences(of: "'a'", with: "'corrected'"); #expect(await r.wait { !b.isSaving && !b.isBusy }); #expect(notes(name) == "1 a, 2 a" && waits(b) == ["update notes set word = 'corrected' where id = 2"] && b.showsChanges, "\(notes(name)), \(waits(b)), in the line: \(b.sql)")
        b.save(); await settled(r, b); #expect(notes(name) == "1 a, 2 corrected" && b.unsaved == 0, "\(notes(name)), \(said(b))")
    }
    /// ⌘S again before the first save is over, and another change in between.
    @Test func aCopyPutRightAndSavedAgainAtOnce() async {
        let name = own(Self.notes), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes"); b.duplicateRow(0); b.save(); await r.pause(0.4); #expect(b.isSaving, "\(said(b))")
        b.sql = b.sql.replacingOccurrences(of: "'a'", with: "'corrected'"); b.save(); change(b, 0, "word", "other"); await settled(r, b); #expect(notes(name) == "1 a, 2 corrected" && waits(b) == ["update notes set word = 'other' where id = 1"], "\(notes(name)), \(waits(b)), \(said(b))")
    }
    /// The line says something else when the save is over, and someone is still writing in it. The cursor stays at the word they are writing.
    @Test func theCursorStaysWhereSomeoneWrites() async {
        let name = own(Self.notes), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "notes"); await r.pause(0.2); let v = r.main.browserView, t = v.field.text; v.show(b); r.window.contentView?.layoutSubtreeIfNeeded(); b.duplicateRow(0); await r.pause(0.1); b.save(); await r.pause(0.4); #expect(b.isSaving, "\(said(b))")
        r.window.makeFirstResponder(t); let at = (t.string as NSString).range(of: "'a'"); t.setSelectedRange(NSRange(location: at.location + 1, length: 1)); t.insertText("cor", replacementRange: t.selectedRange()); #expect(b.sql.hasSuffix("values ('cor')"), "\(b.sql)"); #expect(await r.wait { !b.isSaving && !b.isBusy }); await r.pause(0.1)
        #expect(t.string == "update notes set word = 'cor' where id = 2" && t.selectedRange().location == 28, "\(t.string), \(t.selectedRange())"); t.insertText("rected", replacementRange: t.selectedRange()); b.save(); await settled(r, b); #expect(notes(name) == "1 a, 2 corrected" && b.unsaved == 0, "\(notes(name)), \(said(b))")
    }
    /// Back to what it was before. That isn't nothing any more.
    @Test func whatIsPutBackInTheLineDuringItsSaveWaits() async {
        let name = own(Self.slow("users", "update")), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b), old = person(name, id)
        change(b, 0, "name", "Mine"); b.save(); await r.pause(0.4); #expect(b.isSaving, "\(said(b))"); b.sql = b.sql.replacingOccurrences(of: "Mine", with: old); #expect(await r.wait { !b.isSaving && !b.isBusy }); #expect(person(name, id) == "Mine" && waits(b) == ["update users set name = '\(old)' where id = \(id)"], "\(waits(b)), \(said(b))")
        b.save(); await settled(r, b); #expect(person(name, id) == old && b.unsaved == 0, "\(person(name, id)), \(said(b))")
    }
    /// Someone is in the middle of a word. What they are writing stays as it is, and nothing of it is lost.
    @Test func whatIsHalfWrittenWhenTheSaveEndsStays() async {
        let name = own(Self.slow("users", "update")), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "users"); let id = rowID(b)
        change(b, 0, "name", "Asha Roa"); b.save(); await r.pause(0.4); #expect(b.isSaving); let half = "update users set name = 'Asha R where id = \(id)"; b.sql = half; #expect(await r.wait { !b.isSaving && !b.isBusy }); #expect(b.sql == half && b.unsaved == 0, "\(b.sql)")
        b.sql = "update users set name = 'Asha Rao' where id = \(id)"; b.save(); await settled(r, b); #expect(b.problem?.text == "Nothing is waiting to be saved." && b.problem?.hint == "Press Return to run what stands here.", "\(said(b))"); b.run(); await settled(r, b); #expect(person(name, id) == "Asha Rao", "\(person(name, id)), \(said(b))")
    }

    // MARK: A key that is held down

    /// One press of Esc takes back one step, however long it lasts. That goes for the rows and for the line.
    @Test func escHeldDownIsOneStep() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); for i in 0..<6 { change(b, i, "name", "New \(i)") }
        let view = r.main.browserView
        for (place, left) in [(view.grid.rows as NSView, 5), (view.field.text, 4)] {
            r.window.makeFirstResponder(place); r.key("\u{1b}", 53); #expect(b.unsaved == left); for _ in 0..<10 { r.key("\u{1b}", 53, isRepeat: true) }
            #expect(b.unsaved == left, "held for a second in \(type(of: place)): \(b.unsaved) changes are left")
        }
    }

    // MARK: Statements that find nothing

    /// Someone has written "returning *" behind it and runs it. By then the row is gone, so nothing has been done, and what they had entered isn't lost with it.
    @Test func whatFindsNoRowGoesOnWaiting() async {
        let name = own(Self.two), (r, b) = await open("dev", ["dev": name]); defer { r.end() }; await go(r, b, "empty"); change(b, at(b, "1"), "word", "a long text"); change(b, at(b, "2"), "word", "short")
        _ = sql(name, "delete from empty where id = 1"); b.sql = waits(b).map { $0 + " returning *" }.joined(separator: ";\n"); b.run(); await settled(r, b)
        #expect(words(name) == "2 short" && waits(b) == ["update empty set word = 'a long text' where id = 1"] && b.remark?.text == "1 row changed", "\(words(name)), \(waits(b)), \(said(b))")
        // The same with a mistake behind it.
        b.sql = waits(b)[0] + " returning *;\nselect nothing"; b.run(); await settled(r, b); #expect(waits(b) == ["update empty set word = 'a long text' where id = 1"] && b.problem != nil, "\(waits(b)), in the line: \(b.sql), \(said(b))")
    }
    /// With "returning", the rows come in pieces, and how many there were stands in one of them.
    @Test func whatReturnsRowsSaysHowManyThereWere() async {
        let name = own("insert into empty select i, 'w' from generate_series(1, 450) i"), (r, b) = await open("dev", ["dev": name]); defer { r.end() }
        for n in [0, 1, 199, 200, 201, 400, 450] { await run(r, b, "update empty set word = 'n\(n)' where id <= \(n) returning *"); #expect(b.page.rows.count == n && b.remark?.text == "\(n) row\(n == 1 ? "" : "s") changed", "\(n): \(b.page.rows.count), \(said(b))") }
        await run(r, b, "insert into empty values (1000, 'a'), (1001, 'b') returning id; delete from empty where id > 999 returning id"); #expect(b.page.rows.count == 2 && b.remark?.text == "2 rows added, 2 rows deleted", "\(said(b))")
    }

    // MARK: Taking back what is being written

    /// ⌘Z is about the text someone is writing in, and never about one they have written elsewhere.
    @Test func undoIsOnlyAboutWhereSomeoneWrites() async {
        let (r, b) = await open(); defer { r.end() }; await go(r, b, "users"); await r.pause(0.2); let v = r.main.browserView, line = v.field.text; v.show(b); r.window.makeFirstResponder(line)
        func type(_ s: String, _ t: NSTextView) { t.insertText(s, replacementRange: t.selectedRange()); t.breakUndoCoalescing() }
        let first = b.sql; type(" limit", line); await r.pause(0.05); type(" 7", line); await r.pause(0.05); let written = b.sql; #expect(written == first + " limit 7")
        b.page.cursor = place(b, 0, "name"); v.grid.edit(); guard let cell = r.window.firstResponder as? NSTextView, cell !== line else { Issue.record("no cell is open"); return }
        #expect(cell.undoManager?.canUndo == false, "nothing has been written in the cell yet"); cell.undoManager?.undo(); #expect(line.string == written && b.sql == written, "\(b.sql)")
        let old = cell.string; type("Zoë", cell); #expect(cell.string != old); cell.undoManager?.undo(); #expect(cell.string == old && line.string == written, "\(cell.string), \(line.string)"); r.key("\u{1b}", 53); #expect(v.grid.editor == nil)
        // Back in the line, it goes on from there.
        r.window.makeFirstResponder(line); line.undoManager?.undo(); #expect(b.sql == first + " limit", "\(b.sql)"); line.undoManager?.undo(); #expect(b.sql == first && line.undoManager?.canUndo == false, "\(b.sql)"); line.undoManager?.redo(); #expect(b.sql == first + " limit")
        // Another statement stands there now, so there is nothing to take back in it.
        await go(r, b, "orders"); await r.pause(0.1); #expect(line.string == b.sql && b.sql.contains("orders") && line.undoManager?.canUndo == false && line.undoManager?.canRedo == false)
    }

    // MARK: One moment behind

    /// The rows on screen follow a moment after the page. Whatever someone does in between is about the rows they see, so none of it may be done to those of the new page.
    @Test func aKeyInBetweenIsNotAboutTheNewPage() async {
        let (r, b) = await open(); defer { r.end() }; let grid = r.main.browserView.grid; var hits = 0, wrong: [String] = []
        for i in 0..<30 {
            let (from, to) = i % 2 == 0 ? ("users", "products") : ("products", "users"); b.takeBack(); await go(r, b, to); change(b, 0, "name", "Mine"); await go(r, b, from); _ = await r.wait { grid.page === b.page }; grid.chooseRow(3); let old = b.page, before = waits(b); #expect(before.count == 1); b.go(to: table(b, to))
            while b.page === old { await Task.yield() }
            guard grid.page === old else { continue }
            hits += 1; r.window.makeFirstResponder(grid.rows)
            let all: [(String, () -> Void)] = [("⌫", { r.key("\u{7f}", 51) }), ("Esc", { r.key("\u{1b}", 53) }), ("⌘Z", { grid.rows.undo(nil) }), ("Delete", { grid.deleteChosen() }), ("↩", { r.key("\r", 36) }), ("a double click", { grid.edit() }), ("Copy as Insert", { grid.copyChosen(.insert) })]
            for (what, body) in all { body(); if waits(b) != before { wrong.append("\(what) on the rows of \(from): \(waits(b)) waits"); b.takeBack(); break }; if grid.editor != nil { wrong.append("\(what) on the rows of \(from) opens a cell"); grid.finishEditing(); break } }
            if grid.menu(for: GridPlace(row: 0, column: 0)) != nil { wrong.append("there is a menu") }
        }
        #expect(hits > 0); #expect(wrong.isEmpty, "\(wrong.count) in \(hits) times: \(Set(wrong).sorted())"); _ = await r.wait { grid.page === b.page }; grid.chooseRow(0); r.key("\u{7f}", 51); #expect(b.waiting.contains { $0.kind == .gone }, "and afterwards all of it works")
    }
}
