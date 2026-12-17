import Foundation
import LingerCore
import Testing
@testable import Linger

@Suite(.enabled(if: LivePostgres.isInstalled)) struct PostgresTests {
    private func connect(_ database: String = "shop", _ more: [String: String] = [:]) async throws -> Postgres {
        let library = try #require(PostgresLibrary.find(beside: LivePostgres.programs + "/psql")), p = Postgres(library)
        try await p.open(["host": LivePostgres.folder, "user": "me", "dbname": database].merging(more) { $1 }); return p
    }
    private func problem(_ p: Postgres, _ sql: String) async -> Postgres.Problem? { do { _ = try await p.run(sql); return nil } catch { return error } }

    @Test func readsRows() async throws {
        let p = try await connect(), a = try await p.run("select id, name, note, is_active, null as nothing, 'né 😀' as odd, '' as empty from users order by id limit 2")
        #expect(a.columns.map(\.name) == ["id", "name", "note", "is_active", "nothing", "odd", "empty"] && a.columns.map(\.type) == [20, 25, 25, 16, 25, 25, 25] && a.columns[0].number == 1 && a.columns[0].table != 0 && a.columns[4].table == 0)
        #expect(a.rows == [["1", "Ben Meyer", nil, "t", nil, "né 😀", ""], ["2", "Chitra Iyer", nil, "t", nil, "né 😀", ""]] && !a.hasMore && a.command == "SELECT 2" && a.seconds < 2, "\(a.rows)"); p.close()
    }
    @Test func stopsWhenThereIsEnough() async throws {
        let p = try await connect(), start = Date(), a = try await p.run("select i, repeat('x', 100) from (select generate_series(1, 200000000) i) x", limit: 1000)
        #expect(a.rows.count == 1000 && a.hasMore && a.rows.last?[0] == "1000" && Date().timeIntervalSince(start) < 4, "\(Date().timeIntervalSince(start))")
        #expect(try await p.run("select 1").rows == [["1"]] && p.transaction == .none, "the connection goes on")
        #expect(try await p.run("select i from generate_series(1, 1000) i", limit: 1000).hasMore == false)
        // Inside a transaction of one's own, stopping would spoil it.
        _ = try await p.run("begin"); let b = try await p.run("select i from generate_series(1, 5000) i", limit: 10); #expect(b.rows.count == 10 && b.hasMore && p.transaction == .open); p.close()
    }
    @Test func saysWhatIsWrong() async throws {
        let p = try await connect(), e = try #require(await problem(p, "select emial from users"))
        #expect(e.text == "column \"emial\" does not exist" && e.position == 8 && e.hint == "Perhaps you meant to reference the column \"users.email\"." && e.code == "42703" && !e.isLost)
        #expect(await problem(p, "select 1; select 2")?.text == "cannot insert multiple commands into a prepared statement", "one statement at a time, whatever it looks like to us")
        let d = try #require(await problem(p, "insert into users (email, status) values ('ben.meyer1@example.com', 'x')")); #expect(d.detail == "Key (email)=(ben.meyer1@example.com) already exists." && p.transaction == .none)
        _ = try await p.run("begin"); _ = await problem(p, "select x"); #expect(p.transaction == .failed); _ = try await p.run("rollback"); #expect(p.transaction == .none)
        #expect(try await p.run("do $$ begin raise notice 'hello %', 1; raise warning 'careful'; end $$").notes == ["hello 1", "careful"]); p.close()
    }
    @Test func onlyReads() async throws {
        let p = try await connect(LivePostgres.shopOfItsOwn())
        let a = try await p.look("select count(*) from plain", seconds: 5); #expect(a.rows == [["30"]] && p.transaction == .none)
        for sql in ["delete from plain", "create table x ()", "select nextval('users_id_seq')", "with d as (delete from plain returning *) select * from d"] { do { _ = try await p.look(sql, seconds: 5); Issue.record("\(sql) went through") } catch { #expect(error.code == "25006", "\(error)") }; #expect(p.transaction == .none) }
        do { _ = try await p.look("select pg_sleep(5)", seconds: 0.2); Issue.record("it never ended") } catch { #expect(error.isTooSlow, "\(error)") }
        do { _ = try await p.look("select x from plain", seconds: 5) } catch { #expect(error.position == 8, "counted from where the statement begins") }
        // In a transaction of someone's own, it sees what they see, and an error doesn't spoil it.
        _ = try await p.run("begin"); _ = try await p.run("delete from plain where a > 10"); #expect(try await p.look("select count(*) from plain", seconds: 5).rows == [["10"]])
        _ = try? await p.look("select x from plain", seconds: 5); #expect(p.transaction == .open); #expect(try await p.run("rollback").command == "ROLLBACK"); #expect(try await p.look("select count(*) from plain", seconds: 5).rows == [["30"]]); p.close()
    }
    @Test func someonesOwnStatementsCanBeKeptFromChangingAnything() async throws {
        let name = LivePostgres.shopOfItsOwn(), p = try await connect(name); #expect(try await p.runReading("select a from plain order by a", limit: 3).rows == [["1"], ["2"], ["3"]] && p.transaction == .none)
        for sql in ["delete from plain", "select set_config('transaction_read_only', 'off', false), nextval('users_id_seq')", "commit; delete from plain", "select 1; delete from plain", "do $$ begin delete from plain; end $$"] { do { _ = try await p.runReading(sql); Issue.record("\(sql) went through") } catch { #expect(["25006", "42601", "25001"].contains(error.code), "\(error)") }; #expect(p.transaction == .none && p.isOpen) }
        for sql in ["set transaction read write", "set default_transaction_read_only = off", "commit", "begin"] { _ = try? await p.runReading(sql) }
        do { _ = try await p.runReading("delete from plain"); Issue.record("went through") } catch {}; #expect(LivePostgres.psql(name, "select count(*) from plain") == "30"); p.close()
    }
    @Test func canBeStopped() async throws {
        let p = try await connect(), start = Date(); async let long = problem(p, "select pg_sleep(20)"); try await Task.sleep(for: .seconds(0.3)); p.stop()
        let e = await long; #expect(e?.wasStopped == true && Date().timeIntervalSince(start) < 3, "\(String(describing: e))"); #expect(try await p.run("select 1").rows == [["1"]])
        p.stop(); #expect(try await p.run("select 2").rows == [["2"]], "there was nothing to stop"); p.close()
    }
    @Test func noticesAConnectionThatIsGone() async throws {
        let p = try await connect(), q = try await connect(), pid = try await p.run("select pg_backend_pid()").rows[0][0]!
        _ = try await q.run("select pg_terminate_backend(\(pid))"); let e = await problem(p, "select 1"); #expect(e?.isLost == true && !p.isOpen, "\(String(describing: e))")
        async let long = problem(q, "select pg_sleep(20)"); try await Task.sleep(for: .seconds(0.3)); q.close(); #expect(await long?.isLost == true, "closing doesn't wait for what is running")
        let library = try #require(PostgresLibrary.find(beside: LivePostgres.programs + "/psql"))
        do { try await Postgres(library).open(["host": LivePostgres.folder, "user": "me", "dbname": "nothing"]); Issue.record("opened") } catch { #expect(error.text == "database \"nothing\" does not exist" && error.isLost, "\(error)") }
        do { try await Postgres(library).open(["host": "/nowhere", "user": "me"]); Issue.record("opened") } catch { #expect(error.text.contains("No such file or directory"), "\(error)") }
    }
    @Test func savesAllRows() async throws {
        let p = try await connect(), file = URL(fileURLWithPath: LivePostgres.folder + "/out.csv"), n = try await p.save("select id, name, note from users order by id", to: file)
        let text = try String(contentsOf: file, encoding: .utf8); #expect(n == 420 && text.hasPrefix("id,name,note\n1,Ben Meyer,\n") && text.contains("\"Called twice.\nWants an invoice, and an answer by Friday.\"")); #expect(p.transaction == .none); #expect(try await p.run("select 1").rows == [["1"]])
        do { _ = try await p.save("select nothing", to: file); Issue.record("saved") } catch { #expect(error.position == 8 && (try? String(contentsOf: file, encoding: .utf8)) == text, "what was there stays") }; p.close()
    }
    @Test func learnsWhatIsThere() async throws {
        let p = try await connect(), c = try Catalog(json: #require(try await p.look(Catalog.query, seconds: 10).rows[0][0]))
        #expect(c.version >= 180000 && c.database == "shop" && c.user == "me" && c.relations.map(\.sql) == ["audit.log", "\"Odd Name\"", "active_users", "empty", "events", "order_items", "orders", "plain", "products", "totals", "users"], "\(c.relations.map(\.sql))")
        let users = try #require(c.find(schema: nil, name: "users")); #expect(users.rows == 420 && users.note == "Everyone who has signed up" && c.find(schema: nil, name: "events")?.rows == 500 && c.find(schema: nil, name: "active_users")?.rows == nil && c.enums[0].values == ["calm", "happy", "angry"])
        let f = try TableFacts(json: #require(try await p.look(TableFacts.query(users.id), seconds: 10).rows[0][0]), enums: c.enums)
        #expect(f.primaryKey == ["id"] && f["mood"]?.values == ["calm", "happy", "angry"] && Set(f["status"]!.values) == ["active", "pending", "failed", "archived"] && f["plan"]?.note == "What they pay for" && f["email"]?.values == [] && f["is_active"]?.kind == .flag && f["tags"]?.kind == .list)
        #expect(Set(f.references.map { c[$0.table]!.sql + "." + $0.target[0] }) == ["orders.user_id", "audit.log.who"] && f.indexes.map(\.columns) == [["id"], ["email"]], "\(f.references) \(f.indexes)")
        let items = try TableFacts(json: #require(try await p.look(TableFacts.query(c.find(schema: nil, name: "order_items")!.id), seconds: 10).rows[0][0]), enums: c.enums)
        #expect(items.primaryKey == ["order_id", "product_id"] && items.link(of: "order_id").flatMap { c[$0.table]?.name } == "orders" && items.checks == ["CHECK ((amount > 0))"])
        let names = try #require(try await p.look(Catalog.columnsQuery, seconds: 10).rows[0][0]); #expect(names.contains("\"last_seen\"")); p.close()
    }
    @Test func everyLookWorksOnTheServer() async throws {
        let p = try await connect(), c = try Catalog(json: #require(try await p.look(Catalog.query, seconds: 10).rows[0][0]))
        for t in c.relations {
            let f = try TableFacts(json: #require(try await p.look(TableFacts.query(t.id), seconds: 10).rows[0][0]), enums: c.enums); var looks = [Look.opening(t, f)]
            for column in f.columns { let value = try await p.look("select \(sqlName(column.name))::text from \(t.sql) where \(sqlName(column.name)) is not null limit 1", seconds: 5).rows.first?[0] ?? "1"
                for test in Condition.Test.allCases where !(column.kind == .json && [.more, .less, .atLeast, .atMost].contains(test)) && !(column.kind == .flag && t.name == "x") { looks.append(Look(table: t.tableName, conditions: [.test(column.name, test, test == .isNull || test == .isNotNull ? "" : value)], search: "a_%'\\", order: [.init(column.name, isDown: true, nullsLast: true)])) } }
            for l in looks { for sql in [l.sql(in: c, f), l.page(in: c, f, from: 10, count: 5), l.count(in: c, f)] { do { _ = try await p.look(#require(sql), seconds: 5) } catch { Issue.record("\(sql!) \(error)") } }
                #expect(SQLText(l.sql(in: c, f)!).statements.first.flatMap { Look(reading: $0, in: c) } == l, "\(l.sql(in: c, f)!)") }
        }
        p.close()
    }
}
