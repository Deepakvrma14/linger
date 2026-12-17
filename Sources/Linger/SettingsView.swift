import AppKit
import LingerCore
import ServiceManagement
import SwiftUI

/// Five small pictures of the window. A click changes everything at once.
struct ThemePicker: View {
    @Bindable var model: Model
    @Environment(\.theme) private var current
    var body: some View {
        HStack(spacing: 10) {
            ForEach(Theme.all) { t in
                let isOn = model.settings.theme == t.id
                Button { model.settings.theme = t.id } label: {
                    VStack(spacing: 6) {
                        picture(t).clipShape(RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(current.text.color.opacity(0.15)))
                            .padding(3).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isOn ? current.working.color : .clear, lineWidth: 2))
                        Text(t.name).font(.system(size: 12, weight: isOn ? .semibold : .regular)).foregroundStyle(current.text.color)
                    }
                }
                .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
    private func picture(_ t: Theme) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(0..<3) { i in HStack(spacing: 3) { Circle().fill(i == 1 ? t.attention.color : t.muted.color).frame(width: 4, height: 4); Capsule().fill(t.text.color.opacity(0.75)).frame(width: [13, 16, 10][i], height: 3) } }
                Spacer(minLength: 0)
            }
            .padding(5).frame(width: 30, alignment: .leading).background(t.sidebar.color)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) { Capsule().fill(t.ansi[2].color).frame(width: 12, height: 3); Capsule().fill(t.ansi[4].color).frame(width: 9, height: 3) }
                Capsule().fill(t.text.color).frame(width: 34, height: 3)
                HStack(spacing: 3) { Capsule().fill(t.ansi[3].color).frame(width: 9, height: 3); Capsule().fill(t.text.color.opacity(0.6)).frame(width: 19, height: 3) }
                HStack(spacing: 3) { Capsule().fill(t.ansi[1].color).frame(width: 15, height: 3); Capsule().fill(t.ansi[5].color).frame(width: 7, height: 3) }
                Spacer(minLength: 0)
            }
            .padding(6).frame(maxWidth: .infinity, alignment: .leading).background(t.terminal.color)
        }
        .frame(width: 84, height: 48)
    }
}

struct SettingsView: View {
    @Bindable var model: Model
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?
    @State private var mayNotify: Bool?
    @State private var isForgetting = false

    var body: some View {
        Form {
            Section("Looks") {
                ThemePicker(model: model).frame(maxWidth: .infinity).padding(.vertical, 4)
                Toggle("Go light and dark with the Mac", isOn: $model.settings.followsMac)
                LabeledContent("Text size") {
                    HStack(spacing: 8) { Text("\(Int(model.settings.usableFontSize))").monospacedDigit(); Stepper("Text size", value: $model.settings.fontSize, in: 9...28).labelsHidden() }
                }
            }
            Section("When someone needs you") {
                Toggle("Show a dot in the menu bar", isOn: $model.settings.showsInMenuBar)
                switch mayNotify {
                case true?: Toggle("Send a notification when Linger isn't in front", isOn: $model.settings.notifies)
                case false?: LabeledContent("Notifications are off for Linger") { Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!) } }
                case nil: LabeledContent("Notifications when Linger isn't in front") { Button("Allow…") { model.alerts.ask { mayNotify = model.alerts.isAllowed } } }
                }
            }
            Section {
                Toggle("Suggest commands while I type", isOn: $model.settings.suggests)
                Toggle("Quick terminal with ⌃⌥Space, in every app", isOn: $model.settings.quickShortcut)
            } header: { Text("Typing") } footer: { Text("Suggestions come from what you ran before, here and on your machines. Lines that look like they hold a password are never kept.").foregroundStyle(.secondary) }
            Section {
                Toggle("Remember what terminals showed", isOn: $model.settings.savesOutput)
                LabeledContent("Remembered so far") { Button("Forget It All") { isForgetting = true } }
            } header: { Text("Finding things again") } footer: { Text("For ⇧⌘F. Kept for 30 days, only on this Mac. Lines that look like passwords and everything from databases are left out.").foregroundStyle(.secondary) }
            Section("Databases") {
                LabeledContent(model.databases.path) { Button("Edit the File…") { model.databases.edit() } }
            }
            if !model.settings.machines.isEmpty {
                Section("Machines") {
                    ForEach(model.settings.machines.keys.sorted(), id: \.self) { name in MachineSetting(model: model, name: name) }
                }
            }
            Section("This Mac") {
                Toggle("Open Linger when I log in", isOn: Binding(get: { opensAtLogin }, set: { on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; loginProblem = nil } catch { loginProblem = error.localizedDescription }
                    opensAtLogin = SMAppService.mainApp.status == .enabled
                    if SMAppService.mainApp.status == .requiresApproval { loginProblem = "The Mac wants you to allow it under System Settings, General, Login Items." }
                }))
                if let loginProblem { Text(loginProblem).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 620)
        .environment(\.theme, model.theme)
        .onAppear { mayNotify = model.alerts.isAllowed; model.alerts.refreshPermission { mayNotify = model.alerts.isAllowed } }
        .confirmationDialog("Forget everything terminals have shown?", isPresented: $isForgetting) { Button("Forget It All", role: .destructive) { model.forgetOutput() } } message: { Text("Your terminals stay as they are. Only the search loses its memory.") }
    }
}

