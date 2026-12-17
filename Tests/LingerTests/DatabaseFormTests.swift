import AppKit
import LingerCore
import Testing
@testable import Linger

/// Adding databases without touching the file.
extension Windows {
@MainActor @Suite(.serialized) struct DatabaseFormTests {
    private let r = Rig()
    private var d: Databases { r.model.databases }
    private var file: String { (try? String(contentsOfFile: r.home.url.path + "/config/databases.conf", encoding: .utf8)) ?? "" }

    @Test func fillsItselfFromWhatIsPasted() {
        defer { r.end() }; r.model.machineNames = ["box"]; d.add(); #expect(r.model.panel == .database && d.form?.name == "dev" && d.form?.port == "5432")
        #expect(d.fill(from: "PGPASSWORD=pw psql -h 10.0.0.5 -p 5433 -U app shop")); #expect(d.form?.host == "10.0.0.5" && d.form?.port == "5433" && d.form?.user == "app" && d.form?.password == "pw" && d.form?.database == "shop" && d.form?.name == "dev")
        #expect(!d.fill(from: "hello") && d.form?.host == "10.0.0.5", "nothing is lost by pasting the wrong thing"); #expect(d.fill(from: "[prod]\nhost = p\nvia = box")); #expect(d.form?.name == "prod" && d.form?.via == "box" && d.form?.isCareful == true && d.form?.user == "")
    }
    @Test func readsWhateverIsPasted() async {
        defer { r.end() }; d.add(); #expect(await r.wait { r.window.firstResponder is NSTextView }); guard let field = r.window.firstResponder as? NSTextView else { return }
        field.insertText("some words without any address in them, and quite a few", replacementRange: field.selectedRange()); await r.pause(0.1); #expect(d.form?.host == "")
        field.selectAll(nil); field.insertText("postgres://app:pw@db.example.com:5433/shop", replacementRange: field.selectedRange()); #expect(await r.wait(2) { d.form?.host == "db.example.com" && d.form?.port == "5433" }, "over what was there, and shorter than that")
    }
    @Test func savesAndOpens() async {
        defer { r.end() }; d.add(); _ = d.fill(from: "postgres://app:pw@localhost:1/shop?sslmode=require"); #expect(d.save() && r.model.panel == nil && d.form == nil); #expect(file == "[dev]\nhost = localhost\nport = 1\nuser = app\npassword = pw\ndatabase = shop\nsslmode = require\n", "\(file)")
        let mode = (try? FileManager.default.attributesOfItem(atPath: r.home.url.path + "/config/databases.conf"))?[.posixPermissions] as? Int; #expect(mode == 0o600, "it holds a password"); #expect(d.shown?.name == "dev" && r.model.showsDatabase); #expect(await r.wait { if case .failed = d.shown?.phase { true } else { false } })
        d.add(); #expect(d.form?.name == "staging", "the next one that isn't there yet"); d.form?.name = "dev"; d.form?.host = "x"; #expect(!d.save() && d.form?.problem?.contains("already") == true); d.form?.name = "prod"; #expect(d.form?.isCareful == true && d.save() && d["prod"]?.isCareful == true && !file.contains("careful"))
    }
    @Test func aDatabaseCalledProdIsReadOnlyWhereverItIs() {
        defer { r.end() }; d.add(); _ = d.fill(from: "postgres://app:pw@localhost:1/shop_prod"); #expect(d.form?.name == "dev" && d.form?.isCareful == true); d.form?.database = "shop"; #expect(d.form?.isCareful == false); d.form?.database = "prod"; #expect(d.save() && d["dev"]?.isCareful == true && !file.contains("careful"), "\(file)")
        r.home.write("config/databases.conf", "[main]\nhost = h\n"); d.refresh(); #expect(d.isCareful("main/prod") && !d.isCareful("main/shop") && !d.isCareful("main")); d.change(d["main"]!); #expect(d.form?.isDecided == false); d.form?.isDecided = true; #expect(d.save() && file.contains("careful = no") && !d.isCareful("main/prod"), "whoever says no means all of it: \(file)")
        d.change(d["main"]!); #expect(d.form?.isDecided == true && d.form?.isCareful == false); d.form?.port = "5433"; #expect(d.save() && file.contains("careful = no") && file.contains("5433"), "\(file)")
    }
    @Test func saysWhatIsMissing() {
        defer { r.end() }; d.add(); #expect(!d.save() && d.form?.problem != nil && d.form?.place == .host); d.form?.host = "a"; #expect(d.form?.problem == nil, "gone as soon as someone does something about it"); d.form?.name = " "; #expect(!d.save() && d.form?.place == .name); d.form?.name = "a"; d.form?.port = "x"; #expect(!d.save() && d.form?.place == .port); d.form?.port = ""; #expect(d.save() && d["a"]?.port == 5432)
    }
    @Test func keepsWhatWasFilledIn() {
        defer { r.end() }; d.add(); d.form?.host = "a"; r.model.putAway(); #expect(r.model.panel == nil); d.add(); #expect(d.form?.host == "a", "a click beside it isn't a decision"); d.cancel(); #expect(r.model.panel == nil && d.form == nil); d.add(); #expect(d.form?.host == "")
    }
    @Test func changesOne() async {
        defer { r.end() }; r.home.write("config/databases.conf", "# mine\n[dev]\nhost = /nowhere   # old\nuser = me\n\n[prod]\nhost = p\n"); d.refresh(); let b = d.browse("dev"); #expect(await r.wait { if case .failed = b.phase { true } else { false } }); d.remember("dev") { $0.history = [.init(text: "select 1", at: Date())] }
        d.change(d["dev"]!); #expect(d.form?.original == "dev" && d.form?.host == "/nowhere" && d.form?.user == "me"); d.form?.name = "local"; d.form?.host = "/elsewhere"; #expect(d.save()); #expect(file == "# mine\n[local]\nhost = /elsewhere\nuser = me\n\n[prod]\nhost = p\n", "\(file)"); #expect(d.browser("dev") == nil && d.shown?.name == "local" && d.memory("local").history.first?.text == "select 1")
        d.change(d["prod"]!); d.form?.isCareful = false; #expect(d.save() && d["prod"]?.isCareful == false && file.contains("careful = no"))
    }
    @Test func aNewNameKeepsItReadOnly() {
        defer { r.end() }; r.home.write("config/databases.conf", "[prod]\nhost = p\n\n[dev]\nhost = d\n"); d.refresh(); d.change(d["prod"]!); for name in ["pro", "", "m", "main"] { d.form?.name = name }; #expect(d.form?.isCareful == true); #expect(d.save() && d["main"]?.isCareful == true && file.contains("careful = yes"), "\(file)")
        // Letters on the way to another name don't decide anything.
        d.change(d["dev"]!); for name in ["prod", "produ", "products"] { d.form?.name = name }; #expect(d.form?.isCareful == false); d.form?.name = "prod"; #expect(d.form?.isCareful == true); d.form?.isDecided = true; d.form?.isCareful = false; d.form?.name = "production"; #expect(d.form?.isCareful == false, "they have said so")
    }
    @Test func takesOneOut() {
        defer { r.end() }; r.home.write("config/databases.conf", "[dev]\nhost = /nowhere\n\n[prod]\nhost = p\n"); d.refresh(); d.browse("dev"); var asked = ""; r.model.ask = { title, _, _, _, then in asked = title; then(true) }; d.remove(d["dev"]!); #expect(asked.contains("dev") && d.all.map(\.name) == ["prod"] && d.browser("dev") == nil && !r.model.showsDatabase)
    }
    @Test func looksRight() async {
        defer { r.end() }; r.model.machineNames = ["box"]; r.model.tab = .databases; await r.pause(0.1); #expect(r.words(in: r.main.sidebarView).joined(separator: " ").contains("Add a Database"))
        d.add(); await r.pause(0.2); let words = r.words(in: r.window.contentView!).joined(separator: " "); for w in ["Add a database", "Name", "staging", "Host", "Password", "Read-only", "Save and Open"] { #expect(words.contains(w), "\(w): \(words)") }
        r.key("\u{1b}", 53); #expect(r.model.panel == nil)
    }
}
}
