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
        var w = Waiting(); #expect(w.takes(iso) && w.spell(as: iso) && w.spelling == iso); w.set([(task(1), "name")], to: "x"); #expect(w.takes(german) && w.spell(as: german) && w.spelling == german, "there is no date in it")
        w.set([(task(1), "due")], to: "05/06/2026"); #expect(!w.takes(iso) && !w.spell(as: iso) && w.spelling == german && w.takes(german)); w.leave([(task(1), "due")]); #expect(!w.takes(iso), "one step back, and it is there again"); w.takeBackLast(); w.takeBackLast(); #expect(w.takes(iso)); w.takeBackAll(); #expect(w.takes(iso))
        // A row that goes has to be as it was in all of its columns.
        w.remove([task(2)]); #expect(!w.takes(iso)); w.takeBackAll(); w.add(RowChange(tasks, facts, row: ["name": "n"], kind: .new)!); #expect(w.takes(iso)); w.add(RowChange(tasks, facts, row: ["due": "05/06/2026"], kind: .new)!); #expect(!w.takes(iso)); w.takeBackAll()
        w.set([(Waiting.Row(table: shifts, facts: days, row: ["day": "01/02/2026", "who": nil]), "who")], to: "x"); #expect(!w.takes(iso), "its key is a day")
    }
    /// An open cell belongs to a row that has been saved meanwhile. When that was written in another way, it stays as it is.
    @Test func whatIsWrittenDifferentlyIsntTakenOver() {
        let mine = Waiting.Row(table: tasks, facts: facts, row: ["id": "1", "name": "a", "due": "01/02/2026"], spelling: german); var c = RowChange(tasks, facts, row: mine.row)!; c.set("due", to: "05/06/2026")
        #expect(mine.after([c], [["id": "1", "due": "05/06/2026"]], as: german).row["due"] == "05/06/2026" && mine.after([c], [["id": "1", "due": "2026-06-05"]], as: iso).row["due"] == "01/02/2026")
    }
}