private struct MachineSetting: View {
    let model: Model, name: String
    @State private var isAsking = false
    var body: some View {
        LabeledContent(name) {
            if model.settings.machines[name]?.keepsWork == true {
                HStack { Text("keeps your work running").foregroundStyle(.secondary); Button("Remove Helper…") { isAsking = true } }
            } else {
                HStack { Text("doesn't keep your work").foregroundStyle(.secondary); Button("Ask Me Again") { model.settings.machines[name] = nil } }
            }
        }
        .confirmationDialog("Remove the helper from \(name)?", isPresented: $isAsking) { Button("Remove", role: .destructive) { model.removeHelper(name) } } message: { Text("This ends every terminal Linger has open there, and what runs in them. Files you dropped on them stay there, in ~/.linger/files.") }
    }
}

/// The first thing to see, once.
struct Welcome: View {
    @Bindable var model: Model
    @Environment(\.theme) private var theme
    @State private var mayNotify: Bool?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text("Nothing you start gets lost").font(.system(size: 26, weight: .semibold)).foregroundStyle(theme.text.color)
                VStack(alignment: .leading, spacing: 12) {
                    key("⌘J", "Go to the chat that needs you, then back to where you were.")
                    key("⌘K", "Go anywhere: a terminal, a machine, an old chat.")
                    key("⌃⌥Space", "A quick terminal over any app. Esc throws it away, Keep keeps it.")
                    key("⌘L", "Write a message now. It's sent when Claude is done.")
                    key("⌘Q", "Quit whenever you like. Your terminals go on, and are here again next time.")
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Pick a look").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text.color)
                    ThemePicker(model: model).padding(.leading, -3)
                }
                HStack(spacing: 10) {
                    Button("Start") { model.settings.isWelcomed = true; model.putAway() }.buttonStyle(WordButton(weight: .strong))
                    if mayNotify == nil { Button("Allow Notifications…") { model.alerts.ask { mayNotify = model.alerts.isAllowed ?? false } }.buttonStyle(WordButton()).help("For chats that need you while you're in another app") }
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 40).padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(theme.terminal.color)
        .onAppear { model.alerts.refreshPermission { mayNotify = model.alerts.isAllowed } }
    }

    private func key(_ keys: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(keys).font(.system(size: 12, weight: .medium)).foregroundStyle(theme.text.color)
                .padding(.horizontal, 7).padding(.vertical, 3).background(RoundedRectangle(cornerRadius: 5).fill(theme.text.color.opacity(0.09))).frame(width: 84, alignment: .leading)
            Text(text).font(.system(size: 13)).foregroundStyle(theme.text.color).fixedSize(horizontal: false, vertical: true)
        }
    }
}
