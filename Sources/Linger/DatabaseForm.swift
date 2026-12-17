import LingerCore
import SwiftUI

/// What someone fills in to add a database, or to change one.
struct DatabaseForm: Equatable {
    enum Place { case paste, name, host, port, database, user, password }
    /// The name it has in the file, when it's there already.
    var original: String?
    var name = "" { didSet { problem = nil; guess() } }
    var host = "" { didSet { problem = nil } }
    var port = "5432" { didSet { problem = nil } }
    var user = "", password = "", via: String?
    var database = "" { didSet { guess() } }
    var isCareful = false
    /// The entry that is being changed is read-only. A new name doesn't take that away.
    var wasCareful = false
    /// Someone has said themselves whether it's read-only. Until then, its names do.
    var isDecided = false
    private mutating func guess() { if !isDecided { isCareful = Database.soundsLikeProduction(name, database) || wasCareful } }
    /// More from the address, like sslmode.
    var settings: [String: String] = [:]
    var problem: String?
    /// Where the keyboard goes.
    var place = Place.paste

    mutating func take(_ d: Database) {
        isDecided = d.isDecided || d.isCareful != Database.soundsLikeProduction(d.name, d.database)
        name = d.name; host = d.host; port = String(d.port); user = d.user ?? ""; password = d.password ?? ""; database = d.database ?? ""; via = d.via; isCareful = d.isCareful; settings = d.settings
    }
}

struct DatabaseFormPanel: View {
    @Bindable var databases: Databases
    @Environment(\.theme) private var theme
    @FocusState private var focus: DatabaseForm.Place?
    @State private var pasted = ""
    @State private var isUseless = false
    @State private var showsPassword = false

