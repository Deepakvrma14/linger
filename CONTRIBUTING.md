# Helping with Linger

Thank you for wanting to help. A few things keep Linger the way it is:

- **Plain words.** Everything on screen says what it does in everyday language. No jargon, and no settings files to
  learn: if one choice works well for everyone, Linger makes it.
- **Nothing gets lost.** No change may end a running terminal, lose a session or drop a message someone wrote.
- **Quick.** No change may add lag that you can see or feel, in typing or in output.
- **A test for every change.** A fix comes with a test that failed before it.
- **Small steps.** One change per pull request, with a sentence on why.

## Building and testing

You need macOS 14 or later and Apple's Command Line Tools with Swift 6.2 (`xcode-select --install`). Xcode isn't
needed, and nothing is downloaded while building.

```sh
scripts/test.sh       # every test, about eight minutes
scripts/build.sh      # .build/Linger.app
scripts/install.sh    # into Applications, and start it
```

`scripts/test-copy.sh <folder>` makes a copy with its own files, so you can try a change next to the Linger you use.

## Where to start

- [docs/design.md](docs/design.md) explains why each part works the way it does.
- The README lists where things are in the code.
- Linger's own changes to SwiftTerm are listed in [Vendor/SwiftTerm/CHANGES.md](Vendor/SwiftTerm/CHANGES.md).

## Reporting a bug

Use the issue form. Say which Mac and macOS you have, which Linger (**Linger › About Linger**), what happened and what
you expected. Never paste passwords, database addresses or the names of your servers.

Security problems go to the **Security** tab instead, see [SECURITY.md](SECURITY.md).
