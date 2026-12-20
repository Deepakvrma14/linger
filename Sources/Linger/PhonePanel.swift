import CoreImage.CIFilterBuiltins
import LingerCore
import SwiftUI

/// Setting up the iPhone, and seeing which phones may use this Mac.
struct PhonePanel: View {
    let model: Model
    let hub: PhoneHub
    @Environment(\.theme) private var theme

    var body: some View {
        let _ = hub.changes.count
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Linger on your iPhone").font(.system(size: 26, weight: .semibold)).foregroundStyle(theme.text.color)
                    Text("Your terminals and chats on your iPhone, wherever you are, in step with this Mac. Only your own devices can reach it, through Tailscale.")
                        .font(.system(size: 13)).foregroundStyle(theme.muted.color).fixedSize(horizontal: false, vertical: true)
                }
                if !hub.isOn {
                    Button("Turn On") { hub.turn(on: true); hub.newCode() }.buttonStyle(WordButton(weight: .strong))
                } else {
                    connection
                    if let address = hub.address, hub.tailscale.state == .running, hub.tailscale.gap == nil { steps(address) }
                    phones
                    Text("While this is on and the Mac is charging, it doesn't go to sleep by itself, so that your iPhone can reach it. The screen still turns off, and closing the lid still puts it to sleep.")
                        .font(.system(size: 12)).foregroundStyle(theme.muted.color).fixedSize(horizontal: false, vertical: true)
                    Button("Turn Off") { hub.turn(on: false); hub.forgetCode() }.buttonStyle(WordButton())
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 40).padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(theme.terminal.color)
        .onAppear { if hub.isOn, hub.code?.isGood(now: Date()) != true { hub.newCode() } }
        .onDisappear { hub.forgetCode() }
    }

    /// Whether the phone can get here at all.
    private var connection: some View {
        HStack(spacing: 8) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
            Text(connectionWords).font(.system(size: 13)).foregroundStyle(theme.text.color).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            switch hub.tailscale.state {
            case .needsSignIn: Button("Sign In…") { hub.tailscale.signIn() }.buttonStyle(WordButton(weight: .strong))
            case .stopped: Button("Connect") { hub.tailscale.connect() }.buttonStyle(WordButton(weight: .strong))
            case .running where hub.problem == nil && hub.tailscale.gap != nil:
                Button("Open Tailscale…") { NSWorkspace.shared.open(TailnetGap.page) }.buttonStyle(WordButton(weight: .strong))
            default: EmptyView()
            }
        }
    }

    private var dotColor: Color {
        if hub.problem != nil { return theme.error.color }
        switch hub.tailscale.state {
        case .running: return hub.tailscale.gap == nil ? theme.done.color : theme.error.color
        case .missing, .needsSignIn, .stopped: return theme.error.color
        default: return theme.muted.color
        }
    }

    private var connectionWords: String {
        if let problem = hub.problem { return problem }
        switch hub.tailscale.state {
        case .running:
            if let gap = hub.tailscale.gap { return gap.words }
            return "Ready. Your iPhone reaches this Mac at \(hub.tailscale.name ?? "its Tailscale address")."
        case .starting, .off: return "Starting Tailscale…"
        case .needsSignIn: return "Tailscale needs you to sign in again on this Mac."
        case .stopped: return "Tailscale is switched off on this Mac."
        case .missing: return "Tailscale isn't installed on this Mac. In a terminal: brew install tailscale"
        }
    }

    private func steps(_ address: String) -> some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 16) {
                step(1, "Point your iPhone's camera at this code, and open the link in Safari.")
                step(2, "Tap the Share button, then Add to Home Screen. Open Linger from your Home Screen.")
                VStack(alignment: .leading, spacing: 8) {
                    step(3, "Type this code there:")
                    if let code = hub.code, code.isGood(now: Date()) {
                        Text(code.digits.prefix(3) + " " + code.digits.suffix(3)).font(.system(size: 30, weight: .semibold, design: .monospaced)).foregroundStyle(theme.text.color)
                            .textSelection(.enabled).padding(.leading, 26).accessibilityLabel("Code \(code.digits.map(String.init).joined(separator: " "))")
                        Text("Good for ten minutes, for one iPhone.").font(.system(size: 12)).foregroundStyle(theme.muted.color).padding(.leading, 26)
                    } else {
                        HStack(spacing: 10) {
                            Text(hub.code == nil ? "No code right now." : hub.code?.wasUsed == true ? "This code has been used." : "This code was typed wrongly too often.").font(.system(size: 13)).foregroundStyle(theme.muted.color)
                            Button("New Code") { hub.newCode() }.buttonStyle(WordButton())
                        }.padding(.leading, 26)
                    }
                }
            }
            Spacer(minLength: 0)
            if let picture = Self.qr(address) {
                VStack(spacing: 6) {
                    Image(nsImage: picture).interpolation(.none).resizable().frame(width: 168, height: 168)
                        .padding(10).background(RoundedRectangle(cornerRadius: 12).fill(.white))
                        .accessibilityLabel("A code for the camera, with the address \(address)")
                    Text(address.replacingOccurrences(of: "https://", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/")))
                        .font(.system(size: 11)).foregroundStyle(theme.muted.color).textSelection(.enabled).lineLimit(1).truncationMode(.middle).frame(maxWidth: 188)
                }
            }
        }
    }

    private func step(_ n: Int, _ words: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(theme.muted.color).frame(width: 16, alignment: .trailing)
            Text(words).font(.system(size: 13)).foregroundStyle(theme.text.color).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var phones: some View {
        if !hub.phones.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("iPhones that can use this Mac").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text.color)
                ForEach(hub.phones) { phone in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(phone.name).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.text.color)
                            Text(seen(phone)).font(.system(size: 11)).foregroundStyle(theme.muted.color)
                        }
                        Spacer(minLength: 8)
                        Button("Remove") { hub.remove(phone.id) }.buttonStyle(WordButton()).help("It can't use this Mac any more, until it is paired again with a new code.")
                    }
                }
            }
        }
    }

    private func seen(_ phone: PairedPhone) -> String {
        let lock = hub.hasFaceID(phone.id) ? "Opens with Face ID" : "Opens without Face ID"
        if hub.isConnected(phone.id) { return "Connected now. \(lock)." }
        guard let last = phone.lastSeen else { return lock + "." }
        return "Last here \(last.formatted(.relative(presentation: .named))). \(lock)."
    }

    /// Black on white, as cameras like it best.
    static func qr(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8); filter.correctionLevel = "M"
        guard let image = filter.outputImage, let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: image.extent.width, height: image.extent.height))
    }
}
