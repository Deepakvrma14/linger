import Foundation
import Testing
@testable import LingerCore

/// What a phone and the Mac say to each other, once the connection is there.
@Suite struct PhoneProtocolTests {
    @Test func whatAPhoneSaysIsRead() {
        let said: [(String, FromPhone)] = [
            (#"{"t":"pair","code":"123 456","name":"iPhone"}"#, .pair(code: "123 456", name: "iPhone")),
            (#"{"t":"hello","phone":"p1","key":"k1"}"#, .hello(phone: "p1", key: "k1", unlock: nil)),
            (#"{"t":"hello","phone":"p1","key":"k1","unlock":"u1"}"#, .hello(phone: "p1", key: "k1", unlock: "u1")),
            (#"{"t":"watch","id":"a","cols":44,"rows":30}"#, .watch(id: "a", cols: 44, rows: 30)),
            (#"{"t":"size","cols":45,"rows":20}"#, .size(cols: 45, rows: 20)),
            (#"{"t":"unwatch"}"#, .unwatch),
            (#"{"t":"keys","text":"ls -l\r"}"#, .keys("ls -l\r")),
            (#"{"t":"open"}"#, .open(machine: nil)),
            (#"{"t":"open","machine":"warehouse-dev"}"#, .open(machine: "warehouse-dev")),
            (#"{"t":"close","id":"a"}"#, .close(id: "a", force: false)),
            (#"{"t":"close","id":"a","force":true}"#, .close(id: "a", force: true)),
            (#"{"t":"answer","id":"a","question":"Proceed?","choice":1}"#, .answer(id: "a", question: "Proceed?", choice: 1)),
            (#"{"t":"fit"}"#, .fit),
            (#"{"t":"scroll","lines":3,"column":10,"row":5}"#, .scroll(lines: 3, column: 10, row: 5)),
            (#"{"t":"scroll","lines":-2,"column":0,"row":0}"#, .scroll(lines: -2, column: 0, row: 0)),
            (#"{"t":"scroll","lines":9999,"column":999,"row":-4}"#, .scroll(lines: 200, column: 399, row: 0)),
            (#"{"t":"seen","id":"a"}"#, .seen(id: "a")),
            (#"{"t":"paste","text":"two\nlines"}"#, .paste("two\nlines")),
            (#"{"t":"shown","is":false}"#, .shown(false)),
            (#"{"t":"unlock","credential":"c","authenticator":"YQ","client":"Yw","signature":"cw"}"#, .unlock(credential: "c", authenticator: Data("a".utf8), client: Data("c".utf8), signature: Data("s".utf8))),
            (#"{"t":"passkey","credential":"c","publicKey":"cA","authenticator":"YQ","client":"Yw"}"#, .passkey(credential: "c", publicKey: Data("p".utf8), authenticator: Data("a".utf8), client: Data("c".utf8))),
            (#"{"t":"noPasskey"}"#, .noPasskey),
            (#"{"t":"push","endpoint":"https://web.push.apple.com/x","p256dh":"k","auth":"a"}"#, .push(WebPush.Subscription(endpoint: "https://web.push.apple.com/x", p256dh: "k", auth: "a"))),
        ]
        for (text, expected) in said { #expect(FromPhone.read(text) == expected, "\(text)") }
    }

    @Test func nonsenseFromAPhoneIsRefused() {
        for text in [#"{"t":"fly"}"#, #"{"t":"watch","id":"a"}"#, #"{"t":"watch","id":7,"cols":1,"rows":1}"#, #"{"t":"keys"}"#, #"["keys"]"#, "keys", "",
                     #"{"t":"answer","id":"a","question":"Q","choice":"1"}"#, #"{"t":"close","id":"a","force":"yes"}"#, #"{"t":"open","machine":""}"#,
                     #"{"t":"scroll","lines":0,"column":1,"row":1}"#, #"{"t":"scroll","lines":"3","column":1,"row":1}"#,
                     #"{"t":"scroll","lines":true,"column":1,"row":1}"#, #"{"t":"scroll","lines":3}"#,
                     #"{"t":"shown","is":"no"}"#, #"{"t":"unlock","credential":"c","authenticator":"%%","client":"Yw","signature":"cw"}"#,
                     #"{"t":"push","endpoint":"http://web.push.apple.com/x","p256dh":"k","auth":"a"}"#, #"{"t":"push","endpoint":"https://127.0.0.1/x","p256dh":"k","auth":"a"}"#] {
            #expect(FromPhone.read(text) == nil, "\(text)")
        }
        let tooMuch = String(repeating: "x", count: FromPhone.mostKeys + 1)
        #expect(FromPhone.read(#"{"t":"keys","text":"\#(tooMuch)"}"#) == nil, "more than anyone pastes")
    }

    @Test func aPhoneSizeStaysWithinReason() {
        #expect(FromPhone.read(#"{"t":"watch","id":"a","cols":2,"rows":1000}"#) == .watch(id: "a", cols: 20, rows: 200))
        #expect(FromPhone.read(#"{"t":"size","cols":-5,"rows":0}"#) == .size(cols: 20, rows: 5))
        #expect(FromPhone.read(#"{"t":"size","cols":44.7,"rows":30.2}"#) == .size(cols: 44, rows: 30))
    }

    @Test func whatTheMacSaysIsPlainJSON() throws {
        func object(_ m: ToPhone) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: Data(m.text.utf8)) as? [String: Any]) }
        let item = PhoneState.Item(id: "a", name: "api", sentence: "asks: Proceed?", mark: .waiting, group: "This Mac", isCareful: false, isUnseen: true,
                                   question: PhoneState.Question(text: "Proceed?", detail: "npm test", answers: ["Yes", "No"]))
        let state = PhoneState(items: [item], machines: ["vm"], front: "a", theme: PhoneState.Colors(Theme.named("dusk")), staysAwake: true)
        let s = try object(.state(state))
        #expect(s["t"] as? String == "state")
        let items = try #require(s["items"] as? [[String: Any]])
        #expect(items.first?["mark"] as? String == "waiting" && items.first?["name"] as? String == "api")
        #expect((items.first?["question"] as? [String: Any])?["answers"] as? [String] == ["Yes", "No"])
        #expect(((s["theme"] as? [String: Any])?["ansi"] as? [String])?.count == 16)
        #expect(try object(.watching(id: "a", number: 3, cols: 44, rows: 30, isPhoneSize: true))["number"] as? Int == 3)
        #expect(try object(.closeAsks(id: "a", why: "Something is still running there."))["why"] as? String == "Something is still running there.")
        #expect(try object(.welcome(phone: "p", key: "k", challenge: "c"))["key"] as? String == "k")
        #expect(try object(.locked(challenge: "c", credential: "id"))["credential"] as? String == "id")
        #expect(try object(.unlocked(token: "u", pushKey: "pk"))["pushKey"] as? String == "pk")
        #expect(try object(.opened(id: "n"))["id"] as? String == "n")
        #expect(try object(.refused("That code isn’t right."))["t"] as? String == "refused")
        #expect(try object(.bye(.sleep))["why"] as? String == "sleep")
    }

    @Test func aPieceOfScreenCarriesItsNumber() {
        #expect(PhoneFrame.encode(number: 7, [1, 2, 3]) == [0, 0, 0, 7, 1, 2, 3])
        #expect(PhoneFrame.encode(number: 0x01020304, []) == [1, 2, 3, 4])
    }
}
