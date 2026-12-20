import AppKit
import LingerCore

/// The menu bar. Everything the app can do is here, with its shortcut.
@MainActor enum Menus {
    static func make(_ target: AppDelegate) -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) { let m = NSMenu(title: title); m.items = items; let holder = NSMenuItem(title: title, action: nil, keyEquivalent: ""); holder.submenu = m; bar.addItem(holder) }
        func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, to receiver: AnyObject? = target) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key); i.keyEquivalentModifierMask = modifiers; i.target = receiver; return i
        }
        func line() -> NSMenuItem { .separator() }

        menu("Linger", [
            item("About Linger", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), to: nil), item("Settings…", #selector(AppDelegate.showSettings), ","), item("iPhone…", #selector(AppDelegate.showPhone)), line(),
            item("Hide Linger", #selector(NSApplication.hide(_:)), "h", to: nil), item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], to: nil), item("Show All", #selector(NSApplication.unhideAllApplications(_:)), to: nil), line(),
            item("Quit (Terminals Keep Running)", #selector(NSApplication.terminate(_:)), "q", to: nil),
        ])
        menu("Terminal", [
            item("New Terminal Here", #selector(AppDelegate.newTerminal), "t"), item("New Terminal at Home", #selector(AppDelegate.newAtHome), "n"), item("New Terminal Beside", #selector(AppDelegate.newBeside), "d"), item("Quick Terminal (⌃⌥Space)", #selector(AppDelegate.quickTerminal)), line(),
            item("Line Up a Message…", #selector(AppDelegate.compose), "l"),
            item("Rename…", #selector(AppDelegate.renameTerminal), "r", [.command, .shift]), item("Clear", #selector(AppDelegate.clearTerminal), "k", [.command, .shift]), line(),
            item("Close Terminal", #selector(AppDelegate.closeTerminal), "w"), item("Reopen Closed Terminal", #selector(AppDelegate.reopenTerminal), "t", [.command, .shift]),
        ])
        menu("Edit", [
            item("Undo", Selector(("undo:")), "z", to: nil), item("Redo", Selector(("redo:")), "z", [.command, .shift], to: nil), line(),
            item("Cut", #selector(NSText.cut(_:)), "x", to: nil), item("Copy", #selector(NSText.copy(_:)), "c", to: nil), item("Paste", #selector(NSText.paste(_:)), "v", to: nil), item("Select All", #selector(NSText.selectAll(_:)), "a", to: nil), line(),
            item("Find…", #selector(AppDelegate.find), "f"), item("Find Next", #selector(AppDelegate.findNext), "g"), item("Find Previous", #selector(AppDelegate.findPrevious), "g", [.command, .shift]),
            item("Find Everywhere…", #selector(AppDelegate.findEverywhere), "f", [.command, .shift]),
        ])
        let themes = NSMenuItem(title: "Theme", action: nil, keyEquivalent: ""); themes.submenu = NSMenu()
        themes.submenu!.items = Theme.all.map { t in let i = item(t.name, #selector(AppDelegate.chooseTheme)); i.representedObject = t.id; return i }
        menu("View", [
            item("All Terminals at a Glance", #selector(AppDelegate.overview), "e"), line(),
            item("Hide Sidebar", #selector(AppDelegate.toggleSidebar), "s", [.command, .control]), themes, line(),
            item("Bigger Text", #selector(AppDelegate.bigger), "+"), item("Smaller Text", #selector(AppDelegate.smaller), "-"), item("Usual Size", #selector(AppDelegate.usualSize), "0"), line(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], to: nil),
        ])
        // "⌘=" is the same key without Shift.
        let plus = item("Bigger Text", #selector(AppDelegate.bigger), "="); plus.isHidden = true; plus.allowsKeyEquivalentWhenHidden = true
        bar.items.last?.submenu?.addItem(plus)
        let numbers = (1...9).map { n in let i = item(n == 9 ? "Last Terminal" : "Terminal \(n)", #selector(AppDelegate.selectNumber), "\(n)"); i.tag = n; return i }
        menu("Go", [
            item("Go Anywhere…", #selector(AppDelegate.palette), "k"),
            item("Next One That Needs You", #selector(AppDelegate.jump), "j"), item("Show the Question Here", #selector(AppDelegate.showQuestion), "j", [.command, .shift]),
        ] + (1...4).map { n in let i = item("Answer \(n)", #selector(AppDelegate.answerNumber), "\(n)", [.command, .option]); i.tag = n; return i } + [line(),
            item("Next Terminal", #selector(AppDelegate.nextTerminal), "]", [.command, .shift]), item("Previous Terminal", #selector(AppDelegate.previousTerminal), "[", [.command, .shift]),
            item("Terminal on the Right", #selector(AppDelegate.goRight), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .option]), item("Terminal on the Left", #selector(AppDelegate.goLeft), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option]), line(),
        ] + numbers)
        menu("Database", [
            item("Databases", #selector(AppDelegate.showDatabases), "d", [.command, .shift]), line(),
            item("Back", #selector(AppDelegate.goBack), "["), item("Forward", #selector(AppDelegate.goForward), "]"), item("Reload", #selector(AppDelegate.reloadRows), "r"), item("Overview", #selector(AppDelegate.databaseOverview)), line(),
            item("Show Details", #selector(AppDelegate.toggleDetails)), item("Show Structure", #selector(AppDelegate.toggleStructure)), line(),
            item("Save Changes", #selector(AppDelegate.saveChanges), "s"), item("Save All Rows as CSV…", #selector(AppDelegate.saveRows), "s", [.command, .shift]), item("Open in a Terminal", #selector(AppDelegate.databaseInTerminal)),
        ])
        menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", to: nil), item("Zoom", #selector(NSWindow.performZoom(_:)), to: nil), line(), item("Linger", #selector(AppDelegate.showMain))])
        NSApp.windowsMenu = bar.items.last?.submenu
        menu("Help", [item("Show the Welcome Page", #selector(AppDelegate.showWelcome))])
        return bar
    }
}
