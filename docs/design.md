# Linger: design

Approved by its user in chat on 17 December 2026 ("just start working on that terminal and make it extremely thoughtfully designed, just as per my use case"). This file records what was agreed and the choices left to the builder.

## Why

One person keeps about 14 terminals open on a MacBook. Half run AI chats that write code, some are SSH sessions to a fleet of 23 machines, the rest run dev servers and git. Three things hurt:

1. They can't tell which terminal is which, or which chat is waiting for an answer.
2. When the Mac goes offline, SSH drops and the work on the machine stops.
3. The alternatives were tried and disliked: Warp for clutter and AI features, Ghostty for lag and for "many things I didn't even understand".

**Promise:** nothing you start gets lost, and you never hunt for the terminal that needs you.

## Goals

- One window. Every terminal has a real name, its place and what it is doing right now.
- Work survives closing the window, quitting, losing the network and, as far as possible, a restart.
- When any chat needs you, the top of the terminal you are in says so, with the answer buttons right there.
- A quick terminal one shortcut or click away that vanishes unless you keep it.
- SSH in one click, ranked by what is really used. Typing `ssh name` works as always, but the session no longer dies.
- Autocomplete for everyday commands, local and on machines.
- Past chats and Postgres databases one click away.
- At least as quick as Apple's Terminal. Easy on the eyes for long hours.
- The same terminals and chats on your iPhone, from anywhere, in step with the Mac.

**Not goals:** AI features, accounts, sync through a cloud, plug-ins, Windows or Linux apps, publishing.

**Would make it a failure:** settings files one has to learn, jargon in the interface, visible lag, losing a session, touching the person's own dotfiles, sending anything anywhere but to their own iPhone, and that only when they ask for it.

## Approaches considered

| | Trade-off |
|---|---|
| Wrap Apple's Terminal or tmux | Quick to make, but no control over the top line, names or answers |
| Own app on Ghostty's library | Very capable. Here: 40 ms typing delay, 95 MB, no event for the status messages of a chat |
| **Own app on SwiftTerm (chosen)** | 35 ms, 43 MB, faster on the output of a chat, understands its status messages, plain Swift, bundled so it builds offline. Program output reaches the screen in 18 ms; Apple's Terminal needs 52 ms |

Keeping sessions alive: tmux replays its own drawing and eats features; a home-made keeper is risky. **`zmx`** (MIT, one static file) passes everything through and replays the full history when reopened. Measured: back in about 10 ms here, 0.5 s over SSH.

## How it works

**Local terminal.** The app runs `zmx attach <id>` in a pseudo terminal. The shell lives in zmx's own process, so it doesn't care whether the app is open.

**Machine terminal.** The app runs `ssh` itself and attaches to a zmx session on the machine. It never wraps SSH in a local zmx (unsupported there). When the connection drops, it reconnects by itself: at once after wake or a network change, otherwise after 1, 2, 4, 8, then every 15 seconds. The last screen stays visible meanwhile, and the top line says what is going on. Keys pressed then go nowhere: they would all arrive at once when it is back, in whatever is open there by then. A line can still be lined up (⌘L) and is sent when the machine is back. A connection can be dead for up to 19 seconds before ssh notices; a message that went off in that time, without anything coming back, returns to the composer, and the top line says that it may not have arrived. It isn't sent again by itself, because a command must never run twice. After a silent loss (a closed lid, another Wi-Fi), the machine doesn't notice for minutes or hours that nobody is watching any more, and zmx listens only to the view in charge: it leaves out Control-C, Escape and the arrow keys of any other until a letter comes. So before going back, whoever still watches is sent away, and only when that is over does the new view connect. A helper that doesn't answer for 20 seconds is tried again later.

- First time on a machine without the helper: you are connected normally, and the top line asks "Keep work on NAME running when you disconnect?" Nothing is put there without a yes. The helper lives in `~/.linger` on the machine and can be removed from Settings. Files someone dropped on a terminal there stay in `~/.linger/files`.
- All terminals and side jobs for a machine share one connection (own control socket), so the second terminal opens at once.
- **Why it is slow.** While a machine's terminal is in front, a small script stays open there, over the connection that exists anyway. Every five seconds it gets one line and answers with how much of the last ten seconds programs had to wait for the disk, the processor and the memory (`/proc/pressure`). That starts nothing new there and takes one trip, so the same answer also tells how far away the machine is. Only when something is wrong does it look for the program behind it, and whether a chat has started that. The top line then says "Slow: grep keeps the disk busy", "Slow connection, 820 ms" or "No answer right now", and nothing at all otherwise. It never makes a connection of its own, only reads, and ends when you look elsewhere. Asked for after a chat's search had read a whole disk for a minute and a half, and nothing said so.
- Typing `ssh name` in a local terminal opens it as a lasting terminal. Any other use (`-L`, `-N`, a command, scripts) goes straight through to the real ssh.

