import Foundation
import Testing
@testable import LingerCore

/// Before a phone can reach Linger, the tailnet needs MagicDNS and HTTPS certificates. Tailscale's own status says whether it has them.
struct TailnetTests {
    func status(_ json: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any] }

    @Test func aTailnetWithBothIsReady() {
        #expect(TailnetGap.find(inStatus: status(#"{"BackendState":"Running","CurrentTailnet":{"MagicDNSEnabled":true},"CertDomains":["linger.tail1234.ts.net"]}"#)) == nil)
    }

    @Test func withoutMagicDNSThePhoneCantFindTheMacByName() {
        #expect(TailnetGap.find(inStatus: status(#"{"CurrentTailnet":{"MagicDNSEnabled":false},"CertDomains":null}"#)) == .magicDNS)
    }

    @Test func withoutHTTPSThereIsNoSecureAddress() {
        #expect(TailnetGap.find(inStatus: status(#"{"CurrentTailnet":{"MagicDNSEnabled":true},"CertDomains":null}"#)) == .https)
        #expect(TailnetGap.find(inStatus: status(#"{"CurrentTailnet":{"MagicDNSEnabled":true},"CertDomains":[]}"#)) == .https)
        #expect(TailnetGap.find(inStatus: status(#"{"CurrentTailnet":{"MagicDNSEnabled":true}}"#)) == .https)
    }

    @Test func aTailscaleThatDoesntSayItsTailnetIsJudgedByTheCertificateAlone() {
        #expect(TailnetGap.find(inStatus: status(#"{"CertDomains":["linger.tail1234.ts.net"]}"#)) == nil)
    }

    @Test func theWordsSayWhereToTurnItOn() {
        #expect(TailnetGap.magicDNS.words.contains("turn on MagicDNS"))
        #expect(TailnetGap.https.words.contains("turn on HTTPS Certificates"))
        for gap in [TailnetGap.magicDNS, .https] { #expect(gap.words.contains("under DNS")) }
        #expect(TailnetGap.page.absoluteString == "https://login.tailscale.com/admin/dns")
    }
}
