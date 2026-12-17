import Foundation
import Testing
@testable import LingerCore

private let users = Relation(id: 1, name: "users"), orders = Relation(id: 2, name: "orders")
private func column(_ name: String, required: Bool = false) -> Column { Column(number: 1, name: name, type: name == "id" ? "bigint" : "text", kind: name == "id" ? .number : .text, isRequired: required) }
private let facts = TableFacts(columns: [column("id", required: true), column("name"), column("plan"), column("note")], primaryKey: ["id"])
private func row(_ id: Int, name: String? = "Old", plan: String? = "free", note: String? = nil) -> [String: String?] { ["id": "\(id)", "name": name, "plan": plan, "note": note] }
private func line(_ id: Int, of t: Relation = users, _ r: [String: String?]? = nil) -> Waiting.Row { Waiting.Row(table: t, facts: facts, row: r ?? row(id)) }

private extension Waiting {
    mutating func set(_ id: Int, _ column: String, _ value: String?, of t: Relation = users, _ r: [String: String?]? = nil) { set([(line(id, of: t, r), column)], to: value) }
    /// "1.name=A 2.gone"
    var words: String { all.map { c in let id = (c.row["id"] ?? nil) ?? "?"; return c.kind == .gone ? "\(id).gone" : c.kind == .new ? "new" : c.values.map { "\(id).\($0.column)=\($0.value ?? "null")" }.joined(separator: " ") }.joined(separator: " ") }
    func base(_ id: Int, _ column: String) -> String? { all.first { $0.row["id"] == "\(id)" }?.row[column] ?? nil }
}

