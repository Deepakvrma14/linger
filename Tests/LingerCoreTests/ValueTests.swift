import Foundation
import Testing
@testable import LingerCore

private func shown(_ value: String?, _ kind: ValueKind, limit: Int = 300) -> String { cellParts(value, kind, limit: limit).map { p in switch p.tone { case .plain: p.text; case .faint: "(\(p.text))"; case .key: "<\(p.text)>"; case .text: "'\(p.text)'"; case .number: "#\(p.text)#" } }.joined() }

@Suite struct ValueTests {
    @Test func showsWhatMattersFirst() {
        #expect(shown(nil, .text) == "(null)" && shown("", .text) == "" && shown("Ana", .text) == "Ana" && shown("42", .number) == "42")
        #expect(shown("2026-12-17 09:41:02.123456+00", .moment) == "2026-12-17 09:41:02(.123456+00)" && shown("2026-12-17 09:41:02", .moment) == "2026-12-17 09:41:02" && shown("infinity", .moment) == "infinity" && shown("2026-12-17 09:41:02+05:30", .moment) == "2026-12-17 09:41:02(+05:30)")
        #expect(shown("3f2b9c1e-8a41-4c0e-9d3a-2b1c0d9e8f7a", .uuid) == "3f2b9c1e(-8a41-4c0e-9d3a-2b1c0d9e8f7a)" && shown("t", .flag) == "true" && shown("f", .flag) == "(false)" && shown("\\x89504e47", .bytes) == "(\\x)89504e47")
        #expect(shown("a\nb\tc\r\n", .text) == "a( ↵ )b c( ↵ )" && shown("a\u{1b}[31m\u{202e}x", .text) == "a�[31m�x")
        #expect(shown("abcdef", .text, limit: 3) == "abc(…)" && shown(String(repeating: "é", count: 400), .text) == String(repeating: "é", count: 300) + "(…)")
    }
    @Test func showsJSONInOneLine() {
        #expect(shown(#"{"plan": "pro", "seats": 5, "tags": ["a", true, null]}"#, .json) == #"({)<"plan">(: )"pro"(, )<"seats">(: )5(, )<"tags">(: [)"a"(, )true(, )null(]})"# && shown("not json", .json) == "not json" && shown(#""x""#, .json) == #""x""#)
        #expect(shown(#"{"a":1}"#, .json) == #"({)<"a">(: )1(})"#, "written tightly, it still gets its spaces" )
    }
    @Test func laysJSONOutInLines() {
        func lines(_ s: String) -> String? { jsonLines(s).map { $0.map(\.text).joined() } }
        #expect(lines(#"{"a":1,"b":{"c":[1,2,3],"d":[]},"e":{}}"#) == "{\n  \"a\": 1,\n  \"b\": {\n    \"c\": [1, 2, 3],\n    \"d\": []\n  },\n  \"e\": {}\n}")
        #expect(lines(#"[{"a":1.50},{"a":12345678901234567890}]"#) == "[\n  {\n    \"a\": 1.50\n  },\n  {\n    \"a\": 12345678901234567890\n  }\n]", "numbers stay as they are")
        #expect(lines("[\"\(String(repeating: "a", count: 50))\",\"\(String(repeating: "b", count: 50))\"]")?.split(separator: "\n").count == 4 && lines("{\"a\":") == nil && lines("{a}") == nil && lines("") == nil && lines(#""x\"y""#) == #""x\"y""#)
        #expect(jsonLines(#"{"a":"b","c":1,"d":null}"#)!.filter { $0.tone != .faint }.map { "\($0.tone) \($0.text)" } == ["key \"a\"", "text \"b\"", "key \"c\"", "number 1", "key \"d\"", "number null"])
    }
    @Test func readsLists() {
        #expect(listItems("{a,\"b, c\",NULL,\"NULL\",\"x\\\"y\"}") == ["a", "b, c", nil, "NULL", "x\"y"] && listItems("{}") == [] && listItems("{{1,2},{3,4}}") == ["{1,2}", "{3,4}"] && listItems("x") == nil && listItems("[0:1]={a,b}") == ["a", "b"])
    }
    @Test func copiesRows() {
        let columns = [("id", "bigint"), ("name", "text"), ("data", "jsonb"), ("ok", "boolean"), ("tags", "text[]"), ("n", "integer[]"), ("x", "numeric")].map { Column(number: 1, name: $0.0, type: $0.1) }
        let rows: [[String?]] = [["7", "a \"b\", c", #"{"k": 1}"#, "t", "{a,\"b c\"}", "{1,NULL}", "NaN"], [nil, "", nil, "f", nil, "{}", "1.50"]]
        #expect(asCSV(columns.map(\.name), rows) == "id,name,data,ok,tags,n,x\n7,\"a \"\"b\"\", c\",\"{\"\"k\"\": 1}\",t,\"{a,\"\"b c\"\"}\",\"{1,NULL}\",NaN\n,\"\",,f,,{},1.50\n")
        #expect(asTable(nil, [["a\tb", "c", nil], ["d\ne", "\"", "x"]]) == "\"a\tb\"\tc\t\n\"d\ne\"\t\"\"\"\"\tx" && asTable(["p", "q"], [["1", "2"]]) == "p\tq\n1\t2")
        #expect(asJSON(columns, rows) == "[\n  {\"id\": 7, \"name\": \"a \\\"b\\\", c\", \"data\": {\"k\": 1}, \"ok\": true, \"tags\": [\"a\", \"b c\"], \"n\": [1, null], \"x\": \"NaN\"},\n  {\"id\": null, \"name\": \"\", \"data\": null, \"ok\": false, \"tags\": null, \"n\": [], \"x\": 1.50}\n]")
        #expect(asJSON(columns, [rows[1]]).hasPrefix("{\n  \"id\": null,\n  \"name\": \"\",") && asJSON([columns[1]], [["a\n\u{1}\\"]]) == "{\n  \"name\": \"a\\n\\u0001\\\\\"\n}", "a single row is easier to read in lines")
    }
    @Test func saysAmounts() {
        #expect([0, 7, 999, 1204, 88_400, 999_960, 1_240_000, 12_000_000, 3_100_000_000].map(shortCount) == ["0", "7", "999", "1.2k", "88k", "1m", "1.2m", "12m", "3.1b"])
        #expect([0, 8192, 1_048_576, 13_000_000_000].map(shortSize) == ["0 KB", "8 KB", "1 MB", "12 GB"] && longCount(1_204_311) == "1,204,311")
    }
    @Test func knowsWhenSomethingWas() throws {
        let d = try #require(moment("2026-12-17 09:41:02.5+05:30")); #expect(d == moment("2026-12-17 04:11:02.5+00") && d.timeIntervalSince1970 == 1_797_480_662.5)
        #expect(moment("2026-12-17 09:41:02") == nil && moment("infinity") == nil && moment("2026-12-17 09:41:02-08")! > d, "without a zone, nobody can tell")
        let india = TimeZone(identifier: "Asia/Kolkata")!; #expect(momentWords("2026-12-17 04:11:02+00", now: d.addingTimeInterval(7200), zone: india) == "2h ago, 09:41 here" && momentWords("2026-12-16 20:11:02+00", now: d, zone: india) == "8h ago, 01:41 here" && momentWords("2026-10-01 04:00:00+00", now: d, zone: india) == "11w ago, 1 Oct 09:30 here" && momentWords("2027-12-20 04:11:02+00", now: d, zone: india) == "in 1y, 20 Dec 2027 09:41 here", "\(String(describing: momentWords("2026-10-01 04:00:00+00", now: d, zone: india))) \(String(describing: momentWords("2027-12-20 04:11:02+00", now: d, zone: india)))")
    }
}

@Suite struct TagTests {
    @Test func meaningDecidesTheColour() {
        for w in ["active", "SUCCESS", "Completed", "paid", "is_verified"] { #expect(tagTone(w, among: []) == .good, "\(w)") }
        for w in ["failed", "ERROR", "rejected", "cancelled", "non_compliant", "not verified", "inactive_failed", "CRITICAL"] { #expect(tagTone(w, among: []) == .bad, "\(w)") }
        for w in ["inactive", "archived", "disabled", "draft", "unknown", ""] { #expect(tagTone(w, among: []) == .quiet, "\(w)") }
    }
    @Test func theRestIsToldApart() {
        let plans = ["free", "pro", "active", "team", "enterprise"]
        #expect(plans.map { tagTone($0, among: plans) } == [.hue(0), .hue(1), .good, .hue(2), .hue(3)], "each its own, and always the same one"); #expect(tagTone("new", among: plans) == tagTone("new", among: plans))
        if case .hue(let n) = tagTone("new", among: plans) { #expect((0..<tagHues).contains(n)) } else { Issue.record("no colour") }
        let many = (0..<20).map { "v\($0)" }; #expect(many.allSatisfy { if case .hue(let n) = tagTone($0, among: many) { (0..<tagHues).contains(n) } else { false } })
    }
    @Test func onlyWhatIsShortAndFewIsATag() {
        #expect(isTag(Column(number: 1, name: "s", type: "text", values: ["a", "b"])) && isTag(Column(number: 1, name: "m", type: "mood", kind: .choice)) && !isTag(Column(number: 1, name: "s", type: "text")) && !isTag(Column(number: 1, name: "n", type: "integer", values: ["1", "2"])) && !isTag(Column(number: 1, name: "s", type: "text", values: [String(repeating: "x", count: 40), "b"])))
    }
}
