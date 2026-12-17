import Testing
@testable import LingerCore

private let users = Relation(id: 1, name: "users", rows: 420), orders = Relation(id: 2, name: "orders", rows: 3000), odd = Relation(id: 3, name: "Order", rows: 2), log = Relation(id: 4, schema: "audit", name: "log", isVisible: false), active = Relation(id: 5, name: "active_users", kind: .view)
private let suggester = SQLSuggester(catalog: Catalog(version: 160000, relations: [active, log, odd, orders, users]), columns: [1: ["id", "email", "status", "created_at", "isOk"], 2: ["id", "user_id", "status", "total"], 4: ["id", "what"]],
    facts: [1: TableFacts(columns: [Column(number: 1, name: "status", type: "text", values: ["active", "pending", "it's"]), Column(number: 2, name: "email", type: "text")])], recent: [TableName(schema: "public", name: "orders")])
/// "|" is where the cursor stands.
private func list(_ text: String) -> [String] { let at = Array(text.utf16).firstIndex(of: 124)!; return suggester.suggest(SQLText(text.replacingOccurrences(of: "|", with: "")), at: at).list.map(\.text) }
private func taken(_ text: String, _ i: Int = 0) -> String { let at = Array(text.utf16).firstIndex(of: 124)!, t = text.replacingOccurrences(of: "|", with: ""), s = suggester.suggest(SQLText(t), at: at); var u = Array(t.utf16); u.replaceSubrange(s.range, with: Array(s.list[i].text.utf16)); return String(decoding: u, as: UTF16.self) }

@Suite struct SQLSuggestTests {
    @Test func tablesWhereTablesBelong() {
        #expect(list("select * from |") == ["orders", "users", "\"Order\"", "active_users", "audit.log"], "the ones used last, then the bigger ones"); #expect(list("select * from us|") == ["users", "active_users"] && list("update o|") == ["orders", "\"Order\""] && list("select * from users join or|") == ["orders", "\"Order\""] && list("delete from au|") == ["audit.log"] && list("select * from audit.|") == ["log"] && list("select * from users, or|").first == "orders")
        #expect(taken("select * from us|") == "select * from users" && taken("select * from \"Or|") == "select * from \"Order\"" && taken("select * from us| where a") == "select * from users where a")
    }
    @Test func columnsOfTheTablesInIt() {
        #expect(list("select em| from users") == ["email"] && list("select * from users where st|") == ["status"] && list("select * from users u where u.|") == ["id", "email", "status", "created_at", "\"isOk\""] && list("select * from users u where u.cr|") == ["created_at"])
        #expect(list("select * from users where at|") == ["created_at"], "also by a later part of the name"); #expect(list("select * from users where a|").contains("and") == false && list("select * from users where id = 1 a|").first == "and")
        #expect(list("select * from users u join orders as o on o.us|") == ["user_id"] && list("select * from users u join orders o on st|") == ["u.status", "o.status"], "both have it")
        #expect(list("update users set st|") == ["status"] && list("select * from users order by cr|") == ["created_at"] && list("insert into orders (to|") == ["total"])
    }
    @Test func saysWhatAColumnHolds() {
        func details(_ text: String) -> [String] { suggester.suggest(SQLText(text), at: text.utf16.count).list.map(\.detail) }
        #expect(details("select * from users where st") == ["text"] && details("select * from users u where u.em") == ["text"] && details("select * from orders where st") == [""], "only where it's known"); #expect(details("select * from users u join orders o on o.user") == [""] && details("select * from users u join orders o on em") == ["users"], "with several tables, which one it's in")
    }
    @Test func valuesThatAreThere() {
        #expect(list("select * from users where status = '|") == ["'active'", "'pending'", "'it''s'"] && list("select * from users where status = 'p|'") == ["'pending'"] && taken("select * from users where status = 'p|' and id = 1") == "select * from users where status = 'pending' and id = 1" && taken("select * from users where status in ('active', 'p|") == "select * from users where status in ('active', 'pending'")
        #expect(list("select * from users where email = 'x|").isEmpty && list("select 'sel|").isEmpty && list("select 1 -- sel|").isEmpty)
    }
    @Test(arguments: [("sel|", ["select"]), ("SEL|", ["SELECT"]), ("select * from users wh|", ["where"]), ("select * from users |", []), ("|", []), ("select|", []), ("select * from users where status|", [])] as [(String, [String])]) func wordsOfTheLanguage(_ text: String, _ words: [String]) { #expect(list(text) == words) }
    @Test(arguments: [("select * from users o|", "order by"), ("select * from users order by id d|", "desc"), ("select * from users where id is no|", "not null"), ("select cou| from users", "count(*)"), ("select * from users where id = 1 o|", "or")]) func theLikeliestWordFirst(_ text: String, _ word: String) { #expect(list(text).first == word) }
}
