import Foundation
import Testing
@testable import LingerCore

@Suite struct SettingsTests {
    @Test func missingOrStrangeValuesFallBack() throws {
        let s = try JSONDecoder().decode(Preferences.self, from: Data(#"{"theme":"moss","fontSize":"big","newThing":1,"machines":{"dev":{"keepsWork":true},"odd":5}}"#.utf8))
        #expect(s.theme == "moss" && s.fontSize == Preferences().fontSize && s.machines == ["dev": MachineSettings(keepsWork: true)])
    }
    @Test func keepsEverythingOverASave() throws {
        var s = Preferences(); s.theme = "day"; s.followsMac = true; s.machines["dev"] = MachineSettings(keepsWork: false); s.sidebarWidth = 300; s.savesOutput = false
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(s)) == s)
    }
    @Test func followsTheMac() {
        var s = Preferences(); #expect(s.theme(macIsDark: false).id == "dusk", "your choice stays unless you ask for it")
        s.followsMac = true; #expect(s.theme(macIsDark: false).id == "day" && s.theme(macIsDark: true).id == "dusk")
        s.theme = "sand"; #expect(s.theme(macIsDark: false).id == "sand" && s.theme(macIsDark: true).id == "dusk", "a light choice is used by day")
        s.theme = "moss"; #expect(s.theme(macIsDark: false).id == "day" && s.theme(macIsDark: true).id == "moss")
    }
    @Test func sizesStayUsable() {
        var s = Preferences(); s.fontSize = 400; #expect(s.usableFontSize == 28); s.fontSize = 1; #expect(s.usableFontSize == 9)
    }
}
