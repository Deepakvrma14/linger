import AppKit

/// A question in a window, or just a word when there is only one button. It never keeps Linger, or the Mac, from closing.
@MainActor func askPerson(_ title: String, _ text: String, _ yes: String? = nil, isRisky: Bool = false, then: @escaping @MainActor (Bool) -> Void = { _ in }) {
    let a = NSAlert()
    a.messageText = title; a.informativeText = text
    let first = a.addButton(withTitle: yes ?? "OK")
    if yes != nil { first.hasDestructiveAction = isRisky; a.addButton(withTitle: "Cancel") }
    a.window.preventsApplicationTerminationWhenModal = false
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { then(a.runModal() == .alertFirstButtonReturn); return }
    a.beginSheetModal(for: window) { then($0 == .alertFirstButtonReturn) }
}

/// "That isn't possible right now."
@MainActor var beep: () -> Void = { NSSound.beep() }