@Suite struct WaitingTests {
    @Test func oneStepBackIsOneThingSomeoneDid() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "plan", "B"); w.set(2, "name", "C"); #expect(w.words == "1.name=A 1.plan=B 2.name=C" && w.count == 3)
        w.set([(line(1), "note"), (line(2), "note")], to: "both"); #expect(w.count == 5); #expect(w.takeBackLast() && w.words == "1.name=A 1.plan=B 2.name=C", "\(w.words)")
        w.set(1, "name", "A2"); w.takeBackLast(); #expect(w.words == "1.name=A 1.plan=B 2.name=C"); w.takeBackLast(); w.takeBackLast(); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
        w.set(1, "name", "A"); w.set(1, "name", "Old"); #expect(w.isEmpty, "as it was"); w.takeBackLast(); #expect(w.words == "1.name=A", "that was a step, too"); w.takeBackAll(); #expect(w.isEmpty && !w.takeBackLast())
        w.set(1, "name", "A"); w.set(1, "name", "A"); w.takeBackLast(); #expect(w.isEmpty, "the same again is no step")
    }
    @Test func onlyWhatIsOnScreenIsTakenBack() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "name", "B", of: orders); w.set(2, "name", "C"); #expect(w.canTakeBack(in: [1]) && !w.canTakeBack(in: [3]) && !w.takeBackLast(in: [3]) && w.count == 3)
        w.takeBackLast(in: [2]); #expect(w.words == "1.name=A 2.name=C" && !w.canTakeBack(in: [2])); w.set([(line(1), "note"), (line(5, of: orders), "note")], to: "both")
        w.takeBackLast(in: [1]); #expect(w.words == "1.name=A 2.name=C 5.note=both", "\(w.words)"); w.takeBackLast(in: [1]); #expect(w.words == "1.name=A 5.note=both"); w.takeBackLast(in: [2]); #expect(w.words == "1.name=A")
        w.set([(line(1), "note"), (line(5, of: orders), "note")], to: "both"); w.takeBackLast(in: [1, 2]); #expect(w.words == "1.name=A", "where both are on screen, it is one step")
    }
    @Test func aRowThatGoesTakesItsChangesAlongAndBringsThemBack() {
        var w = Waiting(); w.set(1, "name", "A"); w.remove([line(1), line(2)]); #expect(w.words == "1.gone 2.gone" && w.count == 2); w.set([(line(1), "name"), (line(3), "name")], to: nil); #expect(w.words == "1.gone 2.gone 3.name=null", "it isn't made to stay by that")
        w.takeBackLast(); w.keep([line(1)]); #expect(w.words == "1.name=A 2.gone", "\(w.words)"); w.takeBackLast(); #expect(w.words == "1.gone 2.gone"); w.takeBackLast(); #expect(w.words == "1.name=A")
        w.remove([line(1)]); w.remove([line(1)]); w.takeBackLast(); #expect(w.words == "1.name=A", "twice is once"); w.leave([(line(1), "name")]); #expect(w.isEmpty); w.takeBackLast(); #expect(w.words == "1.name=A")
    }
    @Test func aDeletionKnowsWhatWasOnScreen() {
        var w = Waiting(); w.set(1, "name", "A"); w.remove([line(1, row(1, name: "Theirs", plan: "gold"))]); #expect(w.base(1, "name") == "Old" && w.base(1, "plan") == "gold", "what was changed has to be as it was then, and the rest as it is now")
    }
    @Test func leavingAValueWorksWhateverIsThereByNow() {
        var w = Waiting(); w.set(1, "name", "A"); w.leave([(line(1, row(1, name: "Theirs")), "name")]); #expect(w.isEmpty, "\(w.words)")
    }

    // MARK: What has to come first

    private static let groups = Relation(id: 11, name: "groups"), people = Relation(id: 12, name: "people"), named = Index(name: "unique_name", columns: ["name"], isUnique: true, text: "")
    private static let groupFacts = TableFacts(columns: [column("id", required: true), column("name"), column("parent")], primaryKey: ["id"], links: [Link(name: "up", columns: ["parent"], table: 11, target: ["id"])], indexes: [named])
    private static let peopleFacts = TableFacts(columns: [column("id", required: true), column("name"), column("team")], primaryKey: ["id"], links: [Link(name: "in", columns: ["team"], table: 11, target: ["id"])])
    private static func group(_ id: Int, in parent: Int? = nil, name: String? = nil) -> Waiting.Row { Waiting.Row(table: groups, facts: groupFacts, row: ["id": "\(id)", "name": name, "parent": parent.map(String.init)]) }
    private static func person(_ id: Int, in team: Int?) -> Waiting.Row { Waiting.Row(table: people, facts: peopleFacts, row: ["id": "\(id)", "name": "P", "team": team.map(String.init)]) }

    @Test func whoeverNamesARowGoesBeforeIt() {
        var w = Waiting(); w.remove([Self.group(1), Self.group(3, in: 2), Self.group(2, in: 1), Self.group(4)]); #expect(w.words == "3.gone 2.gone 1.gone 4.gone", "\(w.words)"); #expect(w.sql.hasPrefix("delete from groups where id = 3;"), "the line says it like that, too")
        w.takeBackAll(); w.remove([Self.group(1)]); w.remove([Self.group(8)]); w.remove([Self.person(70, in: 1), Self.person(71, in: nil)]); #expect(w.words == "70.gone 1.gone 8.gone 71.gone", "also in another table, and later, \(w.words)"); w.takeBackLast(); #expect(w.words == "1.gone 8.gone"); w.takeBackLast(); #expect(w.words == "1.gone")
        w.set([(Self.person(70, in: 1), "name")], to: "X"); #expect(w.words == "70.name=X 1.gone", "it may go along with that one, and then there is nothing left to change"); w.set([(Self.person(70, in: 1), "team")], to: "4"); #expect(w.words == "70.name=X 70.team=4 1.gone", "it doesn't name that any more, \(w.words)")
        w.takeBackAll(); w.remove([Self.group(1, in: 2), Self.group(2, in: 1), Self.group(5, in: 5)]); #expect(w.count == 3 && Set(w.words.split(separator: " ")) == ["1.gone", "2.gone", "5.gone"], "there is no right order in a circle")
    }
    @Test func aValueIsFreeBeforeSomeoneElseGetsIt() {
        var w = Waiting(); w.set([(Self.group(5, name: "A"), "name")], to: "B"); w.remove([Self.group(6, name: "B")]); #expect(w.words == "6.gone 5.name=B", "\(w.words)"); w.keep([Self.group(6, name: "B")]); w.set([(Self.group(6, name: "B"), "name")], to: "C"); #expect(w.words == "6.name=C 5.name=B", "\(w.words)")
        w.takeBackAll(); w.set([(Self.group(5, name: nil), "name")], to: "B"); w.set([(Self.group(6, name: nil), "name")], to: "D"); #expect(w.words == "5.name=B 6.name=D"); w.set([(Self.group(7, name: "Z"), "parent")], to: "1"); #expect(w.words.hasSuffix("7.parent=1"))
        w.takeBackAll(); if let new = RowChange(Self.groups, Self.groupFacts, row: ["name": "B"], kind: .new) { w.add(new) }; w.remove([Self.group(6, name: "B")]); #expect(w.words == "6.gone new", "\(w.words)")
        w.takeBackAll(); w.set([(Self.group(5, name: "A"), "name")], to: "B"); w.set([(Self.group(6, name: "B"), "name")], to: "A"); #expect(w.count == 2, "that works in no order")
    }
    private static func newGroup(_ id: Int, in parent: Int? = nil) -> RowChange { RowChange(groups, groupFacts, row: parent.map { ["id": "\(id)", "parent": "\($0)"] } ?? ["id": "\(id)"], kind: .new)! }
    private static func sorted(_ w: Waiting) -> [String] { w.all.map { c in let id = (c.row["id"] ?? nil) ?? "?"; return c.kind == .new ? "\(id).new" : c.kind == .gone ? "\(id).gone" : c.values.map { "\(id).\($0.column)=\($0.value ?? "null")" }.joined(separator: " ") } }

    /// A row can only be named once it is there, whether it is a new one or only gets that name now.
    @Test func whatIsNamedComesBeforeWhoNamesIt() {
        var w = Waiting(); w.set([(Self.person(70, in: 1), "team")], to: "3"); w.add(Self.newGroup(3)); #expect(Self.sorted(w) == ["3.new", "70.team=3"]); w.takeBackLast(); #expect(Self.sorted(w) == ["70.team=3"])
        w.takeBackAll(); for c in [Self.newGroup(5, in: 4), Self.newGroup(4, in: 6), Self.newGroup(6), Self.newGroup(7, in: 7)] { w.add(c) }; #expect(Self.sorted(w) == ["6.new", "4.new", "5.new", "7.new"], "\(Self.sorted(w)), and one can name itself")
        w.takeBackAll(); w.set([(Self.person(70, in: 1), "team")], to: "9"); w.set([(Self.group(2), "id")], to: "9"); #expect(Self.sorted(w) == ["2.id=9", "70.team=9"], "\(Self.sorted(w))")
        // From a row that goes to one that comes.
        w.takeBackAll(); w.remove([Self.group(1)]); w.set([(Self.person(70, in: 1), "team")], to: "3"); w.add(Self.newGroup(3)); #expect(Self.sorted(w) == ["3.new", "70.team=3", "1.gone"], "\(Self.sorted(w))")
        // The same key again, in another row.
        w.takeBackAll(); w.set([(Self.person(70, in: 2), "team")], to: "3"); w.add(Self.newGroup(3)); w.remove([Self.group(3)]); #expect(Self.sorted(w).last == "70.team=3", "\(Self.sorted(w))")
    }
    /// Once a row is called something else, nobody can name it as before. Its links can also have followed by then, and then the rows with those aren't found any more.
    @Test func whoeverNamesARowGoesBeforeItGetsAnotherKey() {
        var w = Waiting(); w.set([(Self.group(1), "id")], to: "9"); w.remove([Self.person(70, in: 1)]); w.set([(Self.person(71, in: 1), "team")], to: "2"); w.set([(Self.person(72, in: 1), "team")], to: "9"); w.set([(Self.person(73, in: 1), "name")], to: "X"); w.remove([Self.person(74, in: 2)])
        #expect(Self.sorted(w) == ["70.gone", "71.team=2", "73.name=X", "1.id=9", "72.team=9", "74.gone"], "\(Self.sorted(w))")
        // Nothing to do with the key.
        w.takeBackAll(); w.set([(Self.group(1), "name")], to: "N"); w.remove([Self.person(70, in: 1)]); #expect(Self.sorted(w) == ["1.name=N", "70.gone"])
        w.takeBackAll(); w.set([(Self.group(1, in: 2), "id")], to: "8"); w.set([(Self.group(2, in: 1), "id")], to: "9"); #expect(w.count == 2, "there is no right order in a circle")
    }
    /// Only a part of what waits can be saved, too, in whatever order someone has written it.
    @Test func aPartIsPutInOrderToo() {
        var w = Waiting(); w.set([(Self.person(70, in: 1), "team")], to: "3"); w.add(Self.newGroup(3)); w.remove([Self.group(8)]); let some = Array(w.all.prefix(2)); #expect(Waiting.inOrder(some.reversed()).map(\.sql) == some.map(\.sql) && Waiting.inOrder([]).isEmpty)
        w.takeBackAll(); w.set(1, "name", "A"); w.set(2, "name", "B"); #expect(Waiting.inOrder(w.all.reversed()).map(\.sql) == w.all.reversed().map(\.sql), "what doesn't matter stays as it was written")
    }
    @Test func namingOneRowAgainAndAgainIsQuick() {
        let n = 20_000, start = Date(); var w = Waiting(); w.set((1...n).map { (Self.person($0, in: 1), "team") }, to: "3"); w.add(Self.newGroup(3)); w.set([(Self.group(1), "id")], to: "9"); #expect(w.count == n + 2 && w.all.first?.kind == .new && w.all.last?.table == Self.groups); #expect(Date().timeIntervalSince(start) < 5)
    }
    /// The line shows it, wherever it stands in there.
    @Test func theLatestChangeIsTheOneSomeoneJustMade() {
        var w = Waiting(); func latest() -> String? { w.latest.map { (w.sql as NSString).substring(with: $0) } }
        #expect(latest() == nil); w.set(1, "name", "Zoë 👩🏽‍🚀"); w.set(2, "name", "B"); #expect(latest() == w.all[1].sql); w.set(1, "plan", "C"); #expect(latest() == w.all[0].sql && latest()?.contains("'C'") == true, "\(latest() ?? "")"); w.takeBackLast(); #expect(latest() == w.all[1].sql)
        w.takeBackAll(); w.remove([Self.group(1)]); w.remove([Self.person(70, in: 1)]); #expect(latest() == "delete from people where id = 70" && w.sql.hasPrefix(latest()!), "\(latest() ?? "")"); w.takeBackLast(); #expect(latest() == "delete from groups where id = 1")
        w.takeBackAll(); w.set(1, "name", "A"); w.set(2, "name", "B"); w.set(2, "name", "Old"); #expect(latest() == w.all[0].sql && w.count == 1, "that one is as it was")
    }
    @Test func aLongChainIsQuick() {
        let n = 20_000, start = Date(); var w = Waiting(); w.remove((1...n).map { Self.group($0, in: $0 == 1 ? nil : $0 - 1) }); #expect(w.count == n && w.all.first?.row["id"] == "\(n)" && w.all.last?.row["id"] == "1"); #expect(Date().timeIntervalSince(start) < 5)
    }

    // MARK: Saving

    @Test func whatIsSavedDoesNotComeBack() {
        var w = Waiting(); w.set(1, "name", "X"); w.set(1, "name", "Y"); w.remove([line(2)]); w.keep([line(2)]); w.set(2, "note", "n"); w.saved(w.all, [row(1, name: "Y"), row(2, note: "n")], until: w.last); #expect(w.isEmpty && !w.takeBackLast(), "\(w.words)")
    }
    @Test func whatIsChangedWhileSavingGoesOnWaiting() {
        var w = Waiting(); w.set(1, "name", "A"); let wish = w.all, until = w.last; w.set(1, "plan", "B"); w.set(1, "name", "A2"); w.set(2, "note", "C"); #expect(w.still(wish).isEmpty, "that isn't what waits any more")
        w.saved(wish, [row(1, name: "A")], until: until); #expect(w.words == "1.name=A2 1.plan=B 2.note=C" && w.base(1, "name") == "A", "\(w.words)"); w.takeBackLast(); w.takeBackLast(); #expect(w.words == "1.plan=B", "\(w.words)"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
    }
    @Test func onlyWhatStillWaitsIsSaved() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "plan", "B"); w.remove([line(2)]); let wish = w.all, until = w.last; w.set(1, "name", "A2"); w.keep([line(2)]); let now = w.still(wish); #expect(now.count == 1 && now[0].values.map(\.column) == ["plan"])
        w.saved(now, [row(1, plan: "B")], until: until); #expect(w.words == "1.name=A2", "\(w.words)"); w.takeBackLast(); #expect(w.words == "1.name=A2 2.gone", "keeping it was the last step, \(w.words)"); while w.takeBackLast() {}; #expect(w.isEmpty, "\(w.words)")
    }
    /// Someone else has changed the plan, and only the name is saved. What the server says about the plan mustn't be taken for what was there before.
    @Test func whatTheServerSaysAboutTheRestIsNotTakenForOld() {
        var w = Waiting(); w.set(1, "name", "A"); let wish = w.all, until = w.last; w.set(1, "plan", "Mine"); w.saved(wish, [row(1, name: "A", plan: "Theirs", note: "by a trigger")], until: until)
        #expect(w.words == "1.plan=Mine" && w.base(1, "plan") == "free" && w.base(1, "note") == "by a trigger"); w.remove([line(1, row(1, name: "A", plan: "Theirs", note: "by a trigger"))]); #expect(w.base(1, "plan") == "free", "\(String(describing: w.base(1, "plan")))")
    }
    @Test func aValueTheServerSpellsDifferentlyIsSavedAllTheSame() {
        var w = Waiting(); w.set(1, "name", "MINE"); let wish = w.all, until = w.last; w.set(1, "plan", "B"); w.saved(wish, [row(1, name: "mine")], until: until); #expect(w.words == "1.plan=B" && w.base(1, "name") == "mine", "\(w.words)")
    }
    @Test func aKeyCanBeChanged() {
        var w = Waiting(); w.set(1, "id", "7"); let wish = w.all, until = w.last; w.set(1, "plan", "B"); w.saved(wish, [row(7)], until: until); #expect(w.words == "7.plan=B", "\(w.words)"); w.set(7, "note", "n"); #expect(w.all.count == 1 && w.count == 2); w.takeBackLast(); w.takeBackLast(); #expect(w.isEmpty)
    }
    @Test func newRowsAreSavedOnce() {
        var w = Waiting(); let new = RowChange(users, facts, row: row(1), kind: .new)!; w.add(new); w.add(RowChange(users, facts, row: row(1), kind: .new)!); #expect(w.words == "new new"); let wish = [new]; w.saved(wish, [row(8)], until: w.last); #expect(w.words == "new"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
    }
    @Test func puttingBackLeavesWhatWaits() {
        var w = Waiting(); w.set(1, "name", "A2", row(1, name: "A")); w.set(1, "plan", "B", row(1, name: "A")); var back = RowChange(users, facts, row: row(1, name: "A"))!; back.set("name", to: "Old")
        w.saved([back], [row(1)], until: 0); #expect(w.words == "1.name=A2 1.plan=B" && w.base(1, "name") == "Old", "\(w.words)"); w.takeBackLast(); #expect(w.words == "1.name=A2"); w.takeBackLast(); #expect(w.isEmpty)
    }

    /// Someone has put it right in the line while it was being saved. What they mean is what stands there, whatever that was before.
    @Test func whatIsPutRightMeanwhileComesAfterIt() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(2, "name", "B"); let wish = w.all, until = w.last, now = [row(1, name: "A"), row(2, name: "B")]
        func after(_ text: String) -> Waiting { var c = w; c.saved(wish, now, until: until, later: read(c, text).changes); return c }
        var c = after(w.sql.replacingOccurrences(of: "'A'", with: "'A2'")); #expect(c.words == "1.name=A2" && c.base(1, "name") == "A", "\(c.words)"); c.takeBackLast(); #expect(c.isEmpty && !c.takeBackLast())
        c = after(w.sql.replacingOccurrences(of: "'A'", with: "'Old'")); #expect(c.words == "1.name=Old" && c.base(1, "name") == "A", "back to what it was before: \(c.words)"); c = after(w.sql); #expect(c.isEmpty && !c.takeBackLast(), "\(c.words)")
        // Only one of them is being saved, and the other one still waits.
        c = w; c.saved([wish[0]], [now[0]], until: until, later: read(c, w.sql.replacingOccurrences(of: "'A'", with: "'A2'").replacingOccurrences(of: "'B'", with: "'B2'")).changes); #expect(c.words == "2.name=B2 1.name=A2" || c.words == "1.name=A2 2.name=B2", "\(c.words)"); c.takeBackLast(); #expect(c.words == "2.name=B", "\(c.words)")
        // A row that is gone can't be changed any more.
        c = Waiting(); c.remove([line(1)]); let gone = c.all; c.saved(gone, [row(1)], until: c.last, later: read(c, "update users set name = 'A' where id = 1").changes); #expect(c.isEmpty, "\(c.words)")
    }
    /// The new row is there by then.
    @Test func aCopyPutRightMeanwhileIsAChangeToTheNewRow() {
        var standard = column("plan"); standard.standard = "'free'::text"; let f = TableFacts(columns: [column("id", required: true), column("name"), standard, column("note")], primaryKey: ["id"])
        var w = Waiting(); w.add(RowChange(users, f, row: ["name": "a", "plan": "pro", "note": "n"], kind: .new)!); let wish = w.all, until = w.last, now = [row(8, name: "a", plan: "pro", note: "n")]
        func after(_ text: String) -> [String] { var c = w; c.saved(wish, now, until: until, later: read(c, text).changes); let all = c.all.map(\.sql); c.takeBackLast(); #expect(c.isEmpty); return all }
        #expect(after(w.sql) == [] && after("insert into users (note, name, plan) values ('n', 'b', 'gold')") == ["update users set name = 'b', plan = 'gold' where id = 8"])
        #expect(after("insert into users (name) values ('a')") == ["update users set note = null where id = 8"], "what the server would have filled in isn't known here, so it stays")
        // Taken over before it was saved, because something else was changed as well.
        var c = w; c.take(read(c, "insert into users (name, plan, note) values ('b', 'pro', 'n')").changes); c.set(1, "name", "A"); c.saved(wish, now, until: until); #expect(c.all.map(\.sql) == ["update users set name = 'b' where id = 8", "update users set name = 'A' where id = 1"], "\(c.all.map(\.sql))")
        c.takeBackLast(); #expect(c.all.map(\.sql) == ["update users set name = 'b' where id = 8"]); c.takeBackLast(); #expect(c.isEmpty && !c.takeBackLast())
        #expect(Waiting.left(of: read(w, "insert into users (name, plan, note) values ('b', 'pro', 'n')").changes, after: wish, now).map(\.sql) == ["update users set name = 'b' where id = 8"])
    }

    // MARK: What someone else has done

    private func news(_ c: RowChange, _ now: [String: String?]) -> [Waiting.News] { [Waiting.News(c, now: now)] }

    @Test func whoLeavesTheirsChangesOnlyTheRest() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "plan", "B"); w.set(1, "note", "C"); w.yield(news(w.all[0], ["name": "Theirs"])); #expect(w.words == "1.plan=B 1.note=C" && w.base(1, "name") == "Theirs", "\(w.words)")
        w.takeBackLast(); #expect(w.words == "1.plan=B", "an answer is no step, so it doesn't come back, \(w.words)"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
        w.set(1, "name", "A"); w.set(1, "plan", "B"); w.yield(news(w.all[0], ["name": "Theirs", "plan": "gold"])); #expect(w.isEmpty && !w.takeBackLast())
    }
    @Test func whoInsistsChangesWhatIsThereNow() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "plan", "B"); w.insist(news(w.all[0], ["name": "Theirs"])); #expect(w.words == "1.name=A 1.plan=B" && w.base(1, "name") == "Theirs" && w.base(1, "plan") == "free", "\(w.words)")
        w.takeBackLast(); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast(), "the steps are the same ones"); w.set(1, "name", "A"); w.insist(news(w.all[0], ["name": "A"])); #expect(w.isEmpty && !w.takeBackLast(), "they have had the same idea")
        w.remove([line(1)]); w.insist(news(w.all[0], ["plan": "gold"])); #expect(w.words == "1.gone" && w.base(1, "plan") == "gold" && w.all[0].expected == ["1", "Old", "gold", nil], "what happens to it after that is news again")
    }
    /// A row that is gone can't come back. So a yes is about what someone has heard, and another value after that is news again. Only then they know that it goes on changing.
    @Test func aYesToDeletingIsAboutWhatWasSaid() {
        var w = Waiting(); w.remove([line(1), line(2)]); w.set(4, "plan", "B"); w.remove([line(5, of: orders)]); let wish = w.all; w.remove([line(3)]); let all = ["id", "name", "plan", "note"]
        #expect(!w.all[0].hasHeard(of: ["plan"])); w.insist(news(w.all[0], ["plan": "gold"]), on: wish)
        #expect(w.all.map(\.checked) == [all, all, ["plan"], all, all] && w.all[0].expected == ["1", "Old", "gold", nil], "\(w.all.map(\.checked))"); #expect(w.all.map { $0.hasHeard(of: ["plan"]) } == [true, true, false, false, false] && !w.all[0].hasHeard(of: ["plan", "name"]))
        w.keep([line(2)]); w.remove([line(2)]); #expect(w.all.last?.hasHeard(of: ["plan"]) == false, "that is a new decision")
    }
    /// A program can change something in such rows all the time. When the question is only about the columns, the yes is about whatever is in them, and nobody has to hear it again for each of the rows.
    @Test func aYesToWhateverIsInThemStays() {
        var w = Waiting(); w.remove([line(1), line(2)]); w.set(4, "plan", "B"); w.remove([line(5, of: orders)]); let wish = w.all; w.remove([line(3)]); let all = ["id", "name", "plan", "note"], some = ["id", "name", "note"]
        w.insist(news(w.all[0], ["plan": "gold"]), on: wish, whatever: true); #expect(w.words == "1.gone 2.gone 4.plan=B 5.gone 3.gone" && w.all.map(\.checked) == [some, some, ["plan"], all, all], "\(w.all.map(\.checked))")
        #expect(w.all[0].check == "select id, name, note from public.users where id = 1" && w.all[0].expected == ["1", "Old", nil]); #expect(w.still(wish).map(\.checked) == [some, some, ["plan"], all])
        w.keep([line(2)]); w.remove([line(2)]); #expect(w.all.last?.checked == all, "that is a new decision"); w.takeBackLast(); w.takeBackLast(); #expect(w.words.contains("2.gone"))
    }
    @Test func thousandsOfYesesAreQuick() {
        let n = 20_000, start = Date(); var w = Waiting(); w.remove((1...n).map { line($0) }); w.insist(w.all.map { .init($0, now: ["plan": "gold"]) }, on: w.all, whatever: true); #expect(w.all.allSatisfy { $0.checked.count == 3 }); #expect(Date().timeIntervalSince(start) < 5)
        w.yield(w.all.map { .init($0, now: ["name": "B"]) }); #expect(w.isEmpty); w.set((1...n).map { (line($0), "name") }, to: "A"); w.yield(w.all.map { .init($0, now: ["name": "B"]) }); #expect(w.isEmpty && Date().timeIntervalSince(start) < 9)
    }
    /// The same for a value that others keep changing. Another value there is another decision, and so is anything that is begun anew.
    @Test func aYesToAValueIsAboutWhatWasSaid() {
        var w = Waiting(); w.set(1, "plan", "B"); w.set(1, "name", "A"); w.set(2, "plan", "B"); w.set(3, "name", "A"); w.insist(news(w.all[0], ["plan": "gold"]), on: w.all); #expect(w.all.map { $0.hasHeard(of: ["plan"]) } == [true, true, false] && w.all[0].checked == ["plan", "name"] && w.base(1, "plan") == "gold")
        w.insist(news(w.all[0], ["plan": "new"]), on: w.all, whatever: true); #expect(w.all.map(\.checked) == [["name"], [], ["name"]] && w.all[1].check == "select  from public.users where id = 2", "\(w.all[1].check ?? "")"); #expect(w.all.map { c in c.reverse(stored: c.row.merging(c.values.map { ($0.column, $0.value) }) { $1 }) == nil } == [true, true, false], "nobody knows what was there")
        w.set(1, "plan", "B"); #expect(w.all[0].checked == ["name"], "that is the same value"); w.set(1, "plan", "C"); #expect(w.all[0].checked == ["plan", "name"] && !w.all[0].hasHeard(of: ["plan"])); w.unhear(); #expect(w.all.map(\.checked) == [["plan", "name"], ["plan"], ["name"]] && !w.all[1].hasHeard(of: ["plan"]))
        w.takeBackAll(); w.remove([line(1), line(2)]); w.insist(news(w.all[0], ["plan": "gold"]), on: w.all, whatever: true); w.unhear(); #expect(w.all.allSatisfy { $0.checked.count == 4 && !$0.hasHeard(of: ["plan"]) } && w.base(1, "plan") == "gold")
    }
    /// An answer is about the rows and columns that were asked about, with what is wanted there by now.
    @Test func anAnswerIsAboutTheSamePlaces() {
        var w = Waiting(); w.set(1, "name", "Roa"); w.set(2, "name", "B"); w.remove([line(3), line(4)]); w.set(5, "note", "x"); let asked = w.all; func left() -> String { var v = Waiting(); v.take(Waiting.about(asked, in: w.all), adds: true); return v.words }; #expect(left() == w.words)
        w.set(1, "name", "Rao"); w.set(1, "plan", "gold"); w.leave([(line(2), "name")]); w.keep([line(3)]); w.set(3, "name", "C"); w.remove([line(5)]); w.set(6, "name", "D"); #expect(left() == "1.name=Rao 4.gone", "\(left())"); #expect(Waiting.about(asked, in: w.all.filter { $0.kind == .values }).map(\.sql) == ["update users set name = 'Rao' where id = 1"])
        let copy = RowChange(users, facts, row: ["name": "new"], kind: .new)!, other = RowChange(users, facts, row: ["name": "new"], kind: .new)!; #expect(Waiting.about([copy], in: [other, copy]) == [copy], "two new rows are two, also when they look the same")
    }
    @Test func tellsWhatHasBeenMadeOfAChange() {
        var w = Waiting(); w.set(1, "name", "A"); w.remove([line(2)]); w.add(RowChange(orders, facts, row: ["name": "new"], kind: .new)!); func made(_ text: String) -> [Bool] { w.all.map { $0.isBegun(in: text) } }
        #expect(w.all.enumerated().allSatisfy { i, c in made(c.sql + " and true").enumerated().allSatisfy { $1 == (i == $0) } }); #expect(made("delete from users where id = 9") == [false, true, false] && made("delete from users_old where id = 2") == [false, false, false] && made("select * from users") == [false, false, false])
    }
    @Test func onlyWhatWasAskedAboutIsTakenBack() {
        var w = Waiting(); w.set(1, "name", "A"); w.set([(line(1), "plan"), (line(2), "plan")], to: "B"); w.set(3, "name", "C"); let ids = Set([w.all[0].id, w.all[1].id]); #expect(w.takeBackLast(of: ids) && w.words == "1.name=A 3.name=C", "\(w.words)"); #expect(w.takeBackLast(of: ids) && w.words == "3.name=C" && !w.takeBackLast(of: ids))
    }
    /// Whoever begins anew is asked again. That is so for what comes back with a step back, too.
    @Test func aYesIsForgottenEverywhere() {
        var w = Waiting(); w.set(1, "plan", "B"); w.insist(news(w.all[0], ["plan": "gold"]), on: w.all, whatever: true); w.set(1, "plan", "C"); #expect(w.all[0].checked == ["plan"])
        w.unhear(); w.takeBackLast(); #expect(w.words == "1.plan=B" && w.all[0].checked == ["plan"] && !w.all[0].hasHeard(of: ["plan"]), "\(w.words), \(w.all[0].checked)")
    }
    /// A yes is about what was going to be done. Deleting a row is something else than changing it, and another value is another decision.
    @Test func aYesIsAboutWhatWasGoingToBeDone() {
        var c = RowChange(users, facts, row: row(1), kind: .gone)!; c.hear(of: ["plan"], whatever: true); #expect(!c.checked.contains("plan")); c.set("plan", to: "B"); #expect(c.kind == .values && c.checked == ["plan"] && !c.hasHeard, "\(c.checked)")
        var w = Waiting(); w.set(1, "plan", "B"); w.insist(news(w.all[0], ["plan": "new"]), on: w.all, whatever: true); #expect(w.all[0].checked.isEmpty)
        let gone = read(w, "delete from users where id = 1").changes.first, other = read(w, "update users set plan = 'C' where id = 1").changes.first, same = read(w, "update users set plan = 'B' where id = 1").changes.first
        #expect(gone?.checked.contains("plan") == true && gone?.hasHeard == false, "\(gone?.checked ?? [])"); #expect(other?.checked == ["plan"] && other?.hasHeard == false); #expect(same?.checked == [], "the same value as before")
    }
    /// Nobody knows any more what is in that column. Emptying it is a change all the same.
    @Test func whatIsntKnownCanBeEmptied() {
        var c = RowChange(users, facts, row: ["id": "1", "name": "Old"])!; c.set("plan", to: nil); #expect(c.values.map(\.column) == ["plan"] && !c.isEmpty)
    }
    @Test func aRowThatIsSparedHasItsChangesAgain() {
        var w = Waiting(); w.set(1, "name", "A"); w.remove([line(1)]); w.set(2, "name", "B"); w.yield(news(w.all.first { $0.kind == .gone }!, ["plan": "gold"])); #expect(w.words == "1.name=A 2.name=B", "\(w.words)"); w.takeBackLast(); #expect(w.words == "1.name=A", "\(w.words)"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast(), "it isn't going to be deleted once more")
        w.remove([line(1)]); w.remove([line(2), line(4)]); w.set(3, "name", "C"); w.spare(w.all.filter { $0.kind == .gone }); #expect(w.words == "3.name=C", "\(w.words)"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
        w.remove([line(1), line(2)]); w.spare([w.all[0]]); #expect(w.words == "2.gone"); w.takeBackLast(); #expect(w.isEmpty); w.remove([line(1)]); w.keep([line(1)]); w.remove([line(1)]); w.spare(w.all); #expect(w.isEmpty, "\(w.words)"); w.takeBackLast(); #expect(w.words == "1.gone"); w.takeBackLast(); #expect(w.isEmpty)
    }
    @Test func whatIsAboutARowThatIsGoneGoesWithIt() {
        var w = Waiting(); w.set(1, "name", "A"); w.set([(line(1), "note"), (line(2), "note")], to: "n"); w.drop([w.all[0]]); #expect(w.words == "2.note=n"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
    }

    // MARK: Written differently in the line

    private func read(_ w: Waiting, _ text: String) -> Waiting.Reading { w.read(SQLText(text).statements) }
    /// What waits after all of it has been taken over, and what is going to be saved then.
    private func taken(_ w: Waiting, _ text: String) -> (words: String, wish: String, typed: Int) { var c = w; let r = read(w, text); c.take(r.changes); var wish = c.still(r.changes).map(\.sql).joined(separator: "; "); wish = wish.replacingOccurrences(of: "update users set ", with: ""); return (c.words, wish, r.typed.count) }

    @Test func whatIsWrittenDifferentlyIsTakenOver() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(2, "plan", "B"); w.remove([line(3)]); #expect(w.sql == "update users set name = 'A' where id = 1;\nupdate users set plan = 'B' where id = 2;\ndelete from users where id = 3")
        let same = taken(w, w.sql); #expect(same.words == w.words && same.typed == 0 && read(w, w.sql).changes.map(\.sql) == w.all.map(\.sql)); var c = w; c.take(read(w, w.sql).changes); #expect(c.last == w.last, "nothing is different, so that is no step")
        c.take(read(w, w.sql.replacingOccurrences(of: "'A'", with: "'Älter, it''s ; me'")).changes); #expect(c.words == "1.name=Älter, it's ; me 2.plan=B 3.gone", "\(c.words)"); c.takeBackLast(); #expect(c.words == w.words, "all of it is one step")
        #expect(taken(w, "UPDATE Users SET\n  \"name\"=null , note = 'n'\nWHERE id=1 -- yes\n; delete from public.users where id = 2; delete from users where id = 3;") == ("1.name=null 1.note=n 2.gone 3.gone", "name = null, note = 'n' where id = 1; delete from users where id = 2; delete from users where id = 3", 0), "\(taken(w, "UPDATE Users SET\n  \"name\"=null , note = 'n'\nWHERE id=1 -- yes\n; delete from public.users where id = 2; delete from users where id = 3;"))")
        #expect(taken(w, "update users set name = 'A' where id = 1; update users set plan = 'B' where id = 2; update users set name = 'stays' where id = 3").words == "1.name=A 2.plan=B 3.name=stays"); #expect(taken(w, w.sql.replacingOccurrences(of: "'A'", with: "'Old'")).words == "2.plan=B 3.gone", "it is as it was")
    }
    /// Nobody has said that it isn't wanted any more.
    @Test func whatIsntInTheLineGoesOnWaiting() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "plan", "B"); w.remove([line(2)]); let part = taken(w, "update users set plan = 'C', note = 'n' where id = 1"); #expect(part == ("1.name=A 1.plan=C 1.note=n 2.gone", "plan = 'C', note = 'n' where id = 1", 0), "\(part)")
        #expect(taken(w, "delete from users where id = 2") == ("1.name=A 1.plan=B 2.gone", "delete from users where id = 2", 0)); #expect(read(w, "").isEmpty && read(w, " ; -- nothing").isEmpty)
    }
    @Test func aNewRowCanBeMadeDifferent() {
        var w = Waiting(); w.add(RowChange(users, facts, row: ["name": "a", "note": "n"], kind: .new)!); w.add(RowChange(users, facts, row: ["name": "b"], kind: .new)!); w.add(RowChange(orders, facts, row: ["name": "o"], kind: .new)!); let all = w.sql.components(separatedBy: ";\n"); #expect(all == ["insert into users (name, note) values ('a', 'n')", "insert into users (name) values ('b')", "insert into orders (name) values ('o')"])
        func lines(_ s: String) -> [String] { var c = w; let r = read(w, s); #expect(r.typed.isEmpty); c.take(r.changes); #expect(c.still(r.changes).count == r.changes.count); return c.all.map(\.sql) }
        #expect(lines([all[0], "insert into users (id, name, note) values (77, 'c', default)", all[2]].joined(separator: ";")) == [all[0], "insert into users (id, name) values (77, 'c')", all[2]], "what is exactly as it was isn't the one that was changed"); #expect(lines("insert into users (name) values ('z')")[0] == "insert into users (name) values ('z')" && lines("insert into orders (id) values (5)") == [all[0], all[1], "insert into orders (id) values (5)"])
        var c = w; c.take(read(w, "insert into users (name) values (null)").changes); #expect(c.all[0].row == ["name": nil]); c.takeBackLast(); #expect(c.all.map(\.sql) == all)
    }
    /// It can only be run as it is, and then it is there instead of what waited.
    @Test func whatHasToBeWorkedOutIsTyped() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "plan", "B"); w.set(1, "name", "C", of: orders); w.remove([line(2)]); w.add(RowChange(users, facts, row: ["name": "n"], kind: .new)!); let before = w.words
        func left(_ s: String) -> String { var c = w; let r = read(w, s); #expect(r.changes.isEmpty && r.typed.count == 1, "\(s)"); c.forget(r.typed.compactMap(\.instead)); return c.words }
        #expect(left("update users set name = upper(name) where id = 1") == "1.plan=B 1.name=C 2.gone new" && left("update users set name = 'x', plan = plan || 'x' where id = 1 returning *") == "1.name=C 2.gone new" && left("update users set name = 'x' where id = 1 returning *") == "1.plan=B 1.name=C 2.gone new", "\(left("update users set name = upper(name) where id = 1"))")
        #expect(left("delete from users where id = 2 returning id") == "1.name=A 1.plan=B 1.name=C new" && left("insert into users (name) values (upper('n'))") == "1.name=A 1.plan=B 1.name=C 2.gone" && left("insert into users (name) values ('n') on conflict do nothing") == "1.name=A 1.plan=B 1.name=C 2.gone" && ["insert into users values (1)", "insert into users default values", "insert into users (name, plan) select name, plan from users limit 1", "insert into users (name) values ('a'), ('b')"].allSatisfy { left($0) == "1.name=A 1.plan=B 1.name=C 2.gone" } && left("update users set note = now() where id = 1") == before)
        for s in ["select * from users where id = 1", "update users set name = 'x'", "update users set name = 'x' where id = 12", "update users set name = 'x' where id = 1 or true", "update users set name = 'x' where id > 1", "update users set name = 'x' where id = 1 and name = 'Old'", "update users u set name = 'x' where id = 1", "update only users set name = 'x' where id = 1", "update users set (name) = ('x') where id = 1", "update users set name = 'x' from orders where id = 1",
                  "update other.users set name = 'x' where id = 1", "update people set name = 'x' where id = 1", "delete from users", "delete from users using orders where id = 2", "insert into orders (name) values ('n')", "insert into orders values (1)", "with x as (select 1) delete from users where id = 2", "truncate users", "update users set name = 'x' where id = 1 and id = 1"] { #expect(left(s) == before, "\(s)") }
        #expect(left("update users set nothing = 'x' where id = 1") == before && left("update users set name = 5 where id = 1") == "1.plan=B 1.name=C 2.gone new", "a number in a text may be written differently by the server"); #expect(left("update users set name = 'a', name = 'b' where id = 1").hasPrefix("1.plan=B")); let two = read(w, "select 1; delete from users where id = 2; update users set name = name || 'x' where id = 1"); #expect(two.changes.count == 1 && two.typed.map(\.statement.text) == ["select 1", "update users set name = name || 'x' where id = 1"] && two.typed[0].instead == nil)
    }
    /// Nothing at all is fine for a text. For a number or a day it is a mistake, and the server says so.
    @Test func nothingIsOnlyAValueForATextInTheLine() {
        let types = ["integer", "numeric", "boolean", "date", "timestamp with time zone", "time", "uuid", "jsonb", "text[]", "character varying(9)", "bytea"], f = TableFacts(columns: [column("id", required: true)] + types.enumerated().map { Column(number: $0 + 2, name: "c\($0)", type: $1) }, primaryKey: ["id"]); var all: [String: String?] = ["id": "1"]; for i in types.indices { all["c\(i)"] = "x" }
        var taken: [String] = []; for (i, t) in types.enumerated() { var w = Waiting(); w.set([(Waiting.Row(table: users, facts: f, row: all), "c\(i)")], to: "1"); let r = w.read(SQLText("update users set c\(i) = '' where id = 1").statements); #expect(r.changes.count + r.typed.count == 1); if !r.changes.isEmpty { taken.append(t) } }
        #expect(taken == ["character varying(9)", "bytea"], "\(taken)")
    }
    /// Of several new rows, the one that has most of it is the one that was written differently.
    @Test func findsTheNewRowThatIsMeant() {
        var w = Waiting(); for n in ["a", "b", "c"] { w.add(RowChange(users, facts, row: ["name": n, "plan": "free", "note": n + n], kind: .new)!) }; let all = w.all.map(\.sql)
        func changed(_ s: String) -> [String?] { let r = read(w, s); #expect(r.typed.isEmpty && r.changes.count == 1, "\(s)"); return r.changes.map { c in w.all.firstIndex { $0.id == c.id }.map { ["a", "b", "c"][$0] } } }
        #expect(changed("insert into users (name, plan, note) values ('b', 'pro', 'bb')") == ["b"] && changed("insert into users (name, plan, note) values ('x', 'free', 'cc')") == ["c"] && changed("insert into users (name) values ('z')") == ["a"], "when nothing speaks for another one, it's the first"); #expect(changed(all[2]) == ["c"])
        let r = read(w, "insert into users (name, plan, note) values ('c', 'free', upper('cc'))"); #expect(r.typed.first?.instead?.id == w.all[2].id)
    }
    /// The server gives out the key by itself, and works out one more column. Neither can be written, and still the key says which row it is.
    @Test func aKeyFromTheServerSaysWhichRowItIs() {
        var id = column("id", required: true), sum = column("sum"); id.isGenerated = true; sum.isGenerated = true
        let f = TableFacts(columns: [id, column("name"), sum], primaryKey: ["id"]), t = Relation(id: 7, name: "team"), one = Waiting.Row(table: t, facts: f, row: ["id": "1", "name": "Old", "sum": "s"]), two = Waiting.Row(table: t, facts: f, row: ["id": "2", "name": "Old", "sum": "s"])
        var w = Waiting(); w.set([(one, "name")], to: "A"); w.remove([two]); w.add(RowChange(t, f, row: ["name": "n"], kind: .new)!); let r = read(w, w.sql.replacingOccurrences(of: "'A'", with: "'B'").replacingOccurrences(of: "where id = 2", with: "where id=2").replacingOccurrences(of: "('n')", with: "('m')"))
        #expect(r.typed.isEmpty && r.changes.map(\.sql) == ["update team set name = 'B' where id = 1", "delete from team where id = 2", "insert into team (name) values ('m')"], "\(r.changes.map(\.sql)), \(r.typed.map(\.statement.text))")
        // These can only be refused by the server, so they go there as they are. What it fills in can be named in a new row.
        for s in ["update team set id = 5 where id = 1", "update team set name = 'B', sum = 'x' where id = 1", "insert into team (id, name) values (9, 'm')", "insert into team (sum) values ('x')"] { let r = read(w, s); #expect(r.changes.isEmpty && r.typed.count == 1, "\(s) → \(r.changes.map(\.sql))"); #expect((r.typed.first?.instead == nil) == s.contains("set id"), "\(s)") }
        #expect(read(w, "insert into team (id, name) values (default, 'm')").changes.map(\.sql) == ["insert into team (name) values ('m')"])
    }
    /// Whatever can wait here is read again as exactly that.
    @Test func everyValueIsReadAsItWasWritten() {
        let kinds: [(String, [String?])] = [("bigint", ["0", "-5", "9223372036854775807", nil]), ("integer", ["40.5", "1e3", "", "forty", "-1"]), ("numeric", ["0.10", "-1.5e-7", "NaN"]), ("real", ["0.1", "-3"]), ("boolean", ["t", "f", nil]), ("text", ["", " ", "it's", "a\\b\nc", "null", "'';--", "Zoë 👩🏽‍🚀", "$$", "e'x'", "caf\u{e9}", "cafe\u{301}", nil]), ("jsonb", ["{\"a\": [1, \"it's\"]}", "5"]), ("timestamp with time zone", ["2026-01-01 00:00:00+00"]), ("bytea", ["\\x00ff"]), ("text[]", ["{a,\"b c\"}"])]
        for (i, (type, values)) in kinds.enumerated() {
            let f = TableFacts(columns: [column("id", required: true), Column(number: 2, name: "Odd \"one\"", type: type)], primaryKey: ["id"]), t = Relation(id: 5, schema: "Other", name: "order", isVisible: i % 2 == 0)
            for v in values {
                var c = RowChange(t, f, row: ["id": "-7", "Odd \"one\"": "before"])!; c.set("Odd \"one\"", to: v); var w = Waiting(); w.set([(Waiting.Row(table: t, facts: f, row: ["id": "-7", "Odd \"one\"": "before"]), "Odd \"one\"")], to: v); w.add(RowChange(t, f, row: ["Odd \"one\"": v], kind: .new)!)
                for s in [w.all[0].sql + " ", w.all[0].sql.replacingOccurrences(of: " where ", with: "  where ")] { let r = read(w, s); #expect(r.typed.isEmpty && r.changes.count == 1 && r.changes[0].sql == c.sql, "\(s) → \(r.changes.map(\.sql))") }
                let new = read(w, w.all[1].sql.replacingOccurrences(of: ") values (", with: ")  values ( ")); #expect(new.typed.isEmpty && new.changes.map(\.sql) == [w.all[1].sql], "\(w.all[1].sql) → \(new.changes.map(\.sql))")
            }
        }
    }
    @Test func readsALongLineQuickly() {
        var w = Waiting(); w.set((1...4000).map { (line($0), "name") }, to: "A"); let text = w.sql.replacingOccurrences(of: "'A'", with: "'B'"), start = Date(), r = read(w, text); #expect(r.changes.count == 4000 && r.typed.isEmpty); w.take(r.changes); #expect(w.all.allSatisfy { $0["name"] == "B" } && Date().timeIntervalSince(start) < 4, "\(Date().timeIntervalSince(start)) s")
    }
    /// Two texts can look the same and be different ones for the server.
    @Test func whatOnlyLooksTheSameIsDifferent() {
        let composed = "caf\u{e9}", apart = "cafe\u{301}"; #expect(composed == apart && !same(composed, apart) && same(apart, "cafe\u{301}") && same(nil, nil) && !same(nil, "") && same("", "") && Set([Exact(composed), Exact(apart), Exact(nil), Exact("")]).count == 4)
        let f = TableFacts(columns: [Column(number: 1, name: "path", type: "text", isRequired: true), column("note")], primaryKey: ["path"]), t = Relation(id: 6, name: "files"); func file(_ p: String) -> Waiting.Row { Waiting.Row(table: t, facts: f, row: ["path": p, "note": "n"]) }
        var w = Waiting(); w.set([(file(composed), "note")], to: "A"); w.set([(file(apart), "note")], to: "B"); #expect(w.all.count == 2 && w.all[1].fits(["path": apart]) && !w.all[1].fits(["path": composed])); w.set([(file(composed), "path")], to: apart); #expect(w.count == 3, "that is a change, too")
    }

    // MARK: Whatever someone does

    private struct Dice: RandomNumberGenerator { var state: UInt64; mutating func next() -> UInt64 { state &+= 0x9e37_79b9_7f4a_7c15; var z = state; z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9; z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb; return z ^ (z >> 31) } }
    private struct Place: Hashable { var table: UInt32, id: Int, column = "" }

    /// Thousands of things in any order, with a database in which someone else is busy, too.
    @Test(arguments: 0..<60) func nothingIsLostWhateverHappens(seed: Int) {
        var dice = Dice(state: UInt64(seed)), w = Waiting(), there: [Place: [String: String?]] = [:], screen = there, base: [Place: String?] = [:], done: [String] = []
        for t in [users, orders] { for i in 1...4 { there[Place(table: t.id, id: i)] = row(i) } }; screen = there
        func note(_ s: String) { done.append(s); if done.count > 12 { done.removeFirst() } }
        func place(_ c: RowChange, _ column: String = "") -> Place { Place(table: c.table.id, id: Int((c.row["id"] ?? nil) ?? "0")!, column: column) }
        func shown(_ p: Place) -> Waiting.Row { Waiting.Row(table: p.table == 1 ? users : orders, facts: facts, row: screen[p]!) }
        /// What has been changed is against what someone has seen, and not against anything else.
        func look(_ before: Waiting) {
            for c in w.all where c.kind == .values { for v in c.values { let p = place(c, v.column); if base[p] == nil { base[p] = c.row[v.column] ?? nil }; #expect(base[p] == .some(c.row[v.column] ?? nil), "seed \(seed), \(p) after \(done)") } }
            let open = Set(w.all.flatMap { c in c.values.map { place(c, $0.column) } }); for p in base.keys where !open.contains(p) { base[p] = nil }
            // The steps lead exactly to what waits, and none of them does nothing.
            var all: [RowChange.ID: RowChange] = [:]
            for s in w.steps { #expect(!s.parts.isEmpty); for p in s.parts { #expect(p.old != nil || p.new != nil); let now = all[p.id]; #expect(now.map { n in p.old.map(n.isLike) ?? false } ?? (p.old == nil), "seed \(seed) after \(done)"); #expect(!(p.old.map { o in p.new.map(o.isLike) ?? false } ?? false)); all[p.id] = nil; if let n = p.new { all[n.id] = n } } }
            #expect(all.count == w.all.count && w.all.allSatisfy { c in all[c.id].map(c.isLike) ?? false }, "seed \(seed): \(w.words) is not where the steps lead, after \(done)")
            #expect(w.all.allSatisfy { !$0.isEmpty } && Set(w.all.map(\.id)).count == w.all.count)
        }
        /// All of it, or nothing.
        func save(_ wish: [RowChange], until: Int) {
            let all = w.still(wish); guard !all.isEmpty else { return }
            for c in all {
                guard let now = there[place(c)] else { w.drop([c]); note("gone"); return }
                let theirs = c.checked.filter { (now[$0] ?? nil) != (c.row[$0] ?? nil) }
                if !theirs.isEmpty { note("they \(theirs)"); let said = Dictionary(uniqueKeysWithValues: theirs.map { ($0, now[$0] ?? nil) }); if c.kind == .values || w.all.contains(where: { $0.id == c.id }) { for t in theirs { if base[place(c, t)] != nil { base[place(c, t)] = .some(said[t]!) } } }; if Bool.random(using: &dice) { w.insist([.init(c, now: said)], on: Bool.random(using: &dice) ? all : [], whatever: Bool.random(using: &dice)); note("all the same") } else { w.yield([.init(c, now: said)]); note("leave theirs"); #expect(!w.all.contains { o in o.id == c.id && (o.kind == .gone || c.kind == .values && theirs.contains { o[$0] != nil }) }, "seed \(seed) after \(done)") }; return }
            }
            var stored: [[String: String?]] = []
            for c in all {
                if c.kind == .gone { there[place(c)] = nil; stored.append([:]); continue }
                for v in c.values { there[place(c)]![v.column] = v.value; base[place(c, v.column)] = .some(v.value) }; stored.append(there[place(c)]!)
            }
            w.saved(all, stored, until: until); note("saved \(all.map(\.sql))"); for (p, _) in screen { screen[p] = there[p] }
        }
        for n in 0..<400 {
            let before = w, all = screen.keys.sorted { ($0.table, $0.id) < ($1.table, $1.id) }
            guard let p = all.randomElement(using: &dice) else { break }
            let some = all.filter { _ in Int.random(in: 0..<4, using: &dice) == 0 }, column = ["name", "plan", "note"].randomElement(using: &dice)!, value: String? = ["A", "B", "C", "Old", "free", nil, "v\(n)"].randomElement(using: &dice)!
            let kind = Int.random(in: 0..<21, using: &dice), isValue = kind <= 6
            switch kind {
            case 0...5: note("set \(p) \(column) \(value ?? "null")"); w.set([(shown(p), column)], to: value)
            case 6: note("set \(some) \(column)"); w.set(some.map { (shown($0), column) }, to: value)
            case 7: note("remove \(some)"); w.remove(some.map(shown))
            case 8: note("keep \(p)"); w.keep([shown(p)])
            case 9: note("leave \(p) \(column)"); w.leave([(shown(p), column)])
            case 10, 11: let t: Set<UInt32> = [[1], [2], [1, 2]].randomElement(using: &dice)!; note("back in \(t)"); let can = w.canTakeBack(in: t), did = w.takeBackLast(in: t); #expect(can == did && did == !(before.sql == w.sql && before.count == w.count), "seed \(seed) after \(done)"); for c in before.all where !t.contains(c.table.id) { #expect(w.all.contains { $0.id == c.id && $0.isLike(c) }, "that isn't on screen, seed \(seed) after \(done)") }
            case 12: note("they change \(p)"); if there[p] != nil { there[p]![column] = value }
            case 13: if Int.random(in: 0..<4, using: &dice) == 0 { note("they delete \(p)"); there[p] = nil }
            case 14: note("read again"); screen = there
            case 15...17: save(w.all, until: w.last)
            case 18, 19:
                // Someone else is quicker, and while it is being saved, more is changed here.
                let wish = w.all, until = w.last, other = all.randomElement(using: &dice)!; if there[other] != nil, Bool.random(using: &dice) { there[other]![column] = "theirs \(n)" }
                note("save, and meanwhile \(column), they \(other)"); w.set(all.filter { _ in Bool.random(using: &dice) }.map { (shown($0), column) }, to: value); look(before); if Bool.random(using: &dice) { w.remove([shown(p)]); look(before) }; save(wish, until: until)
            default: if let c = w.all.filter({ $0.kind == .gone }).first { note("spare"); w.spare([c]); #expect(!w.all.contains { $0.id == c.id && $0.kind == .gone }) }
            }
            look(before); if isValue { for c in before.all where c.kind == .gone { #expect(w.all.contains { $0.id == c.id && $0.kind == .gone }, "a value is no reason to keep a row, seed \(seed) after \(done)") } }
        }
        while w.takeBackLast() { look(w) }; #expect(w.isEmpty, "seed \(seed): \(w.words)")
    }
}
