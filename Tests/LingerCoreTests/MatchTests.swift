import Foundation
import Testing
@testable import LingerCore

@Suite struct MatchTests {
    private func order(_ query: String, _ titles: String...) -> [String] {
        ranked(titles, by: query) { [$0] }
    }

    @Test func longTextsNeedTheWordItself() {
        let long = "here is everything about the login page, the footer and how it loads"
        #expect(ranked([long, "Health check"], by: "health") { [$0] } == ["Health check"] && ranked([long], by: "footer") { [$0] } == [long])
    }
    @Test func theBeginningCountsMost() {
        #expect(order("dev", "reports-dev", "devops", "dev", "undeveloped") == ["dev", "devops", "reports-dev", "undeveloped"])
    }
    @Test func everyWordMustFit() {
        #expect(order("shop login", "Fix login in shop", "shop", "login") == ["Fix login in shop"])
        #expect(ranked([1], by: "login shop") { _ in ["Fix login", "~/Code/shop"] } == [1], "details count too")
    }
    @Test func accentsAndCaseDoNotMatter() { #expect(order("CAFE", "Café") == ["Café"]) }
    @Test func lettersInOrderAreEnough() { #expect(order("wrhdev", "warehouse-dev", "ware") == ["warehouse-dev"]) }
    @Test func oneSlipIsForgiven() {
        #expect(order("warehosue", "warehouse-dev") == ["warehouse-dev"])
        #expect(order("reprts", "reports-dev") == ["reports-dev"])
        #expect(order("warehosue-dev", "warehouse-dev", "warehouse-prod") == ["warehouse-dev"], "also in a name of several words")
        #expect(order("backnd-go", "shop-backend-go") == ["shop-backend-go"], "and in the middle of one")
        #expect(order("xyz", "warehouse-dev").isEmpty)
    }
    @Test func equalOnesKeepTheirOrder() { #expect(order("e", "eb", "ea") == ["eb", "ea"] && order("", "b", "a") == ["b", "a"]) }
}

@Suite struct SlipTests {
    @Test func distances() {
        #expect(slips("resume", "reusme") == 1 && slips("clear", "lcear") == 1 && slips("status", "status") == 0)
        #expect(slips("pull", "push") == 2 && slips("", "abc") == 3 && slips("kitten", "sitting") == 3)
    }
}

@Suite struct QuickTests {
    private func quick() -> Workspace { var w = Workspace(); w.add(TerminalRecord(id: "a", place: .mac)); w.quick = TerminalRecord(id: "qqqqqqqq", place: .mac); return w }
    @Test func itIsKnownButNotListed() {
        var w = quick()
        #expect(w["qqqqqqqq"]?.id == "qqqqqqqq" && w.inOrder.map(\.id) == ["a"])
        w.change("qqqqqqqq") { $0.folder = "/tmp" }
        #expect(w.quick?.folder == "/tmp")
    }
    @Test func keepingItPutsItInTheList() {
        var w = quick(); w.keepQuick()
        #expect(w.quick == nil && w.inOrder.map(\.id) == ["a", "qqqqqqqq"])
    }
    @Test func throwingItAwayLeavesNothing() {
        var w = quick(); w.selected = "a"
        #expect(w.close("qqqqqqqq", at: Date()) == "a" && w.quick == nil && w.closed.isEmpty)
    }
    @Test func itSurvivesSaving() throws {
        let w = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(quick()))
        #expect(w.quick?.id == "qqqqqqqq")
    }
    @Test func oneLeftFromLastTimeIsNotTakenForALostTerminal() {
        var w = quick()
        _ = w.bringTogether(with: [Running(id: "aaaaaaaa", pid: 1), Running(id: "qqqqqqqq", pid: 2)], now: Date())
        #expect(w.terminals.map(\.id).contains("qqqqqqqq") == false)
    }
}
