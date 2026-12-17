import Testing
@testable import LingerCore

private func words(_ text: String) -> String { let t = SQLText(text); return t.tokens.filter { $0.kind != .space }.map { "\($0.kind) \(t[$0])" }.joined(separator: "|") }
private func split(_ text: String) -> [String] { SQLText(text).statements.map(\.text) }
private func one(_ text: String) -> SQLStatement { SQLText(text).statements[0] }

@Suite struct SQLTests {
    @Test func tellsTheWordsApart() {
        #expect(words("select a, \"b c\" from t -- x\nwhere a >= 1.5e3") == "keyword select|word a|symbol ,|name \"b c\"|keyword from|word t|comment -- x|keyword where|word a|symbol >=|number 1.5e3")
        #expect(words("'it''s' E'a\\'b' $1 $$a;b$$ $x$ $$ $x$") == "text 'it''s'|text E'a\\'b'|parameter $1|text $$a;b$$|text $x$ $$ $x$")
        #expect(words("a::text->>'k' /* x /* y */ z */ ilike") == "word a|symbol ::|word text|symbol ->>|text 'k'|comment /* x /* y */ z */|keyword ilike")
        #expect(words("prix€ = 'né' and u.id=-1") == "word prix€|symbol =|text 'né'|keyword and|word u|symbol .|word id|symbol =|symbol -|number 1")
        #expect(words("a--b\n'open") == "word a|comment --b|text 'open" && words("1-/*x*/2") == "number 1|symbol -|comment /*x*/|number 2")
        #expect(words("") == "" && words("a$b x'1F' e") == "word a$b|text x'1F'|word e")
    }
    @Test func knowsWhereEachWordStands() {
        let t = SQLText("né 'ü😀' x"); #expect(t.tokens.map(\.range) == [0..<2, 2..<3, 3..<8, 8..<9, 9..<10] && t.tokens.map { t[$0] } == ["né", " ", "'ü😀'", " ", "x"])
    }
    @Test func splitsStatements() {
        #expect(split("select 1; select ';' ;; \n -- nothing\n") == ["select 1", "select ';'"])
        #expect(split("select 1 -- a;b\n, 2") == ["select 1 -- a;b\n, 2"] && split("do $$ begin; end $$; select 2") == ["do $$ begin; end $$", "select 2"])
        #expect(split("create rule r as on insert to t do (select 1; select 2); select 3") == ["create rule r as on insert to t do (select 1; select 2)", "select 3"])
        #expect(split("create function f() returns int begin atomic select case when true then 1 end; select 2; end; select 3") == ["create function f() returns int begin atomic select case when true then 1 end; select 2; end", "select 3"])
        #expect(split("begin; update t set a = 1; commit") == ["begin", "update t set a = 1", "commit"] && split("-- only words") == [])
        let t = SQLText("  select 1;\n/* b */ select 2"); #expect(t.statements.map(\.start) == [2, 12] && t.statements[1].text == "/* b */ select 2")
    }
    @Test func knowsWhatAStatementDoes() {
        for s in ["select 1", "(select 1) union select 2", "with a as (select 1) select * from a", "table t", "values (1)", "show all", "explain update t set a = 1", "/* delete */ select 'delete'", "explain (analyze) select 1", "select * from t for update"] { #expect(one(s).purpose == .reads, "\(s)") }
        for s in ["update t set a = 1 where b", "with a as (delete from t returning *) select * from a", "with a as (select 1) insert into t select * from a", "select * into x from t", "explain analyze delete from t where a", "explain (analyze, buffers) update t set a = 1 where b", "create table t ()", "vacuum", "do $$ $$", "call x()", "merge into t using s on true when matched then delete"] { #expect(one(s).purpose == .changes, "\(s)") }
        #expect(one("begin").purpose == .begins && one("start transaction read only").purpose == .begins)
        for s in ["commit", "end", "rollback", "abort", "commit and chain"] { #expect(one(s).purpose == .ends, "\(s)") }
        for s in ["savepoint a", "release a", "rollback to a", "rollback transaction to savepoint a", "set x = 1", "reset all"] { #expect(one(s).purpose == .session, "\(s)") }
        #expect(one("explain (analyze false) delete from t").purpose == .reads, "nothing is run then")
    }
    @Test func warnsBeforeSomethingThatHurts() {
        #expect(one("delete from users").risk == "This deletes every row in users." && one("delete from only \"My T\" u").risk == "This deletes every row in My T.")
        #expect(one("update shop.users set a = (select 1 from x where y)").risk == "This changes every row in users.")
        #expect(one("with a as (select 1 where true) delete from users").risk == "This deletes every row in users.")
        #expect(one("with d as (delete from users returning *) select * from d where a").risk == "This deletes every row in users.")
        #expect(one("truncate table a, b").risk == "This empties a." && one("drop table if exists users cascade").risk == "This deletes the table users for good." && one("drop materialized view v").risk == "This deletes the materialized view v for good.")
        #expect(one("alter table users add x int, drop column y").risk == "This deletes the column y of users for good.")
        for s in ["delete from users where id = 1", "update users set a = 1 where b", "select 1", "insert into t values (1)", "alter table t drop constraint x", "explain delete from t", "create table t (a int)", "alter table t alter a drop not null", "merge into t using s on true when matched then delete"] { #expect(one(s).risk == nil, "\(s)") }
    }
    @Test func knowsWhenEachRowIsARow() {
        for s in ["select * from users", "select id, lower(name) from shop.users u where a = 1 order by b limit 3", "select id from users as u", "table users", "select id from \"users\" where a in (1, 2)"] { #expect(one(s).readsOneTable, "\(s)") }
        // Here one row can be made of several, and changing the wrong one would be worse than not being able to.
        for s in ["select a.id, b.name from users a join users b on true", "select a.id, b.name from users a, users b", "with u as (select * from users) select * from u", "select * from (select * from users) x", "select id from users where a = (select 1)", "select id from users union select 1", "select max(id) from users group by a", "select distinct a from users", "update users set a = 1", "select 1", "select * from users having true", "select * from users natural join x"] { #expect(!one(s).readsOneTable, "\(s)") }
    }
    @Test func writesNamesAndTexts() {
        #expect(sqlName("users") == "users" && sqlName("order") == "\"order\"" && sqlName("createdAt") == "\"createdAt\"" && sqlName("a b\"c") == "\"a b\"\"c\"" && sqlName("1a") == "\"1a\"" && sqlName("a1_$") == "a1_$" && sqlName("né") == "\"né\"" && sqlName("") == "\"\"")
        #expect(sqlText("it's") == "'it''s'" && sqlText("a\\b") == "E'a\\\\b'" && sqlText("") == "''")
        #expect(unquoted("\"a\"\"b\"") == "a\"b" && unquoted("Users") == "users" && unquoted("'it''s'") == "it's" && unquoted("E'a\\\\b\\n'") == "a\\b\n" && unquoted("$x$a'b$x$") == "a'b" && unquoted("x'1F'") == nil)
        for s in ["it's", "a\\'b", "\\", "'", "\n\t", "😀"] { #expect(unquoted(sqlText(s)) == s, "\(s)") }
    }
}
