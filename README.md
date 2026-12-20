# Linger

A terminal for macOS where nothing you start gets lost, and where the chat that needs you is always at the top of
the terminal you are in. Made for one person's own use. Why it is the way it is: [docs/design.md](docs/design.md).

## Getting it

It runs on macOS 14 or later, on Apple silicon and Intel Macs. Either way takes a few minutes:

**Ready to use.** Download `Linger-….pkg` from [the latest release](../../releases/latest) and open it. If macOS says it
can't check the file: System Settings > Privacy & Security > Open Anyway. That happens once.

**From the source.** This needs only Apple's Command Line Tools, no Xcode, and nothing else from the internet:

```sh
xcode-select --install          # once, if this Mac doesn't have them yet
gh repo clone Deepakvrma14/linger && cd linger
scripts/build.sh                # makes .build/Linger.app, about two minutes
scripts/install.sh              # puts it into Applications and starts it
```

Then, for your databases, copy `~/.config/linger/databases.conf` from the old Mac by hand. It holds passwords, so it is
never part of this repository.

## Using it

| Key | What it does |
|---|---|
| ⌘T, ⌘N | New terminal in the same folder, or at home |
| ⌘D | One beside this one |
| ⌘K | Go anywhere: a terminal, machine, chat, database, folder. Or type a command |
| ⌘J | Go to the one that needs you. Again: back to where you were |
| ⇧⌘J, ⌥⌘1 to 4 | Read the whole question, or answer it without leaving this terminal |
| ⌃⌥Space | Quick terminal over any app. Esc throws it away (what still runs moves into the list), ⌘↩ keeps it |
| ⌘L | Line up a message. It is sent when that chat is done |
| ⌘F | Find in this terminal, newest first. Return goes to older ones |
| ⇧⌘F | Find anything a terminal showed in the last 30 days, and anything said in a chat |
| ⌘E | All terminals at a glance |
| ⌘W, ⇧⌘T | Close a terminal, and bring it back |

While typing a command: Tab or → takes the grey text, ↓ goes into the list, Esc hides it.

Quitting or closing the window ends nothing. A restart of the Mac does; Linger then opens the terminals again in their
folders and offers to go on with the chats.

**Machines** come from `~/.ssh/config`, which is only read. One that is added there appears by itself, at the top and
marked as new until it is opened. The round arrow next to Connect reads the file again. On the first visit Linger asks
whether it may keep work running there. A yes puts a small program into `~/.linger` on that machine; Settings can
remove it again.
Files and pictures that you drop on a terminal there, or paste with ⌘V, are copied to `~/.linger/files`, and their path
is typed for you. They stay there until you delete them. In a chat on a machine, ⌃V does the same: a picture, a file or
text that you copied on this Mac arrives in the chat.
When a machine is slow, the line at the top says why: a program that keeps its disk or CPU busy, too little memory, or
a slow connection.

## Databases

The Databases tab (⇧⌘D) shows what is in your Postgres databases. *Add a Database* takes a pasted address, a `psql`
command or the lines of a `.env` file, and can go through one of your machines. What is called prod is read-only, in red.
If a server has several databases, the menu above the tables leads from one to the other.

