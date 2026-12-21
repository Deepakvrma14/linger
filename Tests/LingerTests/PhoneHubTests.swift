import CryptoKit
import Foundation
import LingerCore
@testable import SwiftTerm
import Testing
@testable import Linger

/// The phone and the Mac together: a stand-in phone talks to the real server, as the app on the iPhone does.
extension Windows {
@MainActor @Suite(.serialized) struct PhoneHubTests {
    private func phoneRig(_ body: (Rig, PhoneHub, UInt16) async -> Void) async {
        PhoneHub.port = 0; PhoneHub.usesTailscale = false; PhoneHub.files = TestHome.resources.appendingPathComponent("phone"); PhoneHub.name = TestPhone.host
        let r = Rig(change: { $0.usesPhone = true }); #expect(await r.ready(r.here), "\(r.screen(r.here))")
        guard let hub = r.model.phone else { Issue.record("no phone hub"); r.end(); return }
        #expect(await r.wait { hub.port != nil })
        await body(r, hub, hub.port ?? 0)
        hub.stop(.quit); r.end()
    }

    /// Pairs with the code on the Mac, and goes without Face ID.
    private func paired(_ hub: PhoneHub, _ port: UInt16) async -> (phone: TestPhone, id: String, key: String, token: String)? {
        hub.newCode()
        guard let code = hub.code?.digits else { return nil }
        let phone = TestPhone(port: port)
        phone.send(["t": "pair", "code": code, "name": "Test iPhone"])
        guard let w = await phone.next("welcome"), let id = w["phone"] as? String, let key = w["key"] as? String else { return nil }
        phone.send(["t": "noPasskey"])
        guard let u = await phone.next("unlocked"), let token = u["token"] as? String else { return nil }
        return (phone, id, key, token)
    }

    private nonisolated static func items(_ state: [String: Any]?) -> [[String: Any]] { state?["items"] as? [[String: Any]] ?? [] }
    private func items(_ state: [String: Any]?) -> [[String: Any]] { Self.items(state) }

    @Test func aPhoneWithTheRightCodeSeesTheListAndFollowsIt() async {
        await phoneRig { r, hub, port in
            guard let p = await paired(hub, port) else { Issue.record("not paired"); return }
            let first = await p.phone.next("state")
            #expect(items(first).map { $0["id"] as? String } == r.model.workspace.inOrder.map(\.id))
            #expect(items(first).first?["group"] as? String == "This Mac")
            #expect(hub.phones.count == 1 && hub.isConnected(p.id) && hub.phones.first?.name == "Test iPhone")
            r.model.rename(r.here, to: "api")
            let renamed = await p.phone.next("state") { Self.items($0).first?["name"] as? String == "api" }
            #expect(renamed != nil, "a change on the Mac reaches the phone")
            p.phone.end()
        }
    }

