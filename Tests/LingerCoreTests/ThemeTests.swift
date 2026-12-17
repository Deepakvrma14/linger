import Testing
@testable import LingerCore

@Suite struct ThemeTests {
    @Test func contrastFollowsTheUsualFormula() {
        #expect(abs(RGB(0x000000).contrast(with: RGB(0xFFFFFF)) - 21) < 0.01)
        #expect(abs(RGB(0x777777).contrast(with: RGB(0xFFFFFF)) - 4.48) < 0.01)
        #expect(RGB(0x123456).hex == "#123456")
    }

    @Test(arguments: Theme.all) func isReadableForHours(_ t: Theme) {
        for background in [t.terminal, t.sidebar, t.raised] {
            #expect(t.text.contrast(with: background) >= 7, "\(t.name) text")
            #expect(t.text.contrast(with: background) <= 13.5, "\(t.name): pure black and white tires the eyes")
            #expect(t.muted.contrast(with: background) >= 4.5, "\(t.name) muted")
            for mark in [t.attention, t.working, t.done, t.error] { #expect(mark.contrast(with: background) >= 3, "\(t.name) mark \(mark.hex)") }
        }
        #expect(t.onAttention.contrast(with: t.attentionFill) >= 7, "\(t.name) top line")
        #expect(t.text.contrast(with: t.selection) >= 4.5, "\(t.name) selected text")
    }

    @Test(arguments: Theme.all) func terminalColoursAreEvenAndReadable(_ t: Theme) {
        #expect(t.ansi.count == 16)
        for i in 1..<16 where i != 8 { #expect(t.ansi[i].contrast(with: t.terminal) >= 4.5, "\(t.name) colour \(i) \(t.ansi[i].hex)") }
        #expect(t.ansi[8].contrast(with: t.terminal) >= 3.2, "\(t.name) dim grey")
        // None of the six hues shouts: they are equally far from the background.
        let levels = (1...6).map { t.ansi[$0].contrast(with: t.terminal) }
        #expect(levels.max()! - levels.min()! < 0.6, "\(t.name) \(levels)")
        #expect(Set(t.ansi.map(\.hex)).count >= 15, "\(t.name): the colours differ")
    }

    @Test func thereAreDarkAndLightOnesWithTheirOwnNames() {
        #expect(Theme.all.first?.id == "dusk" && Set(Theme.all.map(\.id)).count == Theme.all.count)
        #expect(Theme.all.contains { $0.isDark } && Theme.all.contains { !$0.isDark })
        #expect(Theme.named("gone").id == "dusk")
    }

    @Test func wordsForANeedAreTheOnlyAmber() {
        // Yellow has to exist in the terminal, but no other part of the window may look like the amber that means "needs you".
        for t in Theme.all { for other in [t.working, t.done, t.error, t.cursor, t.selection, t.muted, t.text] { #expect(other.distance(to: t.attention) > 0.08, "\(t.name) \(other.hex)") } }
    }
}