    var body: some View {
        if let f = databases.form {
            VStack(alignment: .leading, spacing: 14) {
                Text(f.original.map { "Change “\($0)”" } ?? "Add a database").font(.system(size: 15, weight: .semibold)).foregroundStyle(theme.text.color)
                if f.original == nil { paste }
                // In a low window, they can be scrolled, and the buttons stay in sight.
                ViewThatFits(in: .vertical) { fields(f); ScrollView { fields(f) } }
                if let p = f.problem { Text(p).font(.system(size: 12)).foregroundStyle(theme.error.color).fixedSize(horizontal: false, vertical: true) }
                ViewThatFits(in: .horizontal) { HStack(spacing: 12) { place; buttons }; VStack(alignment: .trailing, spacing: 10) { place; buttons } }
            }
            .padding(18)
            .frame(maxWidth: 520, alignment: .leading)
            .background(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(theme.raised.color).shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.18), radius: 18, y: 8))
            .overlay(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).strokeBorder(theme.hairline.color))
            .onAppear { go(f.place) }
            .onChange(of: f.place) { go($1) }
            .onChange(of: f.problem) { if $1 != nil { go(f.place) } }
        }
    }

    private var place: some View { Text("Kept in \(databases.path), which only you can read").font(.system(size: 11)).foregroundStyle(theme.muted.color).fixedSize(horizontal: false, vertical: true).frame(minWidth: 150, idealWidth: 150, maxWidth: .infinity, alignment: .leading) }
    private var buttons: some View { HStack(spacing: 8) { Button("Cancel") { databases.cancel() }.buttonStyle(WordButton()); Button("Save and Open") { databases.save() }.buttonStyle(WordButton(weight: .strong)) }.fixedSize() }
    private func fields(_ f: DatabaseForm) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 9) {
            row("Name") { if f.original == nil { ViewThatFits(in: .horizontal) { HStack(spacing: 6) { entry(\.name, .name).frame(width: 120); names(f) }; entry(\.name, .name) } } else { entry(\.name, .name) } }
            row("Host") { HStack(spacing: 8) { entry(\.host, .host); Text("Port").font(.system(size: 12)).foregroundStyle(theme.muted.color); entry(\.port, .port).frame(width: 62) } }
            row("Database") { entry(\.database, .database).overlay(alignment: .leading) { if f.database.isEmpty { Prompt("All on this server").font(.system(size: 13)).padding(.leading, 9) } } }
            row("User") { entry(\.user, .user) }
            row("Password") { HStack(spacing: 4) { secret; Button { showsPassword.toggle() } label: { Image(systemName: showsPassword ? "eye.slash" : "eye") }.buttonStyle(QuietButton()).help(showsPassword ? "Hide it" : "Show it") } }
            row("Connect") {
                Picker("", selection: Binding { f.via ?? "" } set: { databases.form?.via = $0.isEmpty ? nil : $0 }) {
                    Text("From this Mac").tag("")
                    ForEach(databases.machines(with: f.via), id: \.self) { Text("Through \($0)").tag($0) }
                }
                .labelsHidden().frame(maxWidth: 260).help("Some databases can only be reached from one of your machines. Linger then goes through it.")
            }
            row("") {
                Toggle(isOn: Binding { f.isCareful } set: { databases.form?.isDecided = true; databases.form?.isCareful = $0 }) { Text("Read-only, so nothing can be changed by accident").font(.system(size: 12)).foregroundStyle(theme.text.color) }.toggleStyle(.checkbox)
            }
            if !f.settings.isEmpty { row("Also") { Text(f.settings.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "  ")).font(.system(size: 12, design: .monospaced)).foregroundStyle(theme.muted.color).lineLimit(2) } }
        }
    }
    private func go(_ p: DatabaseForm.Place) { DispatchQueue.main.async { focus = databases.form?.original != nil && p == .paste ? .host : p } }

    /// Takes anything that has an address in it, and puts each part where it belongs.
    private var paste: some View {
        VStack(alignment: .leading, spacing: 5) {
            TextField("", text: $pasted, axis: .vertical).textFieldStyle(.plain).lineLimit(1...3).font(.system(size: 12, design: .monospaced)).foregroundStyle(theme.text.color).focused($focus, equals: .paste).onSubmit { read() }
                .background(alignment: .topLeading) { if pasted.isEmpty { Prompt("postgres://user:password@host:5432/database").font(.system(size: 12, design: .monospaced)) } }
                .padding(.horizontal, 10).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 7).fill(theme.terminal.color)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(focus == .paste ? theme.working.color.opacity(0.7) : theme.hairline.color))
                .onChange(of: pasted) { old, new in isUseless = false; if Self.isPasted(old, new) { read() } }
            Text(isUseless ? "There is no Postgres address in that." : "Paste an address, a psql command or the lines from a .env file. Or fill it in below.").font(.system(size: 12)).foregroundStyle(isUseless ? theme.error.color : theme.muted.color)
        }
    }
    /// Several letters have come at once, also when they took the place of others.
    static func isPasted(_ old: String, _ new: String) -> Bool {
        let start = zip(old, new).prefix { $0 == $1 }.count, end = zip(old.dropFirst(start).reversed(), new.dropFirst(start).reversed()).prefix { $0 == $1 }.count
        return new.count - start - end > 4
    }
    private func read() {
        if pasted.allSatisfy(\.isWhitespace) { databases.form?.place = .name; focus = .name } else if databases.fill(from: pasted) { pasted = ""; focus = .name } else { isUseless = true }
    }

    private func names(_ f: DatabaseForm) -> some View {
        HStack(spacing: 2) {
            ForEach(Databases.usualNames.filter { databases[$0] == nil }, id: \.self) { n in
                Button { databases.form?.name = n } label: { Text(n).font(.system(size: 12, weight: f.name == n ? .semibold : .regular)).foregroundStyle(f.name == n ? theme.text.color : theme.muted.color).padding(.horizontal, 7).frame(height: 24).background(RoundedRectangle(cornerRadius: 6).fill(theme.text.color.opacity(f.name == n ? 0.1 : 0))).contentShape(Rectangle()) }.buttonStyle(.plain)
            }
        }
        .fixedSize()
    }
    private func row(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        GridRow { Text(label).font(.system(size: 12)).foregroundStyle(theme.muted.color).gridColumnAlignment(.leading).frame(width: 62, alignment: .leading); content().frame(maxWidth: .infinity, alignment: .leading) }
    }
    private func entry(_ path: WritableKeyPath<DatabaseForm, String>, _ place: DatabaseForm.Place) -> some View { field(TextField("", text: text(path)), place) }
    @ViewBuilder private var secret: some View { if showsPassword { entry(\.password, .password) } else { field(SecureField("", text: text(\.password)), .password) } }
    private func text(_ path: WritableKeyPath<DatabaseForm, String>) -> Binding<String> { Binding { databases.form?[keyPath: path] ?? "" } set: { databases.form?[keyPath: path] = $0 } }
    private func field(_ f: some View, _ place: DatabaseForm.Place) -> some View {
        f.textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(theme.text.color).focused($focus, equals: place).onSubmit { databases.save() }
            .padding(.horizontal, 9).frame(height: 27)
            .background(RoundedRectangle(cornerRadius: 6).fill(theme.terminal.color)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(databases.form?.problem != nil && databases.form?.place == place ? theme.error.color : focus == place ? theme.working.color.opacity(0.7) : theme.hairline.color))
    }
}

extension Databases {
    /// The machines to choose from, with the one in use even if it isn't known any more.
    func machines(with via: String?) -> [String] { let all = model.machineNames; return via.map { all.contains($0) ? all : [$0] + all } ?? all }
}
