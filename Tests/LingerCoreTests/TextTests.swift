import Testing
@testable import LingerCore

@Suite struct TextTests {
    @Test func programTextIsMadeSafeToShow() {
        #expect(plain("  Editing\tauth.ts\n ") == "Editing auth.ts")
        #expect(plain("a\u{1b}[31mred\u{1b}[0m b") == "ared b")
        #expect(plain("x\u{1b}]0;evil title\u{7}y") == "xy")
        #expect(plain("pay\u{202e}gnp.exe\u{202c}\u{200b}\u{feff}") == "paygnp.exe")
        #expect(plain("bell\u{7}\u{0}\u{9b}") == "bell")
        #expect(plain("naïve 日本語 🙂") == "naïve 日本語 🙂")
        #expect(plain("\n \u{200e}") == "")
    }

    @Test func longTextIsCutAtTheEnd() {
        #expect(plain("abcdefghij", limit: 5) == "abcd…")
        #expect(plain("abcde", limit: 5) == "abcde")
    }

    @Test func timesAreShort() {
        #expect([0, 59, 60, 3599, 3600, 86399, 86400, 86400 * 9].map { shortTime(Double($0)) } == ["now", "now", "1m", "59m", "1h", "23h", "1d", "9d"])
    }

    @Test func homeIsWrittenShort() {
        #expect(shortPath("/Users/me/Code/shop", home: "/Users/me") == "~/Code/shop")
        #expect(shortPath("/Users/me", home: "/Users/me") == "~")
        #expect(shortPath("/Users/me2/x", home: "/Users/me") == "/Users/me2/x")
        #expect(shorterPaths("~/Code/shop/server") == ["~/Code/shop/server", "…/Code/shop/server", "…/shop/server", "…/server"] && shorterPaths("/srv/app") == ["/srv/app", "…/app"] && shorterPaths("~") == ["~"] && shorterPaths("/") == ["/"])
    }
}
