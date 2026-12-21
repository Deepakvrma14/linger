<p align="center">
  <img src="docs/pictures/icon.png" width="112" alt="">
</p>

<h1 align="center">Linger</h1>

<p align="center">
  <b>A terminal for your Mac and your iPhone, for long days with Claude Code.</b><br>
  Nothing you start gets lost. The chat that needs you is always at the top.<br>
  And when you leave your desk, your Mac comes along in your pocket.
</p>

<p align="center">
  <a href="https://github.com/Deepakvrma14/linger/releases/latest/download/Linger.pkg"><b>Download for Mac</b></a>
  &nbsp;&nbsp;&nbsp;
  <a href="https://deepakvrma14.github.io/linger/">Website and film</a>
  &nbsp;&nbsp;&nbsp;
  <a href="#make-it-yours-with-claude-code">Make it yours with Claude Code</a>
</p>

<p align="center">
  <img src="docs/pictures/hero.jpg" alt="Linger on a Mac: a Claude Code chat on a server asks a question at the top of the window, with its answers as buttons. Beside it, the same terminals on an iPhone.">
</p>

<p align="center">Free and open source. No account, no tracking.</p>

## Why Linger

You start a Claude Code chat to fix a bug, another to write the tests, a third on a server. A dev server runs in one
tab, a log scrolls in the next. Ten minutes later one of the chats has been waiting for a "yes" all along, and nothing
told you which. You close the laptop to go home, and the work on the server stops.

Linger is a terminal built around that day:

- **Every terminal has a real name**, and a short line about what it is doing right now.
- **When a chat needs you, you know at once.** The top of the terminal you are in shows the question, with its answers
  as buttons. One click, and the chat goes on.
- **Nothing you start gets lost.** Closing the window or quitting Linger ends nothing. On a server, the work goes on
  when the Wi-Fi drops or the lid closes.
- **Your Mac goes where you go.** Every terminal and every chat on your iPhone, in sync, from any network. Say yes to
  Claude while you wait for your coffee, and the work goes on before you are back.

## What it does

### The chat that needs you is always at the top

A Claude Code chat that asks for a yes, a choice or a look at its plan turns the top line amber, whichever terminal
you are in, with up to four answers as buttons. **⌘J** takes you to it, and again back to where you were. When a chat
finishes, a quiet green line says so for a few seconds. Amber means one thing in Linger: someone is waiting for you.

<p align="center"><img src="docs/pictures/asks.jpg" alt="The top line turns amber: a chat called Backfill orders asks whether to switch over to the new table, with Yes, Not yet and Show me the difference as buttons."></p>

### Nothing gets lost

Your shells live on their own, so quitting Linger, updating it or closing the window stops nothing. After a restart
of the Mac, Linger opens every terminal again in its folder and offers to go on with its chat. **⇧⌘T** brings back a
terminal you closed, with its name, its chat and the message you were writing.

### Your Mac, on your iPhone

Open Linger on your iPhone and see what the Mac sees, at the same moment: every terminal, what it is doing, and what
each chat is asking. Answer a question, type into any terminal, open a new one on the Mac or on a server, close one.
When a chat needs you or a long job is done, your phone tells you.

It works from anywhere, on home Wi-Fi, at the office or on mobile data, without opening your Mac to the internet. The
phone reaches the Mac through your own private Tailscale network, which only your own devices are in. A six-digit
code from the Mac pairs the phone once, and Face ID guards the app whenever you come back to it.

<p align="center"><img src="docs/pictures/iphone.png" width="720" alt="Linger on an iPhone: the list of terminals with a chat that asks a question, and a terminal with a row of keys above the keyboard."></p>

### Every chat, one click away

The **Chats** tab lists every Claude Code chat you have had, on this Mac and on your servers, newest first. Search by
title, folder or anything that was said. One click continues a chat in its own folder, and if it is already open, you
go there instead.

### Servers without the worry

