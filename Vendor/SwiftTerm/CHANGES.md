# Changes made for Linger

SwiftTerm 1.99.6, commit 2ac12e98beadedc67cd56e622285a38f369075b8, MIT licence (see `LICENSE`), from https://github.com/migueldeicaza/SwiftTerm.

Left out: iOS, documentation, tests, examples, the web and portable builds. `Generated/` holds what the original build plug-in writes.

Edited:
- `LingerAdditions.swift` is new: `promptInput()`, the command being typed; `lastTyped()`, the one before it; `lineBeforeCursor`, the same for programs without marks such as psql; `liveRows()`, what a program shows right now; `lastOutput(of:)`, what a command printed; `allText()`, everything that can be scrolled to; `isAtBottom` and `cellBaseline`, for text drawn over the grid.
- `EscapeSequenceParser.swift`: code 6973 (Linger's shell hooks) is known, so it isn't logged.
- `Mac/MacLocalTerminalView.swift`: programs can't read the clipboard (OSC 52 queries are refused). `clipboardCopy` can be overridden, so that the app decides where copied text goes.
- `Mac/MacTerminalView.swift`: `becomeFirstResponder` and `resignFirstResponder` can be overridden, so the app knows which terminal has the keyboard. `selectionPasteboard`, which Copy and Paste use, can be set.
- `Mac/MacTerminalView.swift` and `TerminalViewSearch.swift`: the find bar searches from the newest line, or the end of what is in view, upwards, and doesn't search for last time's words before someone asks for it. `findPasteboard` can be set.
- `Terminal.swift`: after a resize, a prompt that marks itself with OSC 133 is painted again from the row where it started, also when the shell is wrong about that row (`expectRepaintedPrompt`, `returnToRepaintedPrompt`). What a job has printed behind the prompt stays.
- `Pty.swift`: programs start without any of the app's open files.
- `LingerMirror.swift` is new, for a phone that shows a terminal: `Terminal.replay(scrollback:)` writes bytes that draw the terminal again in an empty one of the same size, and `TerminalView.mirror(scrollback:tap:)` gives that copy and then every batch of output (`copy(scrollback:then:)` gives one more copy for another watcher), under the terminal lock so that nothing is missed or doubled. `Apple/TerminalRenderOwner.swift` hands each batch to that tap. `Terminal.swift` tells how mouse events are written (`mouseEncoding`).
- `Mac/MacTerminalView.swift` and `Apple/AppleTerminalView.swift`: `pinnedSize`, a size that someone else has borrowed, wins over the size of the view until it is given back.
- `Mac/MacTerminalView.swift`: `scrollFromPhone(lines:column:row:)`, a finger on a phone that shows the terminal, goes where the wheel would go (wheel reports for a program that takes the mouse, cursor keys for a full-screen one), within the wheel's budget.
- `MacTerminalView.keyDown(with:)` is `open`, so that Linger can notice typing on the Mac (a terminal a phone shows then takes the Mac's size again).
