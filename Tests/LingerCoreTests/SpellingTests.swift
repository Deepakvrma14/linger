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
    @Test func tellsWhetherADateCanBeInAStatement() {
        func has(_ s: String) -> Bool { SQLText(s).statements[0].canHaveDates }
        #expect(["update t set a = upper('x') where day = '01/02/2026'", "delete from t where at < '2026-12-17 09:00'", "delete from t where day = '1.2.26'", "update t set a = '09:00'", "update t set a = $$2026-01-02$$", "delete from t where day = date '2026-01-02'"].allSatisfy(has)); #expect(!["update t set a = null where id < 3", "update t set a = upper('x') where id = 20260102", "update t set a = 'x 1' where id = '7'", "delete from t where id = '0b1e5c3e-1f2a-4c3d-8e9f-001122334455'", "update t set a = 1 where b = 1.5 - 2 -- 01/02/2026"].contains(where: has))
    }
}
