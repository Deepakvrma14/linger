import Foundation
import Testing
@testable import LingerCore

private let tasks = Relation(id: 1, name: "tasks"), shifts = Relation(id: 2, name: "shifts")
private let facts = TableFacts(columns: [Column(number: 1, name: "id", type: "integer", isRequired: true), Column(number: 2, name: "name", type: "text"), Column(number: 3, name: "due", type: "date")], primaryKey: ["id"])
private let days = TableFacts(columns: [Column(number: 1, name: "day", type: "date", isRequired: true), Column(number: 2, name: "who", type: "text")], primaryKey: ["day"])
private func task(_ id: Int) -> Waiting.Row { Waiting.Row(table: tasks, facts: facts, row: ["id": "\(id)", "name": "a", "due": "01/02/2026"]) }
private let iso = Spelling(dates: "ISO, MDY", intervals: "postgres", zone: "UTC"), german = Spelling(dates: "SQL, DMY", intervals: "postgres", zone: "Europe/Berlin")

@Suite struct SpellingTests {
    @Test func isSetForOneTransaction() {
        #expect(german.sql == "select pg_catalog.set_config('DateStyle', 'SQL, DMY', true), pg_catalog.set_config('IntervalStyle', 'postgres', true), pg_catalog.set_config('TimeZone', 'Europe/Berlin', true)"); #expect(Spelling(zone: "it's").sql == "select pg_catalog.set_config('TimeZone', 'it''s', true)", "what isn't known stays as it is")
    }
    /// Numbers and names are written in one way only. Of anything unknown, nobody can say so.
    @Test func onlySomeColumnsDependOnIt() {
        func isDated(_ type: String) -> Bool { Column(number: 1, name: "c", type: type).isDated }
        #expect(["date", "timestamp with time zone", "timestamp(3) without time zone", "time with time zone", "interval", "tstzrange", "date[]", "my_domain"].allSatisfy(isDated)); #expect(!["integer", "numeric(10,2)", "text", "character varying(20)", "uuid", "boolean", "jsonb", "text[]", "integer[]"].contains(where: isDated)); #expect(!Column(number: 1, name: "c", type: "mood", kind: .choice).isDated)
    }
    @Test func twoWaysInOneListAreTooMany() {
        var w = Waiting(); #expect(w.takes(iso)); w.spell(as: iso); #expect(w.spelling == iso); w.set([(task(1), "name")], to: "x"); #expect(w.takes(german)); w.spell(as: german); #expect(w.spelling == german, "there is no date in it")
        w.set([(task(1), "due")], to: "05/06/2026"); #expect(!w.takes(iso) && w.takes(german)); let did = w.spell(as: iso); #expect(!did && w.spelling == german); w.takeBackLast(); #expect(w.takes(iso)); w.takeBackAll(); #expect(w.takes(iso))
        // A row that goes has to be as it was in all of its columns.
        w.remove([task(2)]); #expect(!w.takes(iso)); w.takeBackAll(); w.add(RowChange(tasks, facts, row: ["name": "n"], kind: .new)!); #expect(w.takes(iso)); w.add(RowChange(tasks, facts, row: ["due": "05/06/2026"], kind: .new)!); #expect(!w.takes(iso)); w.takeBackAll()
        w.set([(Waiting.Row(table: shifts, facts: days, row: ["day": "01/02/2026", "who": nil]), "who")], to: "x"); #expect(!w.takes(iso), "its key is a day")
    }
    /// A date that doesn't wait any more is in nobody's way. It can come back with a step, and then it means what it meant. So it can't once they are written in another way.
    @Test func whatDoesntWaitIsInNobodysWay() {
        var w = Waiting(); w.spell(as: german); w.set([(task(1), "name")], to: "x"); w.set([(task(1), "due")], to: "05/06/2026"); w.leave([(task(1), "due")]); #expect(w.takes(iso) && w.sql == "update tasks set name = 'x' where id = 1"); var back = w; back.takeBackLast(); #expect(back.sql.contains("05/06/2026") && back.spelling == german && !back.takes(iso))
        let did = w.spell(as: iso); #expect(did); w.set([(task(2), "due")], to: "2026-07-08"); #expect(w.count == 2); w.takeBackLast(); #expect(w.sql == "update tasks set name = 'x' where id = 1", "\(w.sql)"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast(), "\(w.sql)")
        // The same when nothing is left at all.
        w.spell(as: german); w.set([(task(1), "due")], to: "05/06/2026"); w.set([(task(1), "due")], to: "01/02/2026"); #expect(w.isEmpty && w.takes(iso)); w.spell(as: iso); w.takeBackLast(); #expect(w.isEmpty, "\(w.sql)")
    }
    /// A date that is written over whatever is in that column is a date all the same.
    @Test func aDateWrittenOverWhateverIsThereIsADate() {
        var w = Waiting(); w.spell(as: german); w.set([(task(1), "due")], to: "05/06/2026"); w.insist([Waiting.News(w.all[0], now: ["due": "07/08/2026"])], on: w.all, whatever: true); #expect(w.all[0].checked.isEmpty && !w.takes(iso))
    }
    /// What was there in between, with a date in it, can't be told any more. Everything that still waits can be taken back all the same.
    @Test func everythingThatWaitsCanBeTakenBack() {
        func steps(_ body: (inout Waiting) -> Void) -> [String] { var w = Waiting(); w.spell(as: german); body(&w); var all = [w.spell(as: iso) ? w.sql : "no"]; while w.takeBackLast() { all.append(w.sql) }; return all }
        let a = "update tasks set name = 'x' where id = 1", b = "update tasks set name = 'y' where id = 1"
        #expect(steps { w in w.set([(task(1), "due")], to: "05/06/2026"); w.set([(task(1), "name")], to: "x"); w.leave([(task(1), "due")]) } == [a, ""]); #expect(steps { w in w.set([(task(1), "name")], to: "x"); w.set([(task(1), "due")], to: "05/06/2026"); w.leave([(task(1), "due")]); w.set([(task(1), "name")], to: "y") } == [b, a, ""])
        // A row that was going to be deleted, and then not. It had a date in it, too.
        #expect(steps { w in w.set([(task(1), "name")], to: "x"); w.remove([task(1)]); w.keep([task(1)]); w.set([(task(1), "name")], to: "y") } == [b, a, ""]); #expect(steps { w in w.set([(task(1), "due")], to: "05/06/2026"); w.remove([task(1), task(2)]); w.takeBackLast(); w.leave([(task(1), "due")]) } == [""]); #expect(steps { w in w.remove([task(1)]) } == ["no", ""])
        #expect(steps { w in w.set([(Waiting.Row(table: shifts, facts: days, row: ["day": "01/02/2026", "who": "a"]), "who")], to: "x"); w.takeBackAll(); w.set([(task(1), "name")], to: "x") } == [a, ""])
    }
    /// A day someone has written can only come to it when it is clear which one it is.
    @Test func aNewDateHasToBeClear() {
        var w = Waiting(); w.spell(as: german); w.set([(task(1), "due")], to: "05/06/2026"); w.set([(task(2), "name")], to: "x"); func written(_ text: String) -> [RowChange] { w.read(SQLText(text).statements).changes }
        let same = written("update tasks set due = '05/06/2026', name = 'y' where id = 1; update tasks set name = 'z' where id = 2"), other = written("update tasks set due = '2026-07-08' where id = 1"), more = written("update tasks set name = 'x', due = '2026-07-08' where id = 2"), gone = written("delete from tasks where id = 2"); #expect(same.count == 2 && other.count == 1 && more.count == 1 && gone.count == 1)
        #expect(w.takes(same, as: iso) && w.takes(gone, as: iso) && !w.takes(other, as: iso) && !w.takes(more, as: iso) && [same, other, more, gone].allSatisfy { w.takes($0, as: german) }); w.leave([(task(1), "due")]); #expect(w.takes(more, as: iso), "no other date waits here")
        var v = Waiting(); v.spell(as: german); var new = RowChange(tasks, facts, row: ["name": "a", "due": "05/06/2026"], kind: .new)!; v.add(new); new.row["name"] = "b"; #expect(v.takes([new], as: iso)); new.row["due"] = "2026-07-08"; #expect(!v.takes([new], as: iso) && v.takes([new], as: german))
    }
    /// The same for what someone has written while it was being saved.
    @Test func whatComesAfterASaveHasToBeClearToo() {
        for (value, way, isTaken) in [("2026-07-08", iso, false), ("08/07/2026", german, true), ("05/06/2026", iso, true)] {
            var w = Waiting(); w.spell(as: german); w.set([(task(1), "due")], to: "05/06/2026"); let wish = w.all, later = w.read(SQLText("update tasks set due = '\(value)' where id = 1").statements).changes; #expect(later.count == 1)
            let did = w.saved(wish, [["id": "1", "name": "a", "due": "05/06/2026"]], until: w.last, later: later, as: way); #expect(did == isTaken && w.count == (isTaken && value != "05/06/2026" ? 1 : 0), "\(value): \(w.sql)")
        }
    }
    /// The rest of a row has dates in it as well. The same text as before can be another day by now, and then it is something new.
    @Test func whatTheRestOfARowWasLikeIsForgotten() {
        let line = "update tasks set name = 'x', due = '01/02/2026' where id = 1"
        for other in [german, Spelling(dates: "SQL, MDY")] { var w = Waiting(); w.spell(as: german); w.set([(task(1), "name")], to: "x"); let written = w.read(SQLText(line).statements).changes; w.spell(as: other); w.take(written); #expect(w.sql == (other == german ? "update tasks set name = 'x' where id = 1" : line)) }
        // It comes while that is being saved.
        for (other, count) in [(german, 0), (Spelling(dates: "SQL, MDY"), 1)] {
            var w = Waiting(); w.spell(as: german); w.set([(task(1), "name")], to: "x"); let wish = w.all, later = w.read(SQLText(line).statements).changes; w.saved(wish, [["id": "1", "name": "x", "due": "01/02/2026"]], until: w.last, later: later, as: other)
            #expect(w.count == count && w.all.allSatisfy { $0.expected == [nil] }, "\(w.sql) with \(w.all.first?.expected ?? [])")
        }
        // What is on screen is known again.
        var w = Waiting(); w.spell(as: german); w.set([(task(1), "name")], to: "x"); w.spell(as: iso); w.set([(Waiting.Row(table: tasks, facts: facts, row: ["id": "1", "name": "a", "due": "2026-02-01"]), "due")], to: "2026-06-05"); #expect(w.all[0].expected == ["a", "2026-02-01"])
    }
    @Test func tellsWhetherADateCanBeInAStatement() {
        func has(_ s: String) -> Bool { SQLText(s).statements[0].canHaveDates }
        #expect(["update t set a = upper('x') where day = '01/02/2026'", "delete from t where at < '2026-12-17 09:00'", "delete from t where day = '1.2.26'", "update t set a = '09:00'", "update t set a = $$2026-01-02$$", "delete from t where day = date '2026-01-02'"].allSatisfy(has)); #expect(!["update t set a = null where id < 3", "update t set a = upper('x') where id = 20260102", "update t set a = 'x 1' where id = '7'", "delete from t where id = '0b1e5c3e-1f2a-4c3d-8e9f-001122334455'", "update t set a = 1 where b = 1.5 - 2 -- 01/02/2026"].contains(where: has))
    }
}
