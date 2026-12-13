# Linden

**A free, open-source alternative to Hazel for macOS, with an AI that runs on
your Mac and never uploads your files.**

Linden watches the folders you choose, such as Downloads, and keeps them tidy.
Rules handle the things you know ("PDFs with *invoice* in the name go to
Invoices/2026"). For everything else, Apple's on-device model suggests a
folder, and nothing moves until you approve it.

<!-- Screenshot or short screen recording of the main window and the
     Suggestions page goes here: docs/images/linden.png -->

> **Linden is young.** Every change it makes is recorded and can be undone,
> but try it first on a folder you have a backup of, and
> [report anything odd](https://github.com/gonokie/linden/issues).

## What it does

- **Rules you can read.** Match files by name, extension, kind, size or date,
  then move them into folders such as `Invoices/{year}/{month}`, or move them
  to the Trash. The first matching rule wins.
- **Preview first.** See exactly what the rules would do before anything
  happens.
- **Watches for you.** New files are organized once they've finished
  downloading. Files still being written are never touched.
- **AI suggestions for the rest.** For files no rule matches, the on-device
  model reads the name, the text inside (including text in pictures and
  scans) and where the file was downloaded from, and suggests one of your
  existing folders or a new one. Files of a kind that belongs together, such
  as CVs, invoices, payslips or tickets, go to the same folder.
- **Every change can be undone.** Linden keeps a history of every move and
  every file sent to the Trash, and never overwrites a file.
- **A real Mac app,** with a menu bar item and a `linden` command-line tool
  for scripts.

## Why Linden

- **Free, completely.** No Pro tier, no trial, no quotas, no license keys.
- **Private.** Reading files, text recognition and the AI all run on your
  Mac. Linden makes no network connections, and file names and contents never
  leave the device.
- **Safe by design.** Every destination is checked to stay inside the folder
  you chose; links, app bundles and files that changed since the preview are
  refused. See [docs/THREAT_MODEL.md](docs/THREAT_MODEL.md).
- **Open source,** under the GPL. Read the code, change it, and help build
  it.

## Requirements

- macOS 26 or later.
- AI suggestions need a Mac with Apple Intelligence turned on. Rules, Preview,
  watching and Undo work on any Mac that runs macOS 26.

## Getting Linden

Download the latest `Linden-<version>.dmg` from
[Releases](https://github.com/gonokie/linden/releases/latest), open it, and
drag Linden to Applications. Each release is signed with a Developer ID and
notarized by Apple, and comes with its SHA-256 checksum:

```sh
shasum -a 256 -c Linden-0.1.0.dmg.sha256
```

The `linden` command-line tool is inside the app. To use it from Terminal:

```sh
sudo mkdir -p /usr/local/bin
sudo ln -sf /Applications/Linden.app/Contents/Helpers/linden /usr/local/bin/linden
```

To build from source instead, see below.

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

Contributions are welcome. Issues labelled
[good first issue](https://github.com/gonokie/linden/labels/good%20first%20issue)
are a good place to start. See [CONTRIBUTING.md](CONTRIBUTING.md). In short:
tests come first, and [docs/OBJECTIVES.md](docs/OBJECTIVES.md) wins over
everything else.

Security issues: see [SECURITY.md](SECURITY.md).

## License

GPL-3.0-or-later. See [LICENSE](LICENSE). Code adapted from other projects
is listed in [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md).
