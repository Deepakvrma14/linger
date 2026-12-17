import Foundation
import Testing
@testable import LingerCore

private func table(_ id: UInt32, _ name: String, schema: String = "public", rows: Double = 500, isVisible: Bool = true, kind: Relation.Kind = .table) -> Relation { Relation(id: id, schema: schema, name: name, kind: kind, rows: rows, isVisible: isVisible) }
private let users = table(1, "users"), orders = table(2, "orders"), order = table(3, "order"), audit = table(4, "log", schema: "audit", isVisible: false), big = table(5, "events", rows: 5_000_000), view = table(6, "people", kind: .view)
private let catalog = Catalog(version: 160004, relations: [users, orders, order, audit, big, view])
private func column(_ name: String, _ type: String, required: Bool = false) -> Column { Column(number: 1, name: name, type: type, kind: ValueKind(type: type), isRequired: required) }
private let facts = TableFacts(columns: [column("id", "bigint", required: true), column("email", "text", required: true), column("status", "character varying(20)"), column("age", "integer"), column("created_at", "timestamp with time zone"), column("isActive", "boolean"), column("data", "jsonb"), column("ref", "uuid"), column("d", "integer"), column("weight", "real"), column("path", "ltree")], primaryKey: ["id"])

private func look(_ conditions: [Condition] = [], search: String = "", order: [Look.Order] = [], limit: Int? = nil, of t: Relation = users) -> Look { Look(table: t.tableName, conditions: conditions, search: search, order: order, limit: limit) }
private func sql(_ l: Look) -> String { l.sql(in: catalog, facts)! }
private func read(_ text: String) -> Look? { SQLText(text).statements.first.flatMap { Look(reading: $0, in: catalog, facts) } }

