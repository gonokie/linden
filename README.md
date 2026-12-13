# Linden

**A free, open-source file organizer for macOS, with on-device AI.**

Linden watches the folders you choose and keeps them tidy. You write rules
for the things you know ("PDFs with *invoice* in them go to Finance"), and an
on-device model suggests homes for everything else. Nothing leaves your Mac.

> Early development. Nothing is usable yet. See [docs/OBJECTIVES.md](docs/OBJECTIVES.md)
> for what we're building and the rules we hold ourselves to.

## Principles

- **Everything free.** No Pro tier, no quotas, no license keys.
- **Private.** Matching, OCR, and AI run on your Mac.
- **Safe.** Preview before acting, full history, Undo, Trash instead of delete.
- **AI that suggests, never acts.** For files no rule matches, Apple's
  on-device model suggests a folder, using what's already in your folders and
  where each file was downloaded from. While Linden watches, suggestions are
  prepared in the background and remembered, so they're ready when you look.
  Nothing moves until you approve it.
- **A real app.** A main window to manage folders, rules, and suggestions,
  plus a menu bar item and a `linden` command-line tool.

## Building

Requires macOS 26 or later and Xcode 26 (Swift 6.2+).

```sh
swift run LindenApp
scripts/check.sh   # everything CI runs: strict build, tests, pinned SwiftLint
LINDEN_LIVE_MODEL_TESTS=1 swift test --filter AppleIntelligence   # optional: also test against the real on-device model
```

Settings and history live in `~/Library/Application Support/Linden`. Set
`LINDEN_DATA_DIR=/some/folder` to use another folder while developing or
trying things out; the app and the `linden` tool both honour it.

`LINDEN_SNAPSHOT=/path/to/window.png swift run LindenApp` draws the main
window into that PNG and quits, which is handy for checking layouts without
screen-recording access. (Translucent sidebar materials may render blank.)

Try the command-line tool:

```sh
swift build
L=.build/debug/linden
$L dry-run ~/Downloads docs/examples/downloads.rules.json        # preview only, changes nothing
$L run ~/Downloads docs/examples/downloads.rules.json --yes      # do it, recording every change
$L watch ~/Downloads docs/examples/downloads.rules.json --yes    # keep organizing as files arrive (Ctrl-C stops)
$L suggest ~/Downloads docs/examples/downloads.rules.json        # Apple Intelligence ideas for unmatched files (changes nothing)
$L history                                                       # what changed
$L undo <entry-id>                                               # put one change back, if still safe
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). In short: tests come first, and
[docs/OBJECTIVES.md](docs/OBJECTIVES.md) wins over everything else.

Security issues: see [SECURITY.md](SECURITY.md).

## License

GPL-3.0-or-later. See [LICENSE](LICENSE). Code adapted from other projects
is listed in [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md).
