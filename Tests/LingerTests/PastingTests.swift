import AppKit
import ImageIO
import LingerCore
import Testing
@testable import Linger

/// What was copied on this Mac, pasted into a terminal. The clipboard here is one of the tests' own.
extension Windows {
@MainActor @Suite(.serialized) struct PastingTests {
    /// A chat on a machine, with the keyboard in it.
    private func chat(_ body: @MainActor (Rig, String, NSPasteboard) async -> Void) async {
        await machine { r, far, board in
            r.home.write("far/play-pic.json", #"[{"do":"ready"},{"do":"ready"}]"#); r.type("claude pic\r", in: far)
            #expect(await r.wait { r.record(far).isChat && r.record(far).activity == .chatReady }, "\(r.screen(far))")
            await body(r, far, board)
        }
    }
    private func machine(_ body: @MainActor (Rig, String, NSPasteboard) async -> Void) async {
        let r = Rig(), board = EngineView.clipboard; #expect(await r.ready(r.here)); r.helperOnTheMachine(); r.model.openMachine("far"); let far = r.here
        #expect(await r.ready(far), "\(r.screen(far))"); r.main.focusTerminal(); #expect(r.focus == far)
        board.clearContents(); await body(r, far, board); board.clearContents(); r.end()
    }
    private func controlV(_ r: Rig, isRepeat: Bool = false) { r.key("\u{16}", 9, .control, isRepeat: isRepeat) }
    private func log(_ r: Rig) -> String { r.home.read("far/log-pic.txt") ?? "" }
    /// Everything the chat got, in order, as the stand-in wrote it down.
    private func got(_ r: Rig) -> String { log(r).split(separator: "\n").filter { $0.hasPrefix("key '") }.map { $0.dropFirst(5).dropLast() }.joined() }
    private func pasted(_ text: String) -> String { "\\x1b[200~" + text + "\\x1b[201~" }
    private func files(_ r: Rig) -> [URL] { ((try? FileManager.default.contentsOfDirectory(at: r.home.url.appendingPathComponent("far/.linger/files"), includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path } }
    private func path(_ r: Rig, _ file: URL) -> String { escapedPath(r.home.url.path + "/far/.linger/files/" + file.lastPathComponent) }

    private static func drawing(_ wide: Int = 40) -> NSBitmapImageRep {
        let d = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<wide { for y in 0..<30 { d.setColor(NSColor(deviceRed: Double(x) / Double(wide), green: Double(y) / 30, blue: 0.5, alpha: 1), atX: x, y: y) } }
        return d
    }
    private static let png = drawing().representation(using: .png, properties: [:])!

    @Test func controlVBringsAPictureToClaudeOnAMachine() async {
        await chat { r, far, board in
            board.setData(Self.png, forType: .png); controlV(r); controlV(r, isRepeat: true)
            #expect(await r.wait { got(r).hasSuffix("\\x1b[201~") }, "\(log(r)) \(r.model.notices)"); await r.pause(0.5)
            guard files(r).count == 1, let file = files(r).first else { Issue.record("\(files(r))"); return }
            #expect(file.lastPathComponent.hasPrefix("picture-") && file.pathExtension == "png" && (try? Data(contentsOf: file)) == Self.png)
            #expect(got(r) == pasted(path(r, file) + " "), "once, although the key was held down: \(got(r))"); #expect(r.model.notices[far] == nil)
        }
    }

    @Test func controlVBringsFilesAndWordsAsWell() async {
        await chat { r, far, board in
            let file = r.home.url.appendingPathComponent("My notes (1).txt"); r.home.write("My notes (1).txt", "what to do"); board.writeObjects([file as NSURL]); controlV(r)
            #expect(await r.wait { got(r).hasSuffix("\\x1b[201~") }, "\(log(r)) \(r.model.notices)"); #expect(files(r).map(\.lastPathComponent) == ["My-notes-1.txt"] && r.home.read("far/.linger/files/My-notes-1.txt") == "what to do")
            let before = got(r); board.clearContents(); board.setString("fix the second one", forType: .string); controlV(r)
            #expect(await r.wait { got(r) == before + pasted("fix the second one") }, "\(log(r))"); #expect(files(r).count == 1)
        }
    }

    @Test func withNothingToPasteItSaysSo() async {
        await chat { r, far, _ in
            controlV(r); #expect(await r.wait(1) { r.model.notices[far]?.text == "There is nothing to paste. Copy a picture, a file or text on this Mac first." }, "\(r.model.notices)")
            await r.pause(0.2); #expect(got(r) == "", "Claude would ask for a program on the machine: \(got(r))")
        }
    }

    /// vim marks a block with it, and a shell takes the next key as it is.
    @Test func everywhereElseControlVBelongsToTheProgram() async {
        await machine { r, far, board in
            board.setData(Self.png, forType: .png)
            r.home.write("far/key.py", "import os, termios, tty\na = termios.tcgetattr(0); tty.setraw(0); print('WAITS', end='\\r\\n', flush=True); k = os.read(0, 99); termios.tcsetattr(0, termios.TCSANOW, a); print('GOT', k.hex())\n")
            r.type("python3 -I key.py\r", in: far); #expect(await r.wait { r.screen(far).contains("WAITS") }, "\(r.screen(far))")
            controlV(r); #expect(await r.wait { r.screen(far).contains("GOT 16") }, "\(r.screen(far))"); #expect(files(r).isEmpty)
            // Claude on this Mac looks at the clipboard itself.
            let mac = r.model.open(.mac); #expect(await r.ready(mac)); await r.chat("mac", in: mac, #"[{"do":"ready"}]"#); r.main.focusTerminal(); #expect(r.focus == mac)
            controlV(r); #expect(await r.wait { r.log("mac").contains(#"key '\x16'"#) }, "\(r.log("mac"))")
        }
    }

    @Test func commandVBringsAPictureToAnyTerminalOnAMachine() async {
        await machine { r, far, board in
            board.setData(Self.png, forType: .png); r.controller(far).view.paste(self)
            #expect(await r.wait { r.controller(far).view.promptInput()?.text.contains("picture-") == true }, "\(r.screen(far)) \(r.model.notices)"); #expect(files(r).count == 1)
            board.clearContents(); r.type("\u{3}", in: far); #expect(await r.ready(far)); board.setString("echo words", forType: .string); r.controller(far).view.paste(self)
            #expect(await r.wait { r.controller(far).view.promptInput()?.text == "echo words" }, "\(r.screen(far))")
        }
    }

    @Test func whatIsTypedMeanwhileComesAfterThePicture() async {
        await chat { r, far, board in
            r.home.write("slow", "1"); board.setData(Self.png, forType: .png); controlV(r); await r.press("what is this"); r.key("\r", 36)
            #expect(await r.wait { log(r).contains("MESSAGE") }, "\(log(r))"); guard let file = files(r).first else { Issue.record("no file"); return }
            #expect(log(r).contains("MESSAGE " + path(r, file) + " what is this\n"), "\(log(r))")
        }
    }

    @Test func aSlowConnectionDoesntHoldUpTheKeyboard() async {
        await chat { r, far, board in
            r.home.write("slow", "6"); board.setData(Self.png, forType: .png); controlV(r); await r.press("hello")
            #expect(await r.wait(4) { got(r) == "hello" }, "\(log(r))"); #expect(r.model.notices[far]?.text.hasPrefix("Copying picture-") == true, "\(r.model.notices)")
            #expect(await r.wait { got(r).hasPrefix("hello\\x1b[200~") }, "\(log(r))")
        }
    }

    @Test func whatIsTypedMeanwhileStaysInItsTerminal() async {
        await chat { r, far, board in
            let mac = r.model.open(.mac); #expect(await r.ready(mac)); r.model.select(far); r.main.focusTerminal(); #expect(r.focus == far)
            r.home.write("slow", "1"); board.setData(Self.png, forType: .png); controlV(r); await r.press("one"); r.model.select(mac); r.main.focusTerminal(); await r.press("two")
            #expect(await r.wait { got(r).hasSuffix("one") && r.controller(mac).view.promptInput()?.text == "two" }, "\(log(r)) \(r.screen(mac))")
        }
    }

    // MARK: Kinds of pictures

    private func incoming(_ data: Data, _ type: String) -> Incoming? {
        let board = NSPasteboard(name: .init("linger-test-picture")); defer { board.releaseGlobally() }
        board.clearContents(); board.setData(data, forType: .init(type)); return Incoming(board)
    }

    @Test func aPhotoStaysAsSmallAsItIs() async {
        let jpeg = Self.drawing().representation(using: .jpeg, properties: [:])!; #expect(incoming(jpeg, "public.jpeg") == .picture(jpeg))
        await chat { r, far, board in
            board.setData(jpeg, forType: .init("public.jpeg")); controlV(r); #expect(await r.wait { got(r).hasSuffix("\\x1b[201~") }, "\(log(r)) \(r.model.notices)")
            #expect(files(r).map(\.pathExtension) == ["jpg"], "the name has to fit, or it can't be opened")
        }
    }

    @Test func picturesNothingElseCanReadAreTurnedIntoOnesItCan() {
        func start(_ i: Incoming?) -> [UInt8] { if case .picture(let d)? = i { Array(d.prefix(3)) } else { [] } }
        #expect(start(incoming(Self.drawing().tiffRepresentation!, "public.tiff")) == [0x89, 0x50, 0x4E])
        let heic = NSMutableData(), to = CGImageDestinationCreateWithData(heic, "public.heic" as CFString, 1, nil)!
        CGImageDestinationAddImage(to, Self.drawing(64).cgImage!, nil); #expect(CGImageDestinationFinalize(to))
        #expect(start(incoming(heic as Data, "public.heic")) == [0xFF, 0xD8, 0xFF])
    }
}
}
