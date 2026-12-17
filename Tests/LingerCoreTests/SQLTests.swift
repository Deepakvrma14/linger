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
        for s in ["copy t to stdout", "copy (select 1) to stdout (format csv)", "copy (select * from t where a = 'to') to stdout"] { #expect(one(s).purpose == .reads, "\(s)") }
        for s in ["copy t from stdin", "copy t to '/tmp/x'", "copy (select stdout from t) to program 'sh'", "copy t (stdout) from '/tmp/x'"] { #expect(one(s).purpose == .changes, "\(s)") }
    }
    @Test func knowsWhatIsAboutATransaction() {
        for s in ["begin", "start transaction", "commit", "end", "abort", "rollback", "rollback to a", "savepoint a", "release a", "prepare transaction 'x'", "commit prepared 'x'", "set transaction read only", "set local transaction isolation level serializable", "set transaction_read_only = on", "SET LOCAL transaction_isolation to 'serializable'"] { #expect(one(s).isAboutTransaction, "\(s)") }
        for s in ["select 1", "prepare a as select 1", "set x = 1", "set local x = 1", "set session characteristics as transaction read only", "set default_transaction_read_only = on", "update t set a = 1 where b", "start_it()"] { #expect(!one(s).isAboutTransaction, "\(s)") }
        for s in ["begin", "start transaction", "savepoint a", "release a", "set transaction isolation level serializable", "set local transaction read only"] { #expect(one(s).leavesDataAlone && !one(s).canChangeTables, "\(s)") }; for s in ["commit", "rollback", "rollback to a", "set search_path to x", "select 1", "update t set a = 1 where b"] { #expect(!one(s).leavesDataAlone, "\(s)") }
    }
    @Test func knowsWhatIsKeptAndWhatMakesTables() {
        func one(_ s: String) -> SQLStatement { SQLText(s).statements[0] }
        for s in ["commit", "end", "COMMIT work", "commit prepared 'x'", "prepare transaction 'x'"] { #expect(one(s).isCommit, "\(s)") }; for s in ["rollback", "begin", "prepare a as select 1", "select 'commit'"] { #expect(!one(s).isCommit, "\(s)") }
        for s in ["create table a ()", "drop view v", "alter table a add b int", "select * into a from b", "select make_one()", "do $$ begin end $$", "call make_it()", "rollback", "commit", "set search_path to x", "refresh materialized view v", "comment on table a is 'b'", "grant select on a to b"] { #expect(one(s).canChangeTables, "\(s)") }
        for s in ["insert into a values (1)", "update a set b = 1 where c", "delete from a where b", "with x as (delete from a returning *) select * from x", "merge into a using b on c when matched then do nothing", "copy a to stdout", "truncate a", "begin", "savepoint a", "release a", "explain analyze delete from a", "show x", "vacuum a", "analyze"] { #expect(!one(s).canChangeTables, "\(s)") }
    }
    @Test func knowsWhatCanHaveDoneSomethingAlready() {
        for s in ["call a()", "do $$ begin end $$", "vacuum t", "reindex table t", "create index concurrently on t (a)", "refresh materialized view concurrently m"] { #expect(!one(s).isAllOrNothing, "\(s)") }
        for s in ["update t set a = 1", "insert into t select 1", "create index on t (a)", "select 'concurrently'", "delete from \"concurrently\""] { #expect(one(s).isAllOrNothing, "\(s)") }
    }
    @Test func knowsWhatLastsAsLongAsTheConnection() {
        for s in ["set search_path to x", "set role me", "set session x = 1", "set time zone 'utc'", "reset x", "prepare a as select 1", "listen x", "create temp table t ()", "create local temporary table t as select 1", "create temporary view v as select 1", "select * into temp x from t", "select set_config('a', 'b', false)", "select pg_advisory_lock(1)", "select pg_catalog.set_config('a', 'b', false)", "load 'x'"] { #expect(one(s).lastsWithConnection, "\(s)") }
        for s in ["set local x = 1", "set transaction read only", "set constraints all deferred", "select 1", "create table temp_x ()", "select 'set_config'", "update t set temp = 1 where a", "prepare transaction 'x'", "begin"] { #expect(!one(s).lastsWithConnection, "\(s)") }
    }
    @Test func keepsSecretsToItself() {
        for s in ["alter user me password 'x'", "update users set password_hash = crypt('x', gen_salt('bf')) where id = 1", "create user a with encrypted password 'x'", "select * from users where api_token = 'abcdef1234'", "update keys set secret='abcdefgh' where id = 1", "select dblink_connect('postgres://me:x@host/db')", "select dblink('host=x password=y', 'select 1')", "insert into s (access_key, b) values ('AKIAIOSFODNN7EXAMPLE', 1)", "select set_config('app.jwt_secret', 'abcdefgh', false)"] { #expect(holdsSecret(s), "\(s)") }
        for s in ["select * from users where id = 1", "select token_count from usage where day = '2026-01-01'", "select secret is null from keys", "select * from tokens order by id", "select * from tokens where kind = 'web'", "select count(*) from users where name = 'Secretary'"] { #expect(!holdsSecret(s), "\(s)") }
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
    @Test func knowsWhereARowComesFrom() {
        for s in ["select * from users", "select id, lower(name) from shop.users u where a = 1 order by b limit 3", "table users", "select id from \"users\" where a in (1, 2)", "select id from USERS", "select o.id, u.id, u.name from orders o join users u on u.id = o.user_id where u.id in (2, 3)", "select x.id, o.id from (select * from users) x, orders o", "select distinct on (status) id from users"] { #expect(one(s).hasOnce("users"), "\(s)") }
        // Here the values of one row can come from several of its rows, and changing the wrong one would be worse than not being able to.
        for s in ["select a.id, b.name from users a join users b on true", "select a.id, b.name from users a, shop.users b", "with u as (select * from users) select a.id, b.name from u a, u b", "select id from users where a = (select max(a) from users)", "select a.id, b.name from users a, \"users\" b", "select * from orders", "update users set a = 1"] { #expect(!one(s).hasOnce("users"), "\(s)") }
    }
    @Test func writesNamesAndTexts() {
        #expect(sqlName("users") == "users" && sqlName("order") == "\"order\"" && sqlName("createdAt") == "\"createdAt\"" && sqlName("a b\"c") == "\"a b\"\"c\"" && sqlName("1a") == "\"1a\"" && sqlName("a1_$") == "a1_$" && sqlName("né") == "\"né\"" && sqlName("") == "\"\"")
        #expect(sqlText("it's") == "'it''s'" && sqlText("a\\b") == "E'a\\\\b'" && sqlText("") == "''")
        #expect(unquoted("\"a\"\"b\"") == "a\"b" && unquoted("Users") == "users" && unquoted("'it''s'") == "it's" && unquoted("E'a\\\\b\\n'") == "a\\b\n" && unquoted("$x$a'b$x$") == "a'b" && unquoted("x'1F'") == nil)
        for s in ["it's", "a\\'b", "\\", "'", "\n\t", "😀"] { #expect(unquoted(sqlText(s)) == s, "\(s)") }
    }
}
