# Linger implementation plan

> Executed natively in one session by its author, with one independent review at the end. Checkboxes track progress.

**Goal:** a Mac terminal where nothing you start gets lost and the terminal you're in tells you which chat needs you.

**Architecture:** `LingerCore` holds all decisions as plain, tested Swift (no AppKit). `Linger` is the app: one `TerminalController` per terminal (engine view + process), a `Model` that owns them all, SwiftUI panels around AppKit terminal views. `zmx` keeps sessions alive. SwiftTerm is bundled in `Vendor/`.

**Tech stack:** Swift 6.2, AppKit, SwiftUI, Swift Testing, SwiftTerm 1.99.6, zmx 1.0.2, Apple Command Line Tools.

**Spec:** `docs/design.md`

## Global constraints

- macOS 14+, arm64 and x86_64, offline build, ad-hoc signing. Bundle id `local.linger`.
- Never write to `~/.ssh/config`, `~/.zshrc` or any other file of theirs, such as the settings of other programs. Own places: `~/.linger` (sessions, sockets, hooks, helper), `~/Library/Application Support/Linger`, `~/.config/linger/databases.conf`. All private to the user (0700 / 0600).
- `LINGER_HOME=<folder>` moves all of these for tests; `LINGER_CONTROL=<socket>` opens the test-only control socket.
- Nothing is installed on a machine without a yes in the app. No network use beyond the person's own SSH and database connections.
- Text from programs is cleaned with `plain(_:)` before it is shown outside the terminal grid.
- Amber is only used for "needs you". Wording: plain, sentence case, no jargon (say "machine", "terminal", "chat"; never "session", "pane", "multiplexer").
- The top line and the rows never change height.

## Review focus

1. Mac wakes with several machine terminals open: all reconnect by themselves, history is not doubled.
2. The question on screen changes between reading and clicking: the wrong question is never answered.
3. State file damaged, or sessions running that it doesn't know: they are found again, not lost.
4. Titles, folders and questions with quotes, spaces, control or right-to-left characters: shown safely, quoted correctly.
5. Hours of heavy output in many terminals: memory stays bounded, typing stays quick.

## Tasks

### 1. Skeleton
`Package.swift`, `Vendor/SwiftTerm` (trimmed, `CHANGES.md` lists edits), `scripts/{test,build}.sh`, `Resources/Info.plist`.
- [x] Engine builds offline as part of the package; a first test feeds text to a headless terminal
- [x] Engine additions: `TerminalView.promptInput() -> PromptInput?` (text typed after the prompt mark, whether the cursor is at its end), clipboard reads denied

### 2. Core: text, colours, places, terminals
`Text.swift`, `Theme.swift`, `Workspace.swift`, `Naming.swift`
- [x] `plain(_:limit:)` removes control, bidi and invisible characters
- [x] `Theme.all` (dusk, day, moss, ink, sand), contrast rules as tests
- [x] `TerminalRecord`, `Place { mac, machine(String), databases }`, `Workspace` (add, remove, move, groups, neighbour after closing, recently closed), tolerant JSON store with rescue copy
- [x] `TerminalRecord.name`, `.sentence(now:)` for every activity

### 3. Core and scripts: shells and sessions
`ShellHooks/` (zsh, bash), `ShellEvent.swift`, `Keeper.swift`
- [x] `ShellEvent(osc:payload:token:)`: folder, prompt, commandStarted(text), commandEnded(code), openMachine(args), connected(isNew), noHelper(system)
- [x] Real zsh and bash in a headless terminal report folder, command text and exit code; dotfiles load; history file unchanged
- [x] `Keeper`: attach command, list parsing, kill, missing and unknown sessions reconciled with the workspace

### 4. App: window, sidebar, terminals
`main`, `AppDelegate`, `Model`, `TerminalController`, `MainWindow`, `Sidebar`, `TopLine`, `Menus`, `Control` (test socket)
- [x] Open, name, switch, close, reopen, quit and relaunch with everything back (end-to-end test)
- [x] Looked at in Dusk and Day

### 5. Chats: status, questions, answers
What a chat shows on screen, `Activity.swift`, `Attention.swift`; top line, notifications, menu bar, Dock
- [x] Reader tested on recorded screens: idle, working, question, permission, trust, several questions, plan
- [x] `Attention` queue: order, what is visible, dismissal, finished lines that expire
- [x] `answer(_:)` re-reads the screen and refuses when it changed
- [x] End-to-end with a replayed recording, then with a real chat

### 6. Machines
`SSHConfig.swift`, `SSHCommand.swift`, `Reconnect.swift`, `Bootstrap.swift`, `HelperInstaller`
- [x] Config parsing, ranking by use, typed `ssh …` classification, quoting
- [x] Reconnect policy as a pure state machine
- [x] End-to-end against a private sshd on this Mac: cut, wake, refused, helper install, sudo-like nested shell; then warehouse-dev

### 7. Going places
Quick terminal, ⌘K palette, side by side, settings, themes, welcome page
- [x] Palette ranking tested; each window looked at

### 8. Suggestions
`Words.swift`, `History.swift`, `Suggester.swift`, `Specs.swift`; overlay
- [x] Shell splitting, secrets filter, ranking by folder and recency, typo fixes, path, branch, machine, script sources
- [x] Keys tested end-to-end in zsh and bash

### 9. Chats
`ChatIndex.swift`, chats tab, machines' chats
- [x] Topic, folder, time from real files; search; resume or switch

### 10. Databases
`DatabaseConfig.swift`, databases tab, careful mode, one query on several
- [x] Parser with helpful errors, psql command, tunnel; end-to-end with a local Postgres

### 11. Extras
Saved output and find everywhere, lined-up messages, overview, localhost links, uploads
- [x] Each with a core test and an end-to-end check

### 12. Finish
Icon, package, install, speed against Apple's Terminal, independent review, fixes, clean-up, README