    @Test func wrongCodesLetNobodyIn() async {
        await phoneRig { r, hub, port in
            hub.newCode()
            let right = hub.code?.digits ?? "", wrong = right == "000000" ? "111111" : "000000"
            let stranger = TestPhone(port: port)
            stranger.send(["t": "open"]); await r.pause(0.3)
            #expect(r.model.workspace.terminals.count == 1, "nothing before getting in")
            #expect(await r.wait { stranger.closed }, "someone who hasn't said which phone they are has nothing else to say")
            let phone = TestPhone(port: port)
            for _ in 0..<5 { phone.send(["t": "pair", "code": wrong, "name": "x"]); let no = await phone.next("refused"); #expect(no != nil) }
            phone.send(["t": "pair", "code": right, "name": "x"])
            let used = await phone.next("refused")
            #expect(used != nil && phone.all("welcome").isEmpty && hub.phones.isEmpty, "five wrong tries use the code up")
            phone.end()
            // A code used up like that doesn't come back by itself. Only one nobody used is renewed when it gets old.
            let spent = hub.code?.made
            hub.renewCode(now: Date().addingTimeInterval(PairingCode.lifetime + 1))
            #expect(hub.code?.made == spent && hub.code?.isGood(now: Date()) == false, "waits for New Code")
            hub.newCode()
            let fresh = hub.code?.made
            hub.renewCode(now: Date().addingTimeInterval(60))
            #expect(hub.code?.made == fresh)
            hub.renewCode(now: Date().addingTimeInterval(PairingCode.lifetime + 1))
            #expect(hub.code?.made != fresh, "an unused code is renewed")
        }
    }

    @Test func onlyThePhoneAppMayConnect() async {
        await phoneRig { _, _, port in
            let elsewhere = TestPhone(port: port, host: "linger.test.ts.net", origin: "https://evil.example")
            let rebound = TestPhone(port: port, host: "evil.example", origin: "https://evil.example")
            _ = await elsewhere.next("never", seconds: 0.5)
            #expect(elsewhere.status == 403 && rebound.status == 403)
            let (status, _) = await TestPhone.get("/", port: port, host: "evil.example")
            #expect(status == 403)
            let (missing, _) = await TestPhone.get("/../Info.plist", port: port)
            #expect(missing == 404)
            let (ok, page) = await TestPhone.get("/manifest.webmanifest", port: port)
            #expect(ok == 200 && page.contains("standalone"), "\(ok) \(page.prefix(200))")
        }
    }

    @Test func aPairedPhoneComesBackWithItsKeyAndIsGoneOnceRemoved() async {
        await phoneRig { r, hub, port in
            guard let p = await paired(hub, port) else { Issue.record("not paired"); return }
            p.phone.end(); await r.pause(0.2)
            let again = TestPhone(port: port)
            again.send(["t": "hello", "phone": p.id, "key": p.key, "unlock": p.token])
            let inAgain = await again.next("unlocked"), state = await again.next("state")
            #expect(inAgain != nil && state != nil)
            let stranger = TestPhone(port: port)
            stranger.send(["t": "hello", "phone": p.id, "key": "not-the-key"])
            let refused = await stranger.next("bye") { $0["why"] as? String == "removed" }
            #expect(refused != nil)
            hub.remove(p.id)
            let told = await again.next("bye")
            #expect(told != nil)
            let late = TestPhone(port: port)
            late.send(["t": "hello", "phone": p.id, "key": p.key])
            let gone = await late.next("bye")
            #expect(gone != nil && hub.phones.isEmpty)
        }
    }

    @Test func faceIDLetsThePhoneInAndNothingElseDoes() async {
        await phoneRig { r, hub, port in
            hub.newCode()
            let phone = TestPhone(port: port), key = P256.Signing.PrivateKey(), origin = "https://" + TestPhone.host
            phone.send(["t": "pair", "code": hub.code?.digits ?? "", "name": "x"])
            guard let w = await phone.next("welcome"), let id = w["phone"] as? String, let secret = w["key"] as? String, let challenge = w["challenge"] as? String else { Issue.record("no welcome"); return }
            func authenticator() -> Data { Data(SHA256.hash(data: Data(TestPhone.host.utf8))) + [5, 0, 0, 0, 0] }
            func client(_ type: String, _ c: String) -> Data { Data(#"{"type":"\#(type)","challenge":"\#(c)","origin":"\#(origin)"}"#.utf8) }
            phone.send(["t": "passkey", "credential": "cred", "publicKey": key.publicKey.derRepresentation.base64URL, "authenticator": authenticator().base64URL, "client": client("webauthn.create", challenge).base64URL])
            let made = await phone.next("unlocked")
            #expect(made != nil && hub.hasFaceID(id))
            phone.end()
            let later = TestPhone(port: port)
            later.send(["t": "hello", "phone": id, "key": secret])
            guard let locked = await later.next("locked"), let fresh = locked["challenge"] as? String else { Issue.record("not locked"); return }
            #expect(locked["credential"] as? String == "cred")
            later.send(["t": "open"]); await r.pause(0.3)
            #expect(r.model.workspace.terminals.count == 1, "nothing before Face ID")
            let a = authenticator(), c = client("webauthn.get", fresh), other = P256.Signing.PrivateKey()
            later.send(["t": "unlock", "credential": "cred", "authenticator": a.base64URL, "client": c.base64URL, "signature": (try? other.signature(for: a + Data(SHA256.hash(data: c))).derRepresentation.base64URL) ?? ""])
            let wrong = await later.next("refused")
            #expect(wrong != nil)
            later.send(["t": "unlock", "credential": "cred", "authenticator": a.base64URL, "client": c.base64URL, "signature": (try? key.signature(for: a + Data(SHA256.hash(data: c))).derRepresentation.base64URL) ?? ""])
            let opened = await later.next("unlocked")
            #expect(opened != nil)

            // Away from the app for long enough, even with the connection still open: Face ID again.
            let lasts = PhoneHub.unlockLasts; PhoneHub.unlockLasts = 0.3; defer { PhoneHub.unlockLasts = lasts }
            later.send(["t": "shown", "is": false]); await r.pause(0.5)
            later.send(["t": "shown", "is": true])
            guard let again = await later.next("locked"), let third = again["challenge"] as? String else { Issue.record("not locked again"); return }
            later.send(["t": "open"]); await r.pause(0.3)
            #expect(r.model.workspace.terminals.count == 1, "nothing while locked again")
            let c3 = client("webauthn.get", third)
            later.send(["t": "unlock", "credential": "cred", "authenticator": a.base64URL, "client": c3.base64URL, "signature": (try? key.signature(for: a + Data(SHA256.hash(data: c3))).derRepresentation.base64URL) ?? ""])
            guard let u3 = await later.next("unlocked"), let token = u3["token"] as? String else { Issue.record("not in again"); return }
            // Back soon enough: nothing is asked.
            later.send(["t": "shown", "is": false]); later.send(["t": "shown", "is": true]); await r.pause(0.2)
            later.send(["t": "open"])
            #expect(await later.next("opened") != nil)
            // Out of sight too long, while still connected: another connection with what the app kept is asked for Face ID.
            later.send(["t": "shown", "is": false]); await r.pause(0.5)
            let second = TestPhone(port: port)
            second.send(["t": "hello", "phone": id, "key": secret, "unlock": token])
            #expect(await second.next("locked") != nil, "a connection that is out of sight doesn't vouch for another")
            second.end()
            // And when that connection goes a moment before the app comes back, it is the time it went out of sight that counts.
            later.end(); await r.pause(0.1)
            let afterwards = TestPhone(port: port)
            afterwards.send(["t": "hello", "phone": id, "key": secret, "unlock": token])
            #expect(await afterwards.next("locked") != nil, "Face ID again")
            afterwards.end()
        }
    }

    @Test func thePhoneShowsATerminalAtItsOwnSizeAndTypesIntoIt() async {
        await phoneRig { r, hub, port in
            guard let p = await paired(hub, port) else { Issue.record("not paired"); return }
            let id = r.here
            p.phone.send(["t": "watch", "id": id, "cols": 50, "rows": 16])
            guard let w = await p.phone.next("watching"), let n = w["number"] as? Int else { Issue.record("not watching"); return }
            #expect(w["cols"] as? Int == 50 && w["rows"] as? Int == 16 && w["isPhoneSize"] as? Bool == true)
            #expect(r.model.onPhone == [id])
            p.phone.send(["t": "keys", "text": "stty size; echo from-the-$((6*7))-phone\r"])
            #expect(await r.wait { r.screen(id).contains("from-the-42-phone") }, "\(r.screen(id))")
            #expect(r.screen(id).contains("16 50"), "the program sees the phone's size: \(r.screen(id))")
            let drawn = await r.wait { Self.text(of: p.phone.screen(UInt32(n)), 50, 16).contains("from-the-42-phone") }
            #expect(drawn, "\(Self.text(of: p.phone.screen(UInt32(n)), 50, 16))")
            // Typing on the Mac takes the size back, and the phone gets a copy at the Mac's size.
            r.main.focusTerminal(); r.key("\u{F702}", 123, [.function, .numericPad])
            let back = await p.phone.next("watching")
            #expect(back?["isPhoneSize"] as? Bool == false && (back?["cols"] as? Int ?? 0) > 50, "\(String(describing: back))")
            #expect(r.controller(id).view.pinnedSize == nil)
            // Typing on the phone takes it to the phone again.
            p.phone.send(["t": "keys", "text": "\r"])
            let mine = await p.phone.next("watching") { $0["isPhoneSize"] as? Bool == true }
            #expect(mine != nil)
            p.phone.send(["t": "unwatch"])
            #expect(await r.wait { r.model.onPhone.isEmpty && r.controller(id).view.pinnedSize == nil })
            // Leaving without a word gives the size back as well. (Someone typed on the Mac a moment ago, so only Fit takes it.)
            p.phone.send(["t": "watch", "id": id, "cols": 40, "rows": 12])
            let looks = await p.phone.next("watching")
            #expect(looks?["isPhoneSize"] as? Bool == false && r.controller(id).view.pinnedSize == nil, "only looking")
            p.phone.send(["t": "fit"])
            #expect(await r.wait { r.controller(id).view.pinnedSize != nil })
            p.phone.end()
            #expect(await r.wait { r.controller(id).view.pinnedSize == nil && r.model.onPhone.isEmpty })
        }
    }

    @Test func thePhoneOpensAndClosesTerminalsAndAsksFirstWhenSomethingRuns() async {
        await phoneRig { r, hub, port in
            guard let p = await paired(hub, port) else { Issue.record("not paired"); return }
            let start = r.here
            p.phone.send(["t": "open"])
            guard let o = await p.phone.next("opened"), let new = o["id"] as? String else { Issue.record("not opened"); return }
            #expect(r.model.record(new) != nil && r.here == start, "the Mac stays where it was")
            let said = p.phone.everything()
            let known = said.firstIndex { $0["t"] as? String == "state" && Self.items($0).contains { $0["id"] as? String == new } }, opened = said.firstIndex { $0["t"] as? String == "opened" }
            #expect(known != nil && opened != nil && known! < opened!, "the list has the new terminal before the phone is told to show it")
            #expect(await r.ready(new))
            r.type("sleep 30\r", in: new)
            #expect(await r.wait { r.record(new).activity == .running })
            p.phone.send(["t": "close", "id": new])
            let asks = await p.phone.next("closeAsks") { $0["id"] as? String == new }
            #expect(asks != nil && r.model.record(new) != nil, "asked first")
            p.phone.send(["t": "close", "id": new, "force": true])
            #expect(await r.wait { r.model.record(new) == nil })
            p.phone.send(["t": "open", "machine": "-oProxyCommand=touch pwned"])
            let refused = await p.phone.next("refused")
            #expect(refused != nil && r.model.workspace.terminals.count == 1)
        }
    }

    @Test func thePhoneAnswersWhatAChatAsks() async {
        await phoneRig { r, hub, port in
            guard let p = await paired(hub, port) else { Issue.record("not paired"); return }
            await r.chat("a", in: r.here, #"[{"do":"ask","cmd":"npm test"},{"do":"work","s":9}]"#)
            #expect(await r.asks(r.here))
            @Sendable func question(_ s: [String: Any]) -> [String: Any]? { Self.items(s).first?["question"] as? [String: Any] }
            guard let s = await p.phone.next("state", where: { question($0)?["answers"] as? [String] == ["Yes", "No"] }), let text = question(s)?["text"] as? String else { Issue.record("no question"); return }
            p.phone.send(["t": "answer", "id": r.here, "question": "Something else?", "choice": 0])
            let changed = await p.phone.next("refused")
            #expect(changed != nil && !r.log("a").contains("ANSWERED"))
            p.phone.send(["t": "answer", "id": r.here, "question": text, "choice": 0])
            #expect(await r.wait { r.log("a").contains("ANSWERED") }, "\(r.log("a"))")
        }
    }

    @Test func turnedOffPhonesStayPairedAndNothingFromBeforeLasts() async {
        await phoneRig { r, hub, port in
            guard let p = await paired(hub, port) else { Issue.record("not paired"); return }
            let half = HalfOpen(port: port)
            await r.pause(0.2)
            hub.turn(on: false)
            let bye = await p.phone.next("bye")
            #expect(bye?["why"] as? String == "off", "\(String(describing: bye))")
            #expect(hub.phones.count == 1 && hub.port == nil, "still paired, and nobody listens")
            #expect(await r.wait { half.closed }, "a connection from before doesn't outlast the server")
            hub.turn(on: true)
            #expect(await r.wait { hub.port != nil })
            let again = TestPhone(port: hub.port ?? 0)
            again.send(["t": "hello", "phone": p.id, "key": p.key, "unlock": p.token])
            #expect(await again.next("unlocked") != nil, "back in, as before")
            // Someone who only holds a connection open is shown the door.
            let quietest = PhoneServer.quietest; PhoneServer.quietest = 0.3; defer { PhoneServer.quietest = quietest }
            let idle = HalfOpen(port: hub.port ?? 0)
            #expect(await r.wait(8) { idle.closed })
            again.end()
        }
    }

    @Test func aPhoneThatOnlyLooksLeavesTheMacItsSizeAndFollowsIt() async {
        await phoneRig { r, hub, port in
            guard let p = await paired(hub, port) else { Issue.record("not paired"); return }
            let id = r.here, c = r.controller(id)
            // Someone is typing on the Mac.
            c.usedOnMac = Date()
            p.phone.send(["t": "watch", "id": id, "cols": 50, "rows": 16])
            guard let w = await p.phone.next("watching"), let cols = w["cols"] as? Int else { Issue.record("not watching"); return }
            #expect(w["isPhoneSize"] as? Bool == false && c.view.pinnedSize == nil && cols > 50, "the Mac keeps its size: \(w)")
            // The window gets narrower on the Mac: the phone gets a copy at the new size.
            r.window.setContentSize(NSSize(width: 800, height: 740))
            let narrower = await p.phone.next("watching")
            #expect((narrower?["cols"] as? Int ?? cols) < cols, "\(String(describing: narrower))")
            // Typing on the phone still takes the size.
            p.phone.send(["t": "keys", "text": "\r"])
            #expect(await p.phone.next("watching") { $0["isPhoneSize"] as? Bool == true } != nil)
        }
    }

    @Test func aFingerOnThePhoneScrollsAProgramAsTheWheelWouldAndLeavesTheSize() async {
        await phoneRig { r, hub, port in
            guard let p = await paired(hub, port) else { Issue.record("not paired"); return }
            let id = r.here, c = r.controller(id)
            // Someone is typing on the Mac, so the phone only looks.
            c.usedOnMac = Date()
            p.phone.send(["t": "watch", "id": id, "cols": 50, "rows": 16])
            guard await p.phone.next("watching") != nil else { Issue.record("not watching"); return }
            // A program that asks for the mouse gets the wheel, at the cell under the finger.
            r.type("stty raw -echo; printf '\\033[?1000h\\033[?1006h'; h=$(dd bs=1 count=20 2>/dev/null | xxd -p); stty sane; printf '\\033[?1000l\\033[?1006l'; echo \"mouse-$h\"\r", in: id)
            #expect(await r.wait { c.view.withTerminal { $0.mouseMode != .off } }, "\(r.screen(id))")
            p.phone.send(["t": "scroll", "lines": 2, "column": 4, "row": 3])
            #expect(await r.wait { r.screen(id).contains("mouse-1b5b3c36343b353b344d1b5b3c36343b353b344d") }, "\(r.screen(id))")
            #expect(c.view.pinnedSize == nil, "scrolling isn't typing: the Mac keeps its size")
            // A full-screen program without the mouse gets cursor keys, as Alternate Scroll Mode asks.
            #expect(await r.ready(id))
            r.type("stty raw -echo; printf '\\033[?1049h\\033[?1l'; h=$(dd bs=1 count=6 2>/dev/null | xxd -p); stty sane; printf '\\033[?1049l'; echo \"keys-$h\"\r", in: id)
            #expect(await r.wait { c.view.withTerminal { $0.isDisplayBufferAlternate } }, "\(r.screen(id))")
            p.phone.send(["t": "scroll", "lines": -2, "column": 0, "row": 0])
            #expect(await r.wait { r.screen(id).contains("keys-1b5b421b5b42") }, "\(r.screen(id))")
            #expect(c.view.pinnedSize == nil)
        }
    }

    static func text(of bytes: [UInt8], _ cols: Int, _ rows: Int) -> String {
        let t = Terminal(delegate: Silent(), options: TerminalOptions(cols: cols, rows: rows, scrollback: 1000))
        t.feed(byteArray: bytes)
        var lines: [String] = []
        for row in 0..<rows {
            var line = ""
            for col in 0..<cols { let c: Character = t.getCharData(col: col, row: row)?.getCharacter() ?? " "; line.append(c == "\u{0}" ? " " : c) }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
    private final class Silent: TerminalDelegate { func send(source: Terminal, data: ArraySlice<UInt8>) {} }
}
}