**Shell hooks** (own files, loaded through `ZDOTDIR` for zsh and an rc file for bash) report the folder, when a command starts and ends, and where the typed text begins. The person's dotfiles are read as usual and never changed. A one-time token in the messages stops printed files from faking them. `sudo -s` gets the same hooks, because that is where most work on the machines happens.

**What a terminal is doing**, first source that knows: a chat's own status messages (OSC 7501); reading the visible dialog on screen; the shell hooks; the running process.

**A prompt after a resize.** bash paints its prompt again from the row where it believes the prompt starts, and it is often wrong when the prompt was wider than the terminal. Elsewhere that leaves pieces of old prompts behind, or paints over the output above. The engine knows the right row from the prompt's own mark and paints there.

**Answers** are the same keys you would press. Right before sending one, the screen is read again; if the question has changed, nothing is sent.

## What you see

```
┌ ● ● ●                  ┬──────────────────────────────────────────────┐
│ Terminals Chats Databases│ Fix login redirect   ~/Code/shop   main   ⊞ + │ <- top line
│ This Mac             + ├──────────────────────────────────────────────┤
│ ◐ Fix login redirect   │                                              │
│   shop: editing auth.ts│                                              │
│ ● Brochure page        │               the terminal                   │
│   asks: Deploy now?    │                                              │
│ warehouse-dev        + │                                              │
│ ○ shop-backend-go      │                                              │
│ Connect                │                                              │
│   reports-dev          │                                              │
└────────────────────────┴──────────────────────────────────────────────┘
```

**Top line** (40 pt, never changes height, so the terminal never jumps):
1. Calm: name, folder, branch or machine.
2. Another chat needs you: turns amber. Who, the question, up to four answers, Open, and "1 of 3" when several wait. A click on a long question unfolds it over the terminal.
3. Another chat finished: a quiet green line for 12 seconds with Open and Reply.
4. Something about this terminal: reconnecting, helper question, "this Mac was restarted, resume the chat?".

**Amber means one thing in the whole app: someone is waiting for you.** Everything else stays calm. That is the one bold element.

**Sidebar.** Grouped by place, steady order (drag to change), always two lines per row. Line 1 is the name: your own name, else the chat's topic, else the folder. It doesn't change with what runs, so eyes can learn it; two in one place never share a name ("shop", "shop 2"). Line 2 is a short sentence: "npx vite, 12m", "shop: editing auth.ts", "asks: Deploy now?", "git pull, 5m ago". Marks differ in shape and colour. Below, the machines you use most.

**Keys:** ⌘T new here, ⌘N new at home, ⌘K go anywhere, ⌘J next that needs you (then back), ⌘1–9, ⌘D side by side, ⌘W close, ⌘⇧T reopen, ⌘F find, ⌘⇧F find everywhere, ⌘L line up a message, ⌘E overview, ⌃⌥Space quick terminal. All are in the menus.

**Full screen.** The Mac would slide its bar with the window buttons over the top line whenever the pointer touches the edge, right when someone reaches for an answer. So that bar stays away, and a button in the corner leaves full screen.

**Production** is red everywhere: databases called prod, and machines whose name says so.

**Messages.** Whom a message is for is settled with its first letter. Words begun for a chat never go to a shell: should it close in between, they wait for the next chat, and the composer says so. A half-written message is kept with its terminal, also when the app ends.

**Closing.** Window or quit: everything keeps running, and the menu says so. The one thing that would end is an ordinary login on a machine without the helper, so quitting asks about that. A single terminal: closes at once at an empty prompt, asks when something is running. ⌘⇧T opens it again in its place and folder, with its name, its chat, the messages that were lined up and the one that was being written. ⌘W closes what is in front: the marked one in the overview, or whatever else lies over the terminals. What it had printed is in ⌘⇧F.

**Quick terminal.** Drops in over any app. Esc at an empty prompt or ⌘W throws it away, but what still runs moves into the list instead. The x throws it away in any case, and asks first when something would be stopped. "Keep" turns it into a normal one. Clicking elsewhere hides it; an idle one is thrown away after ten minutes.

**Finding.** ⌘F opens a small bar that begins at the newest match, because that is what someone has just seen go by. Return goes to older ones, ⇧Return back. All matches are tinted and the current one is strong.

**Overview.** Every terminal with its last lines. The arrow keys move, Return opens.

**Suggestions.** Grey text after the cursor plus a small list. Tab or → takes the grey text, ↓ enters the list, ↑ stays shell history, Esc hides it. Sources: what was run before (this folder first), machines, branches, folders and files, npm scripts, services, flags of everyday commands, typing slips (`--reusme`). Lines that look like they hold a secret are never stored or suggested.