| Key | What it does |
|---|---|
| Click on a table, or type its name in *Find a table* | Its rows |
| Click on a column's name | Sorts by it |
| Arrow in a linked cell, or ⌘-click | Goes to the row it names. ⌘[ leads back |
| Space | Everything in this row |
| Return, or a double-click | Change the value. Tab goes on to the next one. Nothing is sent yet |
| ⌫ | Empties the chosen values, or deletes the rows that are chosen by their number. If rows in other tables would go with them, you are asked first |
| ⌘S | Saves what you have changed, all of it or nothing. *Put Back* undoes that, except for deleted rows |
| Esc, or ⌘Z | Takes back the last change to what is on screen |
| ⌘L | Write SQL. Return runs it, ⌥Return makes a new line, ↑ brings back earlier ones |
| ⌘F | Search the rows |
| ⌘C | Copy what is chosen. Right-click: as JSON, with names, as `insert` |
| ⌘R | Reload |
| ⇧⌘], ⇧⌘[ | The next database, with the same table |

They are kept in one file, `~/.config/linger/databases.conf`, which you can also edit yourself. It needs `psql` on this
Mac (`brew install libpq`).

## On your iPhone

Your terminals and chats on your iPhone, wherever you are, in step with the Mac: see what each one is doing, answer
what a chat asks, open a terminal on the Mac or on a machine, close one, and type into any of them.

It needs Tailscale on both, signed in to the same account (free for personal use): the App Store app on the iPhone, and
`brew install tailscale` on the Mac. Linger runs Tailscale on the Mac by itself while phone access is on.

1. In Linger, choose **Linger > iPhone…** and turn it on.
2. Point the iPhone's camera at the code there and open the link in Safari.
3. Tap Share, then **Add to Home Screen**, and open Linger from there.
4. Type the six-digit code shown on the Mac, then choose Face ID.
5. Allow notifications, to hear when a chat needs you.

The line at the top of the phone says whether it is in sync with the Mac, or why not. While a phone is paired and the
Mac is charging, the Mac doesn't go to sleep by itself; closing the lid still puts it to sleep. **Remove** on the
Mac's iPhone page ends a phone's access at once.

If the phone says the server can't be found: in Tailscale's admin page, under DNS, turn on *Override DNS servers*
(some Wi-Fi networks make the iPhone ask other servers first). The tailnet's access rule should allow only
`tcp:443` to the Mac.

## What it keeps

| Where | What |
|---|---|
| `~/.linger` | The running terminals and the connections to machines |
| `~/Library/Application Support/Linger` | The list of terminals, settings, commands for the suggestions, SQL you ran, what commands printed (30 days), pasted pictures (30 days), the iPhones that may come in (`phones.json`) and Tailscale's own files |
| `~/.config/linger/databases.conf` | Your databases |

Only you can read these files, and nothing is sent anywhere, except to your own iPhone while phone access is on.
Lines that look like they hold a password are left out, and so is everything a database answers.

## Building it

| To | Run |
|---|---|
| Run the tests | `scripts/test.sh` |
| Build the app | `scripts/build.sh` |
| Build it and make the installer in `package/` | `scripts/package.sh` |
| Put the built app in Applications and start it | `scripts/install.sh` |
| Try changes in a separate copy with its own files | `scripts/test-copy.sh <folder>`, then `open -n --env LINGER_HOME=<folder>/home "<folder>/Linger Test.app"` |
| Draw the icon again | `swift scripts/icon.swift` |

## Where things are

- `Sources/LingerCore`: everything that can be tested without a screen. What a terminal is doing (`Activity`, `Shell`,
  what a chat is asking), who needs you (`Attention`), names and the saved list (`Terminal`, `Workspace`), suggestions
  (`Suggest`, `CommandLog`, `CommandGuide`), machines (`Machines`, `MachineScript`, `Pulse`), databases (`Databases`, `Catalog`,
  `Look` for what is shown as SQL, `RowChange` and `Waiting` for what isn't saved yet, `SQLText`, `SQLSuggest`, `Values`),
  chats, kept output, themes.
- `Sources/Linger`: the app. `Model` joins it all up, `TerminalController` runs one terminal, `MainWindow` holds the
  sidebar, the top line and the panes. For databases: `Browser` is what one of them shows, `Postgres` talks to the server,
  `BrowserView`, `Grid` and `SQLField` draw it.
- `Resources/shell`: what is loaded into your shell so Linger knows the folder and the running command. Your own
  `.zshrc` and `.bashrc` are read as always and never changed.
- `Vendor/SwiftTerm`: the engine that draws terminals ([changes](Vendor/SwiftTerm/CHANGES.md)).
  `Vendor/zmx`: the small program that keeps shells running, for macOS and Linux. Both have the MIT licence.

Debug builds can be driven by tests: start one with `LINGER_CONTROL=<socket>` and see `Sources/Linger/Control.swift`.
