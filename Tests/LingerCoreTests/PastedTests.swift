import Foundation
import LingerCore
import Testing

/// What people have at hand when they want to add a database.
@Suite struct PastedTests {
    private func read(_ text: String) -> String {
        guard let d = Database.pasted(text) else { return "nothing" }
        return [d.host, String(d.port), d.user ?? "-", d.password ?? "-", d.database ?? "-"].joined(separator: " ") + d.settings.sorted { $0.key < $1.key }.map { " \($0.key)=\($0.value)" }.joined()
    }

    @Test func addresses() {
        #expect(read("postgres://app:s3cret@db.example.com:6432/shop?sslmode=require") == "db.example.com 6432 app s3cret shop sslmode=require")
        #expect(read("  postgresql://app@10.0.0.5/shop \n") == "10.0.0.5 5432 app - shop")
        #expect(read("DATABASE_URL=\"postgres://app:p%40ss@10.0.0.5/shop\"") == "10.0.0.5 5432 app p@ss shop")
        #expect(read("export DATABASE_URL='postgres://app:pw@10.0.0.5/shop' # staging") == "10.0.0.5 5432 app pw shop")
        #expect(read("jdbc:postgresql://10.0.0.5:5433/shop?user=app&password=pw") == "10.0.0.5 5433 app pw shop")
        #expect(read("psql 'postgres://app:pw@10.0.0.5/shop?sslmode=require' -c 'select 1'") == "10.0.0.5 5432 app pw shop sslmode=require")
        #expect(read("dsn := \"postgres://app:a b#c@10.0.0.5/shop\"") == "10.0.0.5 5432 app a b#c shop", "quotes say where it ends")
        #expect(read("db.example.com") == "db.example.com 5432 - - -" && read("db.example.com:6432/shop") == "db.example.com 6432 - - shop" && read("app@10.0.0.5/shop") == "10.0.0.5 5432 app - shop")
    }
    @Test func commands() {
        #expect(read("psql -h 10.0.0.5 -p 5433 -U app -d shop") == "10.0.0.5 5433 app - shop")
        #expect(read("PGPASSWORD='s3 cret' PGSSLMODE=require psql -h10.0.0.5 -Uapp shop") == "10.0.0.5 5432 app s3 cret shop sslmode=require")
        #expect(read("$ psql --host=10.0.0.5 --username app \\\n  --dbname=shop -c \"select * from users where host = 'x'\"") == "10.0.0.5 5432 app - shop")
        #expect(read("psql \"host=10.0.0.5 port=5433 dbname=shop user=app password=pw sslmode=require\"") == "10.0.0.5 5433 app pw shop sslmode=require")
        #expect(read("psql -h 10.0.0.5 shop app -X -A -v x=1 -f a.sql") == "10.0.0.5 5432 app - shop", "a database and a user can stand alone")
        #expect(read("sudo -u postgres /usr/bin/psql -h 10.0.0.5 shop") == "10.0.0.5 5432 - - shop"); #expect(read("psql shop") == "localhost 5432 - - shop"); #expect(read("psql \"sslmode=require dbname=shop\" -h 10.0.0.5") == "10.0.0.5 5432 - - shop sslmode=require")
        #expect(read("export PGHOST=10.0.0.5\nexport PGUSER=app\nexport PGPASSWORD=pw\nexport PGDATABASE=shop") == "10.0.0.5 5432 app pw shop")
    }
    @Test func settingsFiles() {
        #expect(read("# main\nAPP_ENV=dev\nDB_HOST=10.0.0.5\nDB_PORT=5433\nDB_USER=app\nDB_PASSWORD=s3#cret\nDB_NAME=shop\nDB_SSLMODE=require\nREDIS_HOST=10.0.0.9\nREDIS_PORT=6379") == "10.0.0.5 5433 app s3#cret shop sslmode=require", "another server's lines don't count")
        #expect(read("REDIS_HOST=10.0.0.9\nREDIS_PASSWORD=no\nPOSTGRES_HOST=10.0.0.5\nPOSTGRES_USER=app\nPOSTGRES_PASSWORD=pw\nPOSTGRES_DB=shop") == "10.0.0.5 5432 app pw shop")
        #expect(read("database:\n  host: 10.0.0.5\n  port: 5433\n  username: app\n  password: \"pw\"\n  name: shop\n  ssl_mode: disable") == "10.0.0.5 5433 app pw shop sslmode=disable")
        #expect(read("{\n  \"host\": \"10.0.0.5\",\n  \"port\": 5433,\n  \"user\": \"app\",\n  \"password\": \"pw\",\n  \"dbname\": \"shop\"\n}") == "10.0.0.5 5433 app pw shop")
        #expect(read("[dev]\nhost = 10.0.0.5\nuser = app\ndatabase = shop\nsslmode = require") == "10.0.0.5 5432 app - shop sslmode=require"); #expect(read("host=10.0.0.5 dbname=shop user=app") == "10.0.0.5 5432 app - shop")
    }
    @Test func leavesOutWhatAProgramFillsIn() {
        let d = Database.pasted("app.db.default.dsn=host=h.example.com user=u password=a%sb dbname=%s port=5432 sslmode=require"); #expect(d?.database == nil && d?.password == "a%sb" && d?.host == "h.example.com" && d?.user == "u")
        #expect(Database.pasted("postgres://u:p@h/%s?sslmode=require").map { $0.database == nil && $0.host == "h" } == true)
    }
    @Test func knowsItsNameAndTheWay() {
        #expect(Database.pasted("[staging]\nhost = 10.0.0.5\nvia = box")?.name == "staging" && Database.pasted("[staging]\nhost = 10.0.0.5\nvia = box")?.via == "box"); #expect(Database.pasted("psql -h 10.0.0.5 shop")?.name == "")
        #expect(Database.pasted("ssh box psql -h 10.0.0.5 -U app shop")?.via == "box" && Database.pasted("ssh -t box \"psql -h 10.0.0.5 shop\"")?.host == "10.0.0.5")
    }
    @Test func saysNothingAboutOtherText() {
        for text in ["", "   ", "hello there", "select * from users", "mysql://a@b/c", "https://example.com/x", "ls -la", "a=b", "-----BEGIN KEY-----\nabc\n-----END KEY-----", "redis_host=10.0.0.9"] { #expect(read(text) == "nothing", "\(text)") }
    }

    // MARK: Writing them down

    private func parsed(_ text: String) -> [Database] { let f = DatabaseFile(text); #expect(f.problems.isEmpty, "\(f.problems)"); return f.databases }
    private let odd = Database(name: "prod", host: "db.example.com", port: 6432, user: "app", password: " \"a#b; c\" ", database: "shop", via: "box", isCareful: true, settings: ["sslmode": "require", "search_path": "app, public"])

    @Test func addsToTheFile() {
        let one = DatabaseFile.saving(odd, in: ""); #expect(parsed(one) == [odd], "\(one)"); let dev = Database(name: "dev", host: "10.0.0.5"); let two = DatabaseFile.saving(dev, in: one); #expect(parsed(two) == [odd, dev]); #expect(two.contains("\n\n[dev]\nhost = 10.0.0.5\n") && !two.contains("careful = no"), "\(two)")
        #expect(parsed(DatabaseFile.saving(dev, in: DatabaseFile.template(machine: "box"))) == [dev]); #expect(DatabaseFile.saving(dev, in: "# mine").hasPrefix("# mine\n\n[dev]\n"))
    }
    @Test func onlySaysWhatTheNameDoesNot() {
        let f = DatabaseFile.saving(Database(name: "prod", host: "a", isCareful: false), in: ""); #expect(f.contains("careful = no") && parsed(f)[0].isCareful == false); let g = DatabaseFile.saving(Database(name: "dev", host: "a", isCareful: true), in: ""); #expect(g.contains("careful = yes") && parsed(g)[0].isCareful)
    }
    @Test func changesOnlyItsOwnLines() {
        let file = "# Mine\n[dev]\n# the old one\nurl = postgres://app:pw@10.0.0.5/shop\nvia = box   # through this\n\n# Second\n[prod]\nhost = p   \nUser = me\nnonsense = 1\npass = 'x'\n\n"
        var d = DatabaseFile(file).databases[0]; d.host = "10.0.0.6"; d.name = "develop"; let new = DatabaseFile.saving(d, in: file, over: "dev"); #expect(new.hasPrefix("# Mine\n[develop]\n# the old one\n") && new.contains("host = 10.0.0.6\n") && !new.contains("url =") && new.hasSuffix("\n# Second\n[prod]\nhost = p   \nUser = me\nnonsense = 1\npass = 'x'\n\n"), "\(new)")
        #expect(DatabaseFile(new).databases.first == d && new.contains("via = box   # through this"), "what stays the same isn't touched")
        var p = DatabaseFile(file).databases[1]; p.user = nil; p.password = "y"; p.database = "shop"; let second = DatabaseFile.saving(p, in: file, over: "prod"); #expect(second.contains("host = p   \nnonsense = 1\npass = y\ndatabase = shop\n") && !second.contains("User") && second.hasPrefix("# Mine\n[dev]\n# the old one\nurl = postgres"), "\(second)")
    }
    @Test func takesOneOut() {
        let file = "# Mine\n[dev]\nhost = a\n\n# Second\n[prod]\nhost = p\n"; #expect(DatabaseFile.removing("dev", from: file) == "# Mine\n# Second\n[prod]\nhost = p\n" || DatabaseFile(DatabaseFile.removing("dev", from: file)).databases.map(\.name) == ["prod"]); #expect(DatabaseFile(DatabaseFile.removing("prod", from: file)).databases.map(\.name) == ["dev"]); #expect(DatabaseFile.removing("nope", from: file) == file)
    }
}
