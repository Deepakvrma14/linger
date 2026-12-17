import Foundation
import Testing
@testable import LingerCore

private func one(_ text: String) -> Database? { let f = DatabaseFile(text); return f.problems.isEmpty && f.databases.count == 1 ? f.databases[0] : nil }
private func problems(_ text: String) -> [String] { DatabaseFile(text).problems.map { "\($0.line): \($0.text)" } }

@Suite struct DatabaseTests {
    @Test func connectsTheSameWayByItself() {
        let d = Database(name: "prod", host: "db.example.com", port: 6432, user: "app", password: "s", database: "shop", via: "vm", settings: ["sslmode": "require", "search_path": "a, b"])
        #expect(d.parameters(local: 15001) == ["host": "db.example.com", "hostaddr": "127.0.0.1", "port": "15001", "user": "app", "password": "s", "dbname": "shop", "sslmode": "require", "options": "-c search_path=a,\\ b -c default_transaction_read_only=on"])
        #expect(Database(name: "dev", host: "h").parameters(local: nil) == ["host": "h", "port": "5432", "dbname": "postgres"])
    }
    @Test func readsAnAddress() {
        let d = one("# mine\n\n[dev]\nurl = postgres://app:secret@db.example.com:6432/shop?sslmode=require\n")
        #expect(d == Database(name: "dev", host: "db.example.com", port: 6432, user: "app", password: "secret", database: "shop", settings: ["sslmode": "require"]))
        #expect(one("[dev]\nurl: postgresql://db.example.com/shop") == Database(name: "dev", host: "db.example.com", database: "shop"))
    }
    @Test func takesPasswordsAsTheyAre() {
        #expect(one("[a]\nurl = postgres://app:p@ss:w#rd/1?x@host/shop")?.password == "p@ss:w#rd/1?x", "pasted as it is")
        #expect(one("[a]\nurl = postgres://app:p%40ss%20w@host/shop")?.password == "p@ss w", "written the proper way")
        #expect(one("[a]\nurl = postgres://app:100%@host/shop")?.password == "100%")
        #expect(one("[a]\nhost = h\npassword = a = b # c")?.password == "a = b # c" && one("[a]\nhost = h\npassword = \"  x \"")?.password == "  x ")
    }
    @Test func readsTheParts() {
        let d = one("[Staging DB]\nhost = 10.0.0.5\nport = 5433\nuser = app\npassword = x\ndatabase = shop\nvia = warehouse-dev\nsslmode = disable\nschema = audit")
        #expect(d == Database(name: "Staging DB", host: "10.0.0.5", port: 5433, user: "app", password: "x", database: "shop", via: "warehouse-dev", settings: ["sslmode": "disable", "search_path": "audit"]))
        #expect(one("[a]\nserver: h\nusername: u\npass: p\ndbname: d\nssh: vm") == Database(name: "a", host: "h", user: "u", password: "p", database: "d", via: "vm"), "other usual words are fine too")
    }
    @Test func readsTheFormProgramsUse() {
        #expect(one("[a]\nurl = host=h port=5433 user=u password='a b' dbname=d sslmode=require TimeZone=UTC") == Database(name: "a", host: "h", port: 5433, user: "u", password: "a b", database: "d", settings: ["sslmode": "require"]))
    }
    @Test func aServerHoldsManyDatabases() {
        let all = DatabaseFile("[dev]\nhost = h\nuser = u\nvia = box\n[prod]\nhost = p\ndatabase = %s\n").databases; #expect(all.map(\.database) == [nil, nil], "a placeholder is no name")
        let b = all[1].on("billing"); #expect(b.name == "prod/billing" && b.database == "billing" && b.isCareful && b.host == "p" && all[0].on("prod").isCareful && all[0].on("shop_production").isCareful && !all[0].on("shop").isCareful, "both names count")
        #expect(all[0].environment(local: nil)["PGDATABASE"] == "postgres" && all[0].parameters(local: nil)["dbname"] == "postgres" && b.parameters(local: nil)["dbname"] == "billing", "every server has that one")
        #expect(all[0].detail == "h through box" && all[0].place == "h through box" && b.detail == "billing on p" && b.place == "p")
        for s in ["%s", "%v", "{}", "{name}", "${DB_NAME}", "$DB_NAME", "<database>", "{{ db }}"] { #expect(DatabaseFile("[a]\nhost = h\ndatabase = \(s)").databases[0].database == nil, "\(s)") }
        for s in ["shop", "100%", "a{b", "$", "x<y>"] { #expect(DatabaseFile("[a]\nhost = h\ndatabase = \(s)").databases[0].database == s, "\(s)") }
    }
    @Test func prodIsHandledWithCare() {
        func careful(_ name: String, _ more: String = "") -> Bool? { one("[\(name)]\nhost = h\n\(more)")?.isCareful }
        #expect(careful("prod") == true && careful("Production EU") == true && careful("shop-prod") == true && careful("prod", "careful = no") == false)
        #expect(careful("main", "database = prod") == true && careful("main", "url = postgres://me@h/shop_live") == true && careful("main", "database = prod\ncareful = no") == false && careful("main", "database = preprod") == false, "whatever the block is called")
        let sure = one("[main]\nhost = h\ncareful = no")!; #expect(!sure.on("prod").isCareful, "the file says so"); #expect(one("[main]\nhost = h\ncareful = yes")!.on("shop").isCareful)
        #expect(careful("preprod") == false && careful("pre-prod") == false && careful("nonprod") == false && careful("product-dev") == false && careful("dev", "careful = yes") == true && careful("dev") == false)
    }
    @Test func whatIsMeantToBeCarefulIsNeverTakenForANo() {
        func careful(_ line: String) -> Bool? { DatabaseFile("[prod]\nhost = h\n\(line)").databases.first?.isCareful }
        for yes in ["careful = yes  # note", "careful = yes;", "careful: YES", "careful = enabled", "careful = \"yes\"", "careful = \"yes\" # note", "careful = true ; note", "careful ="] { #expect(careful(yes) == true, "\(yes)") }
        for no in ["careful = no", "careful = no # it's a copy", "careful = off;", "careful = False"] { #expect(careful(no) == false, "\(no)") }
        #expect(problems("[dev]\nhost = h\ncareful = enabled") == ["3: “careful” is either yes or no. Until that is clear, it’s a yes."])
    }
    @Test func notesBehindAValueAreNotPartOfIt() {
        let d = one("[dev]\nhost = db.example.com  # main\nport = 5433 # new\nuser = app\t# mine\npassword = a # b\nvia = vm # the box")
        #expect(d?.host == "db.example.com" && d?.port == 5433 && d?.user == "app" && d?.via == "vm" && d?.password == "a # b", "\(String(describing: d))")
        #expect(one("[dev]\nurl = postgres://app:pw@h/shop  # main")?.database == "shop" && one("[dev]\nurl = postgres://app:p #w@h/shop")?.password == "p #w")
        #expect(one("[dev]\nhost = h\npassword = \"a b\"  # note")?.password == "a b")
    }

    @Test func saysWhatIsWrongAndWhere() {
        #expect(problems("[dev]\nhots = h") == ["2: “hots” isn’t known. Did you mean “host”?", "1: “dev” has no address. Add url = … or host = …"])
        #expect(problems("[dev]\nhost = h\nport = abc") == ["3: The port has to be a number."])
        #expect(problems("host = h\n[a]\nhost = h") == ["1: This line comes before the first [name]."])
        #expect(problems("[a]\nhost = h\n[a]\nhost = i") == ["3: There are two called “a”."])
        #expect(problems("[a]\nurl = mysql://h/d") == ["2: Only Postgres works here (postgres://…)."] && problems("[a]\nhost = h\nwhat is this") == ["3: This should look like: name = value"])
        #expect(problems("[a\nhost = h").first == "1: A name needs brackets on both sides: [a]")
        let mixed = DatabaseFile("[good]\nhost = h\n[bad]\nuser = u"); #expect(mixed.databases.map(\.name) == ["good"], "the others still work")
    }
    @Test func forgivesWhatEditorsDo() {
        #expect(one("\u{feff}[dev]\r\nhost = “h”\r\n; note\r\n  user = u  \r\n") == Database(name: "dev", host: "h", user: "u"))
    }
    @Test func tellsWhereItIs() {
        #expect(one("[a]\nurl = postgres://u@shop-dev.postgres.database.azure.com/shop")?.detail == "shop on shop-dev" && one("[a]\nhost = 10.0.0.5\nvia = vm")?.detail == "10.0.0.5 through vm" && one("[a]\nhost = localhost\ndatabase = x")?.detail == "x on this Mac")
        #expect(one("[a]\nhost = localhost\ndatabase = x\nvia = vm")?.detail == "x on vm")
    }

    @Test func passesEverythingWithoutShowingIt() {
        let d = one("[prod]\nurl = postgres://app:secret@db.example.com/shop?sslmode=verify-full\nschema = audit")!
        let e = d.environment(local: nil)
        #expect(e == ["PGHOST": "db.example.com", "PGPORT": "5432", "PGUSER": "app", "PGPASSWORD": "secret", "PGDATABASE": "shop", "PGSSLMODE": "verify-full", "PGAPPNAME": "Linger", "PGCONNECT_TIMEOUT": "10", "PGOPTIONS": "-c search_path=audit -c default_transaction_read_only=on"])
        let t = d.environment(local: 15555)
        #expect(t["PGHOST"] == "db.example.com" && t["PGHOSTADDR"] == "127.0.0.1" && t["PGPORT"] == "15555", "the certificate is still checked against the real name")
        #expect(!d.arguments(history: "/h").joined(separator: " ").contains("secret"))
        // Clouds cut connections that are quiet for some minutes.
        #expect(d.arguments(history: "/h").last == "keepalives_idle=30 keepalives_interval=10 keepalives_count=3")
        #expect(one("[a]\nhost = h\nschema = a b")?.environment(local: nil)["PGOPTIONS"] == "-c search_path=a\\ b" && one("[a]\nhost = h")?.environment(local: nil)["PGPASSWORD"] == nil)
    }
    @Test func theTemplateIsValidAndEmpty() {
        let f = DatabaseFile(DatabaseFile.template(machine: "vm")); #expect(f == DatabaseFile("") && DatabaseFile.template(machine: "vm").contains("via = vm"))
        let used = DatabaseFile(DatabaseFile.template(machine: nil).split(separator: "\n", omittingEmptySubsequences: false).map { $0.hasPrefix("#[") || $0.hasPrefix("#") && $0.contains(" = ") && !$0.hasPrefix("# ") ? String($0.dropFirst()) : String($0) }.joined(separator: "\n"))
        #expect(used.problems.isEmpty && used.databases.map(\.name) == ["dev", "staging", "preprod", "prod"], "\(used)")
    }

    @Test func knowsWhenPsqlWaits() {
        for ready in ["prod shop=>", "prod shop=> ", "dev shop=#", "dev shop=*>", "dev shop=!>", "my %db x=>"] { #expect(psqlWaits(ready), "\(ready)") }
        for busy in ["prod shop=> select 1", "prod shop->", "prod shop(>", "(12 rows)", "", "Password for user app:", "prod shop'>"] { #expect(!psqlWaits(busy), "\(busy)") }
    }
    @Test func tunnelsAreTheirOwnConnection() {
        let a = SSHCommand(machine: "vm", options: ["-p", "2222"]).tunnel(socket: "/s", log: "/l"), all = a.joined(separator: " ")
        #expect(a.suffix(3) == ["-p", "2222", "vm"])
        #expect(all.hasPrefix("-f -N -T -M -S /s -E /l ") && all.contains("BatchMode=yes") && all.contains("ControlPersist=no"))
        // The name says where it leads, so that nobody is ever sent to another database than the file says.
        let x = Way(machine: "vm", host: "db", port: 5432), y = Way(machine: "vm", host: "db2", port: 5432)
        #expect(x.name(local: 15000) != y.name(local: 15000) && x.name(local: 15000).hasPrefix("way-") && x.name(local: 15000).count < 22)
        #expect(x.local(in: [y.name(local: 15001), "way-", "x.log", x.name(local: 15002), x.name(local: 15003) + ".log"]) == 15002 && x.local(in: []) == nil)
        #expect(Way.local(of: x.name(local: 15002)) == 15002 && Way.local(of: "way-12.log") == nil && Way.local(of: "ab12a") == nil)
    }

    @Test func saysWhyItDidNotConnect() {
        func why(_ rows: String...) -> String? { psqlProblem(rows, width: 60) }
        #expect(why("", #"psql: error: connection to server at "127.0.0.1", port 2543"#, #"2 failed: FATAL:  password authentication failed for user "x""#, "") == #"password authentication failed for user "x""#)
        #expect(why(#"psql: error: connection to server at "h", port 5432 failed:"#, "timeout expired") == "timeout expired")
        #expect(why(#"psql: error: connection to server at "h" (::1), port 5 failed"#, ": Connection refused", "\tIs the server running on that host?") == "Connection refused")
        #expect(why(#"psql: error: could not translate host name "foo" to address"#, ": nodename nor servname provided, or not known") == #"could not translate host name "foo" to address: nodename nor servname provided, or not known"#)
        #expect(why("shop=> select 1", "FATAL:  terminating connection due to administrator command") == nil && why() == nil)
    }
    @Test func noticesALostConnection() {
        for lost in ["prod !?> ", "my db !?>"] { #expect(psqlIsLost(lost) && !psqlWaits(lost), "\(lost)") }
        for fine in ["prod shop=>", "dev shop=!>", "dev shop=?>", "dev shop=> select '!?>", "", "!?>x"] { #expect(!psqlIsLost(fine), "\(fine)") }
    }
    @Test func explainsAPoolThatCantBeReadOnly() {
        #expect(psqlProblem([#"psql: error: connection to server at "h", port 6432 failed: FATAL:  unsupported startup parameter: options"#], width: 200)?.contains("5432") == true)
    }
    @Test func seesWhetherChangesAreAllowed() {
        let on = "prod shop=> SET default_transaction_read_only = on;", off = "prod shop=> SET default_transaction_read_only = off;"
        let reset = "The connection to the server was lost. Attempting reset: Succeeded.", new = #"You are now connected to database "shop" as user "x"."#
        #expect(psqlAllowsChanges([off, "SET", "prod shop=>"]) == true && psqlAllowsChanges([off, "SET", on, "SET"]) == false)
        #expect(psqlAllowsChanges([off, "SET", reset], asStarted: true) == true && psqlAllowsChanges([on, "SET", new], asStarted: true) == true, "a new connection is as the first one was")
        #expect(psqlAllowsChanges([off, "SET", reset]) == false && psqlAllowsChanges([off, "SET", new]) == false && psqlAllowsChanges([reset, off, "SET"]) == true)
        #expect(psqlAllowsChanges([]) == nil && psqlAllowsChanges(["prod shop=> select 1;"]) == nil)
        // What comes out of a table is not psql talking.
        #expect(psqlAllowsChanges([off, "SET", " " + new, " 1 | " + reset]) == true)
        // Not sent yet, or it didn't work.
        #expect(psqlAllowsChanges([off]) == nil && psqlAllowsChanges([off, "ERROR:  syntax error"]) == nil)
        #expect(psqlAllowsChanges(["prod shop=> set default_transaction_read_only to OFF;", "SET"]) == true, "also when someone types it")
        for typed in ["set default_transaction_read_only=off;", "SET SESSION default_transaction_read_only='off';", "set session characteristics as transaction read write;", "select set_config('default_transaction_read_only', 'off', false);", "select 1; set default_transaction_read_only=0;"] {
            #expect(psqlAllowsChanges(["prod shop=> " + typed, "SET"]) == true, "\(typed)")
        }
        #expect(psqlAllowsChanges([off, "SET", "prod shop=> set session characteristics as transaction read only;", "SET"]) == false)
        #expect(psqlAllowsChanges(["prod shop=> set default_transaction_read_only=off;", "prod shop=>"]) == true, "better one warning too many: psql can be told not to say SET")
        #expect(psqlAllowsChanges(["prod shop=> set default_transaction_read_only=on;", "prod shop=>"]) == nil, "but only what is certain counts as safe")
    }
}