Your machines come straight from `~/.ssh/config`, the ones you use most on top. One click connects. Say yes once, and
the work on a machine keeps running when you disconnect: Linger reconnects by itself and keeps the last screen in
view meanwhile. Paste a screenshot or drop a file into a Claude chat on a server (⌃V), and it arrives there. When a
machine is slow, the top line says why: "grep keeps the disk busy", or "Slow connection, 820 ms".

### Databases you can read and change

The **Databases** tab shows your Postgres databases. Click a table to see its rows. Sort them, filter them, follow a
link to the row it names, or open a row with its JSON laid out. Change values right in the grid: nothing reaches the
server until you press **⌘S**, and then all of it goes, or nothing. Anything called prod is red and read-only. Adding a
database takes a pasted address, a `psql` command or the lines of a `.env` file.

<p align="center"><img src="docs/pictures/databases.jpg" alt="The Databases tab: the rows of a users table, with one changed value tinted and a bar at the bottom that counts the changes waiting for ⌘S."></p>

### A quick terminal over any app

**⌃⌥Space** drops a terminal over whatever you are doing. Esc throws it away, and anything still running moves into
your list instead of being stopped.

### Suggestions from what you really type

Grey text after the cursor, from what you ran before in this folder, your machines, branches, files, npm scripts and
the flags of everyday commands. Tab takes it. Lines that look like they hold a secret are never kept or suggested.

### Quick, light, easy on the eyes

A native Mac app, written in Swift. Program output reaches the screen in 18 ms, where Apple's Terminal needs 52 ms.
Five calm themes (Dusk, Day, Moss, Ink and Sand) that can follow your Mac's light and dark mode, with text held to a
contrast of at least 7:1.

### Private

No account, no sign-in, no tracking. Nothing leaves your Mac except the SSH and database connections you open
yourself and, once you turn it on, the link to your own iPhone. Your `.zshrc` and `.bashrc` are read as always and
never changed.

## Supported devices

| | |
|---|---|
| **Mac** | macOS 14 Sonoma or later. Apple silicon and Intel, one app for both. |
| **iPhone** | iOS 16.4 or later. Linger goes on the Home Screen from Safari, no App Store needed. |
| **iPad** | Should work like on the iPhone, but hasn't been tried yet. |
| **Android** | Not yet. |
| **Servers** | Anything you can reach with `ssh`. Keeping work running after you disconnect needs Linux, on x86-64 or ARM64. |
| **Shells** | zsh and bash. |
| **Coding agent** | Claude Code. Every other program runs as in any terminal, without the alerts. |
| **Databases** | PostgreSQL, through `psql` on the Mac (`brew install libpq`). |
| **Phone link** | Tailscale, free for personal use. |

## Get it

**Download.**