@Suite struct LookTests {
    @Test func writesWhatIsLookedAt() {
        #expect(sql(look()) == "select * from users" && sql(look(of: order)) == "select * from \"order\"" && sql(look(of: audit)) == "select * from audit.log")
        #expect(sql(look([.test("status", .is, "it's")], order: [.init("created_at", isDown: true), .init("id")], limit: 10)) == "select * from users where status = 'it''s' order by created_at desc, id limit 10")
        #expect(sql(look(order: [.init("age", isDown: true, nullsLast: true)])) == "select * from users order by age desc nulls last")
        #expect(sql(look([.test("age", .more, "3"), .sql("a or b"), .sql("c = 1")])) == "select * from users where age > 3 and (a or b) and c = 1", "brackets only where they are needed")
        #expect(sql(look([.test("age", .is, "3")], search: "50%_a b")) == #"select * from users where age = 3 and (users.*)::text ilike E'%50\\%\\_a b%'"#)
    }
    @Test func writesEachKindOfCondition() {
        func one(_ c: Condition) -> String { String(sql(look([c])).dropFirst("select * from users where ".count)) }
        #expect(one(.test("id", .is, "42")) == "id = 42" && one(.test("id", .is, "x")) == "id = 'x'" && one(.test("email", .is, "42")) == "email = '42'" && one(.test("isActive", .is, "t")) == "\"isActive\" = true" && one(.test("age", .is, "-1.5")) == "age = -1.5")
        #expect(one(.test("email", .isNot, "a")) == "email <> 'a'" && one(.test("status", .isNot, "a")) == "status is distinct from 'a'", "a column that can be null keeps its nulls")
        #expect(one(.test("email", .contains, "a%")) == #"email ilike E'%a\\%%'"# && one(.test("id", .contains, "4")) == "id::text ilike '%4%'" && one(.test("status", .lacks, "a")) == "(status ilike '%a%') is not true" && one(.test("email", .lacks, "a")) == "email not ilike '%a%'" && one(.test("email", .begins, "a")) == "email ilike 'a%'")
        #expect(one(.test("age", .less, "3")) == "age < 3" && one(.test("age", .atLeast, "3")) == "age >= 3" && one(.test("age", .atMost, "3")) == "age <= 3" && one(.test("created_at", .more, "2026-01-01")) == "created_at > '2026-01-01'" && one(.test("weight", .is, "0.1")) == "weight = '0.1'", "a number like 0.1 is a slightly different one in such a column")
        #expect(one(.test("age", .isNull)) == "age is null" && one(.test("age", .isNotNull)) == "age is not null")
    }
    @Test func readsBackWhatItWrote() {
        let all: [Condition] = [.test("id", .is, "42"), .test("status", .is, "it's"), .test("isActive", .is, "true"), .test("email", .isNot, "a"), .test("status", .isNot, "a"), .test("email", .contains, "a%_\\"), .test("id", .contains, "4"), .test("status", .lacks, "a b"), .test("email", .lacks, "c"), .test("email", .begins, "a"), .test("age", .more, "-3"), .test("age", .less, "3"), .test("age", .atLeast, "3"), .test("created_at", .atMost, "2026-01-01 10:00"), .test("age", .isNull), .test("age", .isNotNull), .sql("lower(email) = 'x'"), .sql("a or b")]
        for c in all { #expect(read(sql(look([c]))) == look([c]), "\(sql(look([c]))) is \(String(describing: read(sql(look([c]))))) ") }
        let whole = look(all, search: "x%y", order: [.init("age", isDown: true, nullsLast: true), .init("isActive")], limit: 5); #expect(read(sql(whole)) == whole)
        #expect(read(sql(look(of: audit))) == look(of: audit) && read(sql(look(of: order))) == look(of: order))
    }
    @Test func readsWhatSomeoneTyped() {
        #expect(read("SELECT * FROM Users WHERE Status='a' AND id BETWEEN 1 AND 5 ORDER BY id DESC LIMIT 3;") == look([.test("status", .is, "a"), .sql("id BETWEEN 1 AND 5")], order: [.init("id", isDown: true)], limit: 3))
        #expect(read("select * from public.users where (status = 'a' or id in (1, 2 and 3)) and not b") == look([.sql("status = 'a' or id in (1, 2 and 3)"), .sql("not b")]))
        #expect(read("select * from users where status = 'a' or b and c") == look([.sql("status = 'a' or b and c")]))
        #expect(read("table users") == look() && read("select * from \"users\" order by id asc") == look(order: [.init("id")]) && read("select * from users where id != 4") == look([.test("id", .isNot, "4")]))
        #expect(read("select * from users where case when a and b then c end and d = 1") == look([.sql("case when a and b then c end"), .test("d", .is, "1")]))
        for s in ["select id from users", "select * from users u", "select * from users, orders", "select * from users join orders on true", "select * from nothing", "select distinct * from users", "select * from users group by id", "select * from users order by lower(email)", "select * from users order by 1", "select * from users offset 3", "select * from users where", "select * from users limit all", "select * from log", "select * from users for update", "select *, 1 from users", "select * from users union select 1", "select * from only users", "insert into users values (1)", "select * from users order by id nulls first"] { #expect(read(s) == nil, "\(s)") }
        #expect(read("select * from users where a = 1 order by id limit 3 offset 2") == nil)
    }
    @Test func neverChangesWhatSomeoneTyped() {
        // Both leave out what is null, and the words for a click don't.
        #expect(read("select * from users where status <> 'a'") == look([.sql("status <> 'a'")]) && read("select * from users where status not ilike '%a%'") == look([.sql("status not ilike '%a%'")]) && read("select * from users where email <> 'a' and email != 'b'") == look([.test("email", .isNot, "a"), .test("email", .isNot, "b")]), "where nothing is null, it is the same")
        #expect(read("select * from users where status is distinct from 'a'") == look([.test("status", .isNot, "a")]) && read("select * from users where weight = 0.1") == look([.sql("weight = 0.1")]) && read("select * from users where email = 5") == look([.sql("email = 5")]), "the server will say what is wrong with it")
        for typed in ["status <> 'a'", "weight = 0.1", "email = 5", "id = '5'", "\"isActive\" = 't'", "age = 3", "users.age > 3", "email ilike 'a%'"] { let l = read("select * from users where " + typed); #expect(l != nil, "\(typed)"); let again = SQLText(sql(l!)).tokens.map(\.value).joined(separator: " "); #expect(again.hasSuffix(SQLText(typed.replacingOccurrences(of: "users.", with: "")).tokens.map(\.value).joined(separator: " ")), "\(typed) became \(sql(l!))") }
        // A column that isn't there must not be dropped with its condition, and the server knows some that aren't listed.
        for s in ["select * from users where emial = 'a'", "select * from users order by emial", "select * from users where ctid = '(0,1)'", "select * from users where id = 1 and xmin is not null"] { #expect(read(s) == nil, "\(s)") }
        // Something could hide behind it.
        for s in ["select * from users where (true; commit; drop table users)", "select * from users where a = (1;2)"] { #expect(read(s) == nil, "\(s)") }; #expect(read("select * from users where email = 'a;b'") == look([.test("email", .is, "a;b")]))
    }
    @Test func findsWordsInAnyColumn() {
        // Inside a whole row, the server writes some signs twice.
        for (words, inside) in [("say \"hi\"", #"say ""hi"""#), (#"C:\new"#, #"C:\\\\new"#), ("50%", #"50\%"#)] { let s = sql(look(search: words)); #expect(SQLText(s).tokens.last.flatMap { unquoted($0.value) } == "%" + inside + "%", "\(s)"); #expect(read(s) == look(search: words), "\(s)") }
    }
    @Test func aDayIsAWholeDay() {
        func meant(_ column: String, _ test: Condition.Test, _ value: String) -> [Condition] { Condition.meant(column, test, value, facts) }
        #expect(meant("created_at", .is, "2026-12-31") == [.test("created_at", .atLeast, "2026-12-31"), .test("created_at", .less, "2027-01-01")] && meant("created_at", .more, "2026-12-17") == [.test("created_at", .atLeast, "2026-12-18")] && meant("created_at", .atMost, "2026-12-17") == [.test("created_at", .less, "2026-12-18")])
        #expect(meant("created_at", .less, "2026-12-17") == [.test("created_at", .less, "2026-12-17")] && meant("created_at", .atLeast, "2026-12-17") == [.test("created_at", .atLeast, "2026-12-17")] && meant("created_at", .atMost, "2026-12-17 10:00") == [.test("created_at", .atMost, "2026-12-17 10:00")] && meant("created_at", .is, "2026-02-30") == [.test("created_at", .is, "2026-02-30")] && meant("age", .is, "3") == [.test("age", .is, "3")])
        #expect(dayAfter("2028-02-28 23:59:59+01") == "2028-02-29" && dayAfter("infinity") == nil)
    }
    @Test func goesOnWithMore() {
        #expect(look(order: [.init("created_at", isDown: true)]).page(in: catalog, facts, from: 200, count: 201) == "select * from users order by created_at desc, id desc limit 201 offset 200", "rows with the same date keep their order")
        #expect(look(order: [.init("id")]).page(in: catalog, facts, from: 0, count: 201) == "select * from users order by id limit 201")
        #expect(look(limit: 250).page(in: catalog, facts, from: 200, count: 201) == "select * from users order by id limit 50 offset 200" && look().count(in: catalog, facts) == "select count(*) from users" && look([.test("age", .is, "3")], order: [.init("id")]).count(in: catalog, facts) == "select count(*) from users where age = 3")
        let old = Catalog(version: 120000, relations: [users]); #expect(look(order: [.init("created_at", isDown: true)]).page(in: old, facts, from: 0, count: 5) == "select * from users order by created_at desc limit 5" && look().page(in: old, facts, from: 0, count: 5) == "select * from users order by id limit 5", "older servers would sort the whole table for it")
    }
    @Test func opensWithTheNewestFirst() {
        func opening(_ t: Relation, _ f: TableFacts) -> [Look.Order] { Look.opening(t, f).order }
        #expect(opening(users, facts) == [.init("created_at", isDown: true, nullsLast: true)], "small, so any date will do")
        var certain = facts; certain.columns[4].isRequired = true; #expect(opening(users, certain) == [.init("created_at", isDown: true)])
        #expect(opening(big, facts) == [.init("id", isDown: true)], "sorting millions by a column without an index would take long")
        var indexed = facts; indexed.indexes = [Index(name: "i", columns: ["created_at"], text: "")]; #expect(opening(big, indexed) == [.init("created_at", isDown: true)])
        #expect(opening(big, TableFacts(columns: facts.columns)) == [] && opening(users, TableFacts(columns: [column("a", "text")])) == [] && opening(view, facts) == [], "a view can be slow to sort")
        var updated = facts; updated.columns[4].name = "updated_at"; #expect(opening(users, updated) == [.init("id", isDown: true)], "not by something that changes all the time")
        var named = facts; named.columns[4].name = "insertedAt"; #expect(opening(users, named) == [.init("insertedAt", isDown: true, nullsLast: true)])
    }
    @Test func sortsByAClick() {
        var l = look(order: [.init("created_at", isDown: true)])
        l.sort(by: "age", users, facts); #expect(l.order == [.init("age")]); l.sort(by: "age", users, facts); #expect(l.order == [.init("age", isDown: true, nullsLast: true)])
        l.sort(by: "age", users, facts); #expect(l.order == Look.opening(users, facts).order, "and then as it was at first")
        l.sort(by: "id", big, facts); l.sort(by: "id", big, facts); #expect(l.order == [.init("id", isDown: true)], "it is never null")
        l.sort(by: "age", big, facts); l.sort(by: "age", big, facts); #expect(l.order == [.init("age", isDown: true)], "an index is no help for nulls last")
        l.sort(by: "created_at", users, facts); l.sort(by: "created_at", users, facts); #expect(l.order[0].isDown); l.sort(by: "created_at", users, facts); #expect(l.order == [.init("created_at")], "going back to the beginning would change nothing here")
    }
    @Test func saysConditionsInWords() {
        func said(_ c: Condition) -> String { let w = c.words(facts); return [w.column, w.test, w.value].joined(separator: "|") }
        #expect(said(.test("status", .is, "active")) == "status|is|active" && said(.test("created_at", .more, "2026-01-01")) == "created_at|after|2026-01-01" && said(.test("age", .more, "3")) == "age|over|3" && said(.test("age", .isNull)) == "age|is null|" && said(.sql("a or b")) == "||a or b" && said(.test("status", .is, "")) == "status|is|empty text")
    }
    @Test func changesSomeValuesOfARow() {
        let row: [String: String?] = ["id": "7", "email": "a", "status": nil, "age": "3"]; func change(_ values: (String, String?)..., of r: [String: String?]? = nil, in t: Relation = users, by f: TableFacts? = nil) -> RowChange? { var c = RowChange(t, f ?? facts, row: r ?? row); for v in values { c?.set(v.0, to: v.1) }; return c }
        #expect(change(("status", "it's"))?.sql == "update users set status = 'it''s' where id = 7" && change(("email", nil))?.sql == "update users set email = null where id = 7" && change(("age", "4"))?.sql == "update users set age = 4 where id = 7" && change(("age", ""))?.sql == "update users set age = null where id = 7", "a number can't be an empty text")
        let two = change(("status", "new"), ("age", "4"), ("status", "newer")); #expect(two?.sql == "update users set status = 'newer', age = 4 where id = 7" && two?.check == "select status, age from public.users where id = 7" && two?.hold == "for no key update" && two?.expected == [nil, "3"]); #expect(two?["status"] == .some("newer") && two?["email"] == nil && two?.fits(["id": "7"]) == true && two?.fits(["id": "8"]) == false && two?.fits(["email": "a"]) == false)
        #expect(change(("age", "4"), ("age", "3"))?.isEmpty == true && change(("status", nil))?.isEmpty == true && two?.isEmpty == false, "as it was, so there is nothing to do")
        #expect(change(of: ["email": "a"]) == nil && change(by: TableFacts(columns: facts.columns)) == nil, "without knowing which row it is, there is nothing to write")
        var both = facts; both.primaryKey = ["id", "email"]; #expect(change(("age", "4"), in: audit, by: both)?.sql == "update audit.log set age = 4 where id = 7 and email = 'a'")
    }
    @Test func takesARowOutOrAddsOne() {
        let row: [String: String?] = ["id": "7", "email": "a", "status": nil], gone = RowChange(users, facts, row: row, kind: .gone), new = RowChange(users, facts, row: ["email": "a", "status": nil], kind: .new)
        #expect(gone?.sql == "delete from users where id = 7" && gone?.isEmpty == false && new?.sql == "insert into users (email, status) values ('a', null)" && new?.isEmpty == false && new?.fits(row) == false && new?.check == nil && new?.look == nil)
        #expect(gone?.check == "select id, email, status from public.users where id = 7" && gone?.hold == "for update" && gone?.told == ["id", "email", "status"] && gone?.expected == ["7", "a", nil], "whoever deletes a row has seen all of it")
        #expect(new == new && new != RowChange(users, facts, row: ["email": "a", "status": nil], kind: .new), "two that are the same in everything are still two")
    }
    @Test func isSentWithItsSchema() {
        var c = RowChange(users, facts, row: ["id": "7", "email": "a"])!; c.set("email", to: "b"); let gone = RowChange(users, facts, row: ["id": "7"], kind: .gone)!, new = RowChange(users, facts, row: ["email": "a"], kind: .new)!
        #expect(c.sql == "update users set email = 'b' where id = 7" && c.exact == "update public.users set email = 'b' where id = 7" && gone.exact == "delete from public.users where id = 7" && new.exact == "insert into public.users (email) values ('a')", "what stands in the line is shorter")
        #expect(c.look == "select from public.users where id = 7" && gone.look == c.look); let there = RowChange(audit, facts, row: ["id": "7"], kind: .gone)!; #expect(there.sql == there.exact)
    }
    @Test func knowsTheWayBack() {
        var c = RowChange(users, facts, row: ["id": "7", "email": "a", "status": nil])!; c.set("status", to: "a very long status"); c.set("email", to: "b")
        // The server can have made something else of it.
        let back = c.reverse(stored: ["id": "7", "email": "b", "status": "a very long"]); #expect(back?.sql == "update users set status = null, email = 'a' where id = 7" && back?.expected == ["a very long", "b"])
        var key = RowChange(users, facts, row: ["id": "7", "email": "a"])!; key.set("id", to: "8"); #expect(key.sql == "update users set id = 8 where id = 7" && key.reverse(stored: ["id": "8", "email": "a"])?.sql == "update users set id = 7 where id = 8")
        #expect(c.reverse(stored: ["id": "7", "email": "a", "status": nil]) == nil, "nothing has come of it"); #expect(RowChange(users, facts, row: ["email": "a"], kind: .new)?.reverse(stored: ["id": "9", "email": "a"])?.sql == "delete from users where id = 9" && RowChange(users, facts, row: ["id": "7"], kind: .gone)?.reverse(stored: ["id": "7"]) == nil)
    }
    /// Once everything is done, the row is looked at again. By then it can have another key, and a new one has hardly had any before.
    @Test func looksAtTheRowOnceMoreAtTheEnd() {
        var c = RowChange(users, facts, row: ["id": "7", "email": "a", "status": nil])!; c.set("email", to: "b"); #expect(c.final(["id": "7", "email": "B", "status": nil]) == "select id, email, status from public.users where id = 7" && c.final([:]) == c.final(["id": "7"]))
        c.set("id", to: "8"); #expect(c.final(["id": "8", "email": "B"]) == "select id, email, status from public.users where id = 8")
        let new = RowChange(users, facts, row: ["email": "a"], kind: .new)!; #expect(new.final(["id": "9", "email": "a"])?.hasPrefix("select id, email, status, age, created_at, \"isActive\"") == true && new.final(["id": "9"])?.hasSuffix(" from public.users where id = 9") == true && new.final(["email": "a"]) == nil, "nobody knows which one it is")
        #expect(RowChange(users, facts, row: ["id": "7"], kind: .gone)?.final(["id": "7"]) == nil)
    }
    /// Other rows can only follow when it is a value by which they name this one.
    @Test func knowsWhatOthersNameItBy() {
        var f = facts; f.references = [Link(name: "o", columns: ["id"], table: 2, target: ["user_id"]), Link(name: "p", columns: ["email", "status"], table: 3, target: ["a", "b"])]; func change(_ column: String) -> Bool { var c = RowChange(users, f, row: ["id": "7", "email": "a", "status": "s", "age": "3"])!; c.set(column, to: "8"); return c.isNamedElse }
        #expect(change("id") && change("email") && change("status") && !change("age")); #expect(RowChange(users, f, row: ["id": "7"], kind: .gone)?.isNamedElse == false && RowChange(users, f, row: ["id": "7"], kind: .new)?.isNamedElse == false && RowChange(users, f, row: ["id": "7"])?.isNamedElse == false)
    }
    @Test func findsManyRowsAtOnce() {
        func keys(_ rows: [[String: String?]], _ names: [String] = ["id"]) -> String? { var f = facts; f.primaryKey = names; return f.keys(of: rows) }
        #expect(keys([["id": "7"]]) == "id = 7" && keys([["id": "7"], ["id": "8"], ["id": nil], ["email": "a"]]) == "id in (7, 8)" && keys([["email": "it's"], ["email": "b"]], ["email"]) == "email in ('it''s', 'b')" && keys([["id": "7", "isActive": "t"], ["id": "8", "isActive": "f"]], ["id", "isActive"]) == "(id, \"isActive\") in ((7, true), (8, false))")
        #expect(keys([]) == nil && keys([["id": nil], ["id": nil]]) == nil && keys([["id": "7"], ["id": "8"]], []) == nil); #expect(users.label == "users" && audit.label == "audit.log" && order.label == "order")
    }
    @Test func writesValuesForTheirColumns() {
        func value(_ column: String, _ v: String?) -> String { facts.written(v, for: column) }
        #expect(value("path", "") == "''" && value("path", "a.b") == "'a.b'" && value("status", "") == "''" && value("created_at", "") == "null" && value("ref", "") == "null" && value("data", "") == "null", "an empty text only means null where it can't mean itself")
        #expect(value("weight", "0.1") == "'0.1'" && value("weight", "") == "null" && value("age", "12") == "12" && value("age", "twelve") == "'twelve'" && value("age", nil) == "null" && value("age", "-12") == "-12")
        #expect(value("age", "40.5") == "40.5" && facts.stored("40.5", for: "age") == "'40.5'" && facts.stored("1e3", for: "age") == "'1e3'" && facts.stored("-12", for: "age") == "-12" && facts.stored(nil, for: "age") == "null" && facts.stored("", for: "age") == "null" && facts.stored("0.5", for: "weight") == "'0.5'", "the server would round it without a word")
        #expect(facts.delete(["id": "7"], in: users) == "delete from users where id = 7" && facts.insert(["id": "7", "email": "a", "status": nil], in: users) == "insert into users (id, email, status) values (7, 'a', null)" && facts.insert([:], in: users) == "insert into users default values")
    }
    @Test func onlyAFinishedIndexTellsRowsApart() throws {
        func facts(_ more: String) throws -> TableFacts { try TableFacts(json: #"{"columns":[{"number":1,"name":"code","type":"text","typeID":25,"isRequired":true}],"indexes":[{"name":"i","columns":["code"],"isUnique":true,"text":"CREATE UNIQUE INDEX"\#(more)}]}"#, enums: []) }
        #expect(try facts("").identity == ["code"]); #expect(try facts(#","isValid":true"#).identity == ["code"]); #expect(try facts(#","isValid":false"#).identity == [], "it was left half done, so there can be two of a kind")
    }
    @Test func readsTheCatalog() throws {
        let c = try Catalog(json: #"{"version":160004,"database":"shop","user":"me","relations":[{"id":16400,"schema":"public","name":"users","kind":"r","rows":12,"bytes":8192,"isVisible":true,"isReadable":true,"note":null},{"id":16401,"schema":"audit","name":"x","kind":"p","rows":-1,"bytes":0,"isVisible":false,"isReadable":false,"note":"old"}],"enums":[{"id":17000,"name":"mood","values":["ok","bad"]}]}"#)
        #expect(c.relations.map(\.sql) == ["users", "audit.x"] && c.relations[1].rows == nil && c.relations[0].rows == 12 && c.relations[1].kind == .partitioned && c.enums[0].values == ["ok", "bad"] && c.versionWords == "Postgres 16.4")
        let f = try TableFacts(json: #"{"columns":[{"number":1,"name":"id","type":"bigint","typeID":20,"isRequired":true,"standard":"nextval('x'::regclass)","note":null,"distinct":-1,"common":null},{"number":2,"name":"mood","type":"mood","typeID":17000,"isRequired":false,"standard":null,"note":"how","distinct":2,"common":["ok","bad"]},{"number":3,"name":"user_id","type":"bigint","typeID":20,"isRequired":false}],"keys":[{"kind":"p","name":"k","columns":["id"],"text":"PRIMARY KEY (id)"},{"kind":"f","name":"u","columns":["user_id"],"table":16400,"target":["id"],"text":"FOREIGN KEY"},{"kind":"c","name":"c","columns":["id"],"text":"CHECK (id > 0)"}],"references":[{"name":"r","table":16402,"columns":["thing_id"],"target":["id"]}],"indexes":[{"name":"i","columns":["id"],"isUnique":true,"isPrimary":true,"text":"CREATE UNIQUE INDEX","bytes":8192}]}"#, enums: c.enums)
        #expect(f.primaryKey == ["id"] && f.links == [Link(name: "u", columns: ["user_id"], table: 16400, target: ["id"])] && f.references == [Link(name: "r", columns: ["id"], table: 16402, target: ["thing_id"])] && f.checks == ["CHECK (id > 0)"] && f.columns.map(\.kind) == [.number, .choice, .number] && f.columns[1].values == ["ok", "bad"])
        #expect(f.link(of: "user_id")?.table == 16400 && f.link(of: "id") == nil && f.indexes[0].isPrimary)
    }
}