**Chats.** Every past conversation, here and on machines, searchable, one click resumes it in its folder. If it is already open, you go there instead.

**Databases.** Click one and its tables are listed, click a table and its rows are there. Everything is made for looking first:

- *One line says what you see.* Every click writes the SQL for it into the line above the rows. Change it, press Return, and the answer lands in the same place. Suggestions know the tables, columns and the values a column has. ↑ brings back earlier statements. If one only narrows or sorts a table, it stays a table, with its filters as chips.
- *The grid is drawn, not assembled,* so it stays quick with many columns. 200 rows at a time, more as you scroll. The name on top sorts. Short repeated values (status, plan) get a quiet colour, green and red only for words that mean good and bad. A linked id has an arrow that leads to its row. Space opens everything in a row, with JSON laid out, and the rows elsewhere that name it.
- *A change waits until you save it.* What you have changed is tinted, rows that will go are struck through, and nothing reaches the server before ⌘S. Meanwhile the line on top shows the SQL of the latest change, a bar at the bottom counts them, and the rows don't move. Esc takes them back one after the other.
- *They are one list* (`Waiting`), whatever table they are in. So looking elsewhere, sorting, running something or writing in the line changes nothing about them. The bar says where they are, and *Show It* leads to those that aren't on screen. Esc only takes back what is, *Take All Back* all of it. They belong to the database they were made in, also when the file says something else by now. A new password in the form leaves them alone; another host or database there asks first. Quitting asks about them.
- *The line is where they can be put right.* ⌘S saves what the line says about them, so a value that is written differently there is the one that counts. It never runs anything else, and it never passes for it either: when something that changes data stands there and it isn't one of them, ⌘S says so and does nothing, and Return runs it. Only someone who has changed a row since they wrote that means the row. Return also keeps what has been put right next to it. An earlier statement that ↑ brings back is run as it is.
- *A date means the day that was on screen.* What waits is saved under the settings it was made with, also in someone's own transaction and when the server has been set differently since; their own settings are as they were afterwards. When dates are written differently by now and the line says another day than what waits, nobody can tell which one is meant: ⌘S and Return say so, and so does going elsewhere, which leaves what waits as it was.
- *Saving is all or nothing.* First every row is read once more and held: what is going to be changed in it, or all of it when it is going to be deleted. If someone has changed that meanwhile, nothing is saved and the bar above the rows says what it is now, for all of these rows at once. Then everything goes in one step, in the order in which it can work: who names a row goes before that row, and a value that may exist once is free before someone else gets it. Rows that name each other go at the same moment. Each statement has to hit exactly one row, found by its primary key. *Put Back* undoes what was just saved, as carefully. Only deleted rows can't be put back.
- *Nothing goes along unseen.* A link between tables or a trigger can delete more than what was chosen. The server counts that while it happens, also what only happens at the very end, so before anything is kept, Linger says how many rows in which tables. *Put Back* does the same. Where the server doesn't count, Linger says that nobody knows.
- *A question is a part of the message that asks it.* Saving again is the yes, Esc the no, and it is about exactly what the message said: these rows and columns, with what the line and the cells want there by the time of the answer. What has been taken out since isn't done, what has been put right counts, and everything else goes on waiting. When others change something once more after the yes, it is asked about again. That message says that they keep changing it, in how many rows something is going to happen, and which columns it is about, and the yes to that is about whatever is in them by then. It counts for as long as someone goes on answering; whoever saves some time later is asked anew. Whatever takes the message away takes the question along. It has to have been in view for a moment, so pressing twice in a row isn't an answer. All of it can be read, however small the window is, and it names no more rows than someone can take in at once; the others come after that.
- *What you wrote yourself only runs when you press Return,* once, however long the key is held. Without a `where`, an `update` or `delete` asks first. If the connection breaks off at the wrong moment, it says that nobody knows whether it was done, instead of guessing or trying again.
- *Production can only be looked at.* Nothing is offered there, and the server itself refuses (`default_transaction_read_only`, and each of your own statements in a read-only transaction).
- *A server is one entry, whatever it holds.* If there are several databases on it, the menu above the tables lists them, with their size and those you used last on top. It opens where you were.
- *The same table elsewhere.* Going from dev to staging keeps the database, the table, its filters and its order, as far as they exist there.
- `psql` stays one click away, for everything else.

One file, `~/.config/linger/databases.conf`, has a block for each. Nobody has to write it: the form takes a pasted address, a `psql` command or the lines of a `.env` file. Changing one there leaves the rest of the file as it was. `via = machine` goes through SSH. Without `database`, it stands for all of them on that server. What is called prod, the block or the database in it, is red and read-only, and so is a block marked `careful = yes`. `careful = no` lifts that. In `psql` you can allow changes; Linger asks the database itself whether it is read-only, because the address of a connection pool can refuse that, and then the top line says that changes are possible. Your own `~/.psqlrc` is read as always.