1. Download [Linger.pkg](https://github.com/Deepakvrma14/linger/releases/latest/download/Linger.pkg) and open it.
2. macOS says it can't check the file, because Linger isn't registered with Apple, which costs a yearly fee. Click
   **Done**, open **System Settings › Privacy & Security**, scroll down, and click **Open Anyway**. Only this once.
3. Follow the installer. Linger is then in your Applications folder.

**Build it yourself.** This needs only Apple's Command Line Tools, no Xcode, and nothing else from the internet:

```sh
xcode-select --install          # once, if this Mac doesn't have them yet
git clone https://github.com/Deepakvrma14/linger.git && cd linger
scripts/build.sh                # makes .build/Linger.app, in about two minutes
scripts/install.sh              # puts it into Applications and starts it
```

## On your iPhone

### Once: Tailscale

Tailscale turns your own devices into a private network, so the phone can reach the Mac from anywhere while nobody
else can. Its personal plan is free.

1. On the iPhone, install **Tailscale** from the App Store and sign in.
2. On the Mac, install it with [Homebrew](https://brew.sh): `brew install tailscale`. There is nothing to start:
   Linger runs its own copy while phone access is on, and asks you to sign in with the same account as on the phone.
3. In [Tailscale's admin console](https://login.tailscale.com/admin/dns), under **DNS**, turn on **MagicDNS** and
   **HTTPS Certificates**. If one is missing, Linger's iPhone page says which, with a button that leads there.
4. Under **Access controls**, let your devices reach the Mac on port 443 only, as described
   [below](#keep-the-rest-of-the-mac-closed).

### Pair your iPhone

1. In Linger, choose **Linger › iPhone…** and turn it on. Wait until it says **Ready** and shows a code.
2. Point the iPhone's camera at the code and open the link in Safari.
3. Tap **Share › Add to Home Screen**, and open Linger from your Home Screen.
4. Type the six-digit code shown on the Mac, then tap **Use Face ID**.
5. Turn on notifications, to hear when a chat needs you.

The top of the phone says **In sync with your Mac**, or why not: the phone is offline, the Mac is asleep, or Linger was
closed. While a phone is paired and the Mac is charging, the Mac doesn't go to sleep by itself, though closing the lid
still puts it to sleep. **Remove** on the Mac's iPhone page ends a phone's access at once.

#### Keep the rest of the Mac closed

Linger's Tailscale runs without administrator rights, and in that mode it passes any port of the Mac's Tailscale
address on to the Mac itself. So allow only port 443, which leads to Linger and nothing else. If you use Tailscale
just for Linger, open **Access controls** and change the rule

```json
{"src": ["*"], "dst": ["*"], "ip": ["*"]}
```

to

```json
{"src": ["*"], "dst": ["*"], "ip": ["tcp:443"]}
```

In an older policy file the rule reads `"dst": ["*:*"]`; make that `"dst": ["*:443"]`. If you use Tailscale for more,
give the Mac's Linger device a [tag](https://tailscale.com/kb/1068/tags) and allow only `tcp:443` to that tag.

#### If something doesn't work

- **The phone says the server can't be found.** Some Wi-Fi networks make the iPhone ask other DNS servers first. In the
  admin console, under **DNS**, add a global nameserver such as Cloudflare and turn on **Override DNS servers**.
- **Face ID isn't offered.** It needs Passwords (iCloud Keychain) on the iPhone. Without it, tap **Not Now**: the key
  the phone got when it was paired still guards it.
- **The link stops working after some months.** Tailscale signs devices out after 180 days. In the admin console, open
  **Machines**, click **…** next to the Mac named linger and choose **Disable key expiry**. Do the same for the iPhone.

## Make it yours with Claude Code

Linger is plain Swift with tests for nearly everything it does, so Claude Code can change it safely for you. Paste
one of these into Claude Code:

**Change anything you like**

```text
Clone https://github.com/Deepakvrma14/linger into ~/Code/linger. Read README.md and docs/design.md, then ask me
what I would like Linger to do differently. Change only that, in Linger's style: plain words, nothing to configure,
and a test for every change. Run scripts/test.sh, and once every test passes, install it with scripts/install.sh.
```

**Bring your databases**

```text
Find the database addresses in the .env files of my projects in ~/Code and write them into
~/.config/linger/databases.conf, in the format of Linger's README: one block each, named dev, staging and prod
where that is clear. Show me the list before you write anything, and never print a password.
```

If you'd rather Claude Code didn't read your `.env` files, open the Databases tab (⇧⌘D), choose
**Add a Database** and paste their lines there yourself, one database at a time.

**Set up the iPhone**

```text
Help me set up phone access for Linger, the Mac terminal. Install Tailscale with Homebrew if it is missing, then
walk me through the steps under "On your iPhone" in https://github.com/Deepakvrma14/linger one at a time, and check
each one with me before going on.
```

## Keys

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

**Machines** come from `~/.ssh/config`, which is only read. One that is added there appears by itself, at the top and
marked as new until it is opened. The round arrow next to Connect reads the file again. On the first visit, Linger asks
whether it may keep work running there. A yes puts a small program into `~/.linger` on that machine, and Settings can
remove it again. Files and pictures that you drop on a terminal there, or paste with ⌘V, are copied to
`~/.linger/files`, and their path is typed for you.

## Databases

The Databases tab (⇧⌘D) shows what is in your Postgres databases. **Add a Database** takes a pasted address, a `psql`
command or the lines of a `.env` file, and can go through one of your machines. What is called prod is read-only, in
red. If a server has several databases, the menu above the tables leads from one to the other.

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

They are kept in one file, `~/.config/linger/databases.conf`, which you can also write yourself:

```ini
# Goes through warehouse-dev, a machine from ~/.ssh/config.
[staging]
host = db.example.com
user = app
password = …
database = shop
via = warehouse-dev

# Read-only, because of its name.
[prod]
url = postgres://reader@db.example.com/shop
```

`careful = yes` makes any block read-only, `careful = no` lifts that. Without `database`, a block stands for every
database on that server. It needs `psql` on this Mac (`brew install libpq`).

## What it keeps

| Where | What |
|---|---|
| `~/.linger` | The running terminals and the connections to machines |
| `~/Library/Application Support/Linger` | The list of terminals, settings, commands for the suggestions, SQL you ran, what commands printed (30 days), pasted pictures (30 days), the iPhones that may come in (`phones.json`) and Tailscale's own files |
| `~/.config/linger/databases.conf` | Your databases |

Only you can read these files, and nothing is sent anywhere, except to your own iPhone while phone access is on. Lines
that look like they hold a password are left out, and so is everything a database answers.

Phone access is the one part of Linger that can be reached from outside. How it is guarded, and how to report a
problem: [SECURITY.md](SECURITY.md).

## Building it

| To | Run |
|---|---|
| Run the tests | `scripts/test.sh` |
| Build the app | `scripts/build.sh` |
| Build it and make the installer in `package/` | `scripts/package.sh` |
| Put the built app in Applications and start it | `scripts/install.sh` |
| Try changes in a separate copy with its own files | `scripts/test-copy.sh <folder>`, then `open -n --env LINGER_HOME=<folder>/home "<folder>/Linger Test.app"` |
| Draw the icon again | `swift scripts/icon.swift` |

Why Linger is the way it is, and how each part works: [docs/design.md](docs/design.md). How to help:
[CONTRIBUTING.md](CONTRIBUTING.md).

### Where things are

- `Sources/LingerCore`: everything that can be tested without a screen. What a terminal is doing (`Activity`, `Shell`,
  what a chat is asking), who needs you (`Attention`), names and the saved list (`Terminal`, `Workspace`), suggestions
  (`Suggest`, `CommandLog`, `CommandGuide`), machines (`Machines`, `MachineScript`, `Pulse`), databases (`Databases`,
  `Catalog`, `Look` for what is shown as SQL, `RowChange` and `Waiting` for what isn't saved yet, `SQLText`,
  `SQLSuggest`, `Values`), the iPhone (`PhoneProtocol`, `Pairing`), chats, kept output, themes.
- `Sources/Linger`: the app. `Model` joins it all up, `TerminalController` runs one terminal, `MainWindow` holds the
  sidebar, the top line and the panes. For databases: `Browser` is what one of them shows, `Postgres` talks to the
  server, `BrowserView`, `Grid` and `SQLField` draw it. For the iPhone: `PhoneHub` keeps the phones in step,
  `PhoneServer` talks to them, `PhoneAccess` runs Tailscale.
- `Resources/phone`: the app on the iPhone, a web page that Linger serves itself.
- `Resources/shell`: what is loaded into your shell so Linger knows the folder and the running command.
- `Vendor/SwiftTerm`: the engine that draws terminals ([changes](Vendor/SwiftTerm/CHANGES.md)). `Vendor/zmx`: the
  small program that keeps shells running, for macOS and Linux.

Debug builds can be driven by tests: start one with `LINGER_CONTROL=<socket>` and see `Sources/Linger/Control.swift`.

## Thanks

- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) by Miguel de Icaza draws the terminals.
- [zmx](https://github.com/neurosnap/zmx) by Eric Bower keeps the shells running.
- [xterm.js](https://xtermjs.org) shows the terminals on the iPhone.
- [Tailscale](https://tailscale.com) connects the Mac and the phone.

All three that come with Linger have the MIT licence. Claude Code is made by Anthropic and Tailscale by Tailscale Inc.;
Linger isn't connected with either.

## Licence

MIT, see [LICENSE](LICENSE).