Linger talks to the server through Postgres' own library, the one that comes with `psql`. One connection for what you see and one for counting and suggestions, both closed after ten quiet minutes. Kept are the last table, what was used recently and the statements you ran, without those that hold a password. What a database answers is never stored.

**Copying.** A chat takes the mouse in its full-screen view and copies what you drag over. On a machine it can't reach this Mac's clipboard and asks the terminal to do it (OSC 52). Apple's Terminal ignores that; here it works, and the top line says "Copied".

**Also:** lined-up messages sent when the chat is done or the machine is back; `localhost` links on a machine opened here through a tunnel; files and screenshots dropped on a machine terminal or pasted into it are uploaded and their path pasted, also with ⌃V in a chat, which could only ever find the machine's own empty clipboard (what is typed while they are on their way waits behind them, for three seconds at most); search through everything seen in the last 30 days (stored only here, readable only by you, can be switched off).

## On the iPhone

The phone shows what the Mac shows, at the same time: the list, what each terminal is doing, the questions chats are asking. It can open a terminal on the Mac or on a machine, close one (asking first when something would stop), answer a question, and show any terminal and type into it. It is not a second copy: everything happens on the Mac, and the phone only looks and sends keys.

**How the phone gets here.** Tailscale connects the Mac and the phone directly, from any network, and only the person's own devices are in it. Linger runs Tailscale in a folder of its own (`~/Library/Application Support/Linger/Tailscale`) while phone access is on, in userspace mode, so it needs no system extension and no password. Tailscale's `serve` gives the Mac an https address that leads to Linger and to nothing else; Linger itself listens on this Mac only (127.0.0.1:47319). The tailnet's access rule should allow only port 443 to the Mac, since userspace mode would forward any port to it.

**The app on the phone** is a web page served by Linger and put on the Home Screen: full screen, its own icon, notifications, and it updates itself with Linger. Nothing to install from a store, no Apple ID, nothing that runs out. It keeps itself on the phone, so that it opens even when the Mac can't be reached and says why: the phone is offline, the Mac went to sleep, Linger was closed, or the Mac can't be reached, with the time it was last in sync. Until the Mac is back, the last list is shown dimmed and nothing can be done.

**Getting in.** A six-digit code shown on the Mac (good for ten minutes, for one phone, five tries) pairs a phone. It then gets a random key, of which the Mac keeps only a hash. After that, Face ID: a passkey the phone made, of which the Mac keeps the public half, signs a fresh challenge each time the app is opened. A few minutes after leaving, it asks again. Only the page from the Mac's own address may connect, so that a website in the Mac's browser can't. Removing a phone on the Mac ends its access at once.

**A terminal on the phone** borrows the phone's size while the phone shows it, so that full-screen programs like a chat fit. Whoever types gets the size: typing or clicking on the Mac takes it back, typing on the phone takes it to the phone again. The phone's display is xterm.js; it gets an exact copy of the screen and then every byte of output, in order. Typing happens in a field below the terminal, with a row of keys for esc, tab, the arrows and the usual control keys.

**Notifications** come when a chat needs you or something has finished, but only while nobody is at the Mac and the app isn't open on the phone. They go through Apple's push service, sealed so that Apple can't read them (RFC 8291), signed with the Mac's own key (RFC 8292).

**Staying awake.** While phone access is on, a phone is paired and the Mac is charging, it doesn't go to sleep by itself. The screen still turns off, and closing the lid still puts it to sleep. Before it sleeps, the phone is told.

## Looks

System font for the interface (13 pt names, 11 pt details), SF Mono 13 pt with slightly open lines in terminals. Window, sidebar and terminal share one theme.

| | Dusk (default) | Day |
|---|---|---|
| terminal / sidebar | `#20242C` / `#191C23` | `#F6F7F9` / `#ECEEF2` |
| text / muted | `#D9DCE3` / `#8B92A1` | `#23272F` / `#626A78` |
| needs you | `#F2B84B` | `#B86E00` |
| working / done / error | `#7FB4E6` / `#7CC7A2` / `#E5776F` | `#2F6FB5` / `#2B7D57` / `#B9443C` |

More: Moss (green-grey), Ink (neutral, low glare), Sand (paper-like light). Can follow the Mac's light and dark. Tests hold text to 7:1 contrast and terminal colours to 4.5:1. No constant motion: the working mark is still.

## Constraints

macOS 14 or later, Apple silicon and Intel. Built with Apple's Command Line Tools only, offline. Ad-hoc signed. No accounts, no network use except the SSH and database connections the person opens, and, while phone access is on, Tailscale between this Mac and the person's own devices and Apple's push service for notifications that Apple can't read. Text from programs is untrusted: cleaned before it is shown outside the terminal. Programs may put text on the clipboard but never read it.
