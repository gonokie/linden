# Contributing to Linden

Thanks for helping. Linden moves people's files, so every change is held to
a high bar for safety and privacy. This page explains how to get a change
merged.

## Before you start

- Read [docs/OBJECTIVES.md](docs/OBJECTIVES.md). It wins over everything
  else, including this page. In short, Linden is:
  - **free, completely**: no paid tier, license keys, quotas or "Pro" code;
  - **private**: files are read and the AI runs on the Mac, and no network
    connection is made;
  - **safe**: preview first, record everything, Undo, never overwrite.
- For anything bigger than a small fix, open an issue first (or comment on
  an existing one), so we can agree on the approach before you write it.
- **Security problems don't go in public issues.** See [SECURITY.md](SECURITY.md).
- Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## Setting up

You need macOS 26 or later and Xcode 26 (Swift 6.2 or later).

```sh
git clone https://github.com/gonokie/linden.git
cd linden
swift build
swift test
swift run LindenApp
```

While developing, point Linden at a scratch data folder so your real
settings and history stay untouched:

```sh
LINDEN_DATA_DIR=/tmp/linden-dev swift run LindenApp
```

## Where code goes

| Folder | What it holds |
| --- | --- |
| `Sources/LindenCore` | All logic: rules, planning, moving files, history, AI suggestions. No SwiftUI or AppKit. Everything here is tested. |
| `Sources/LindenApp` | The SwiftUI app. Keep it thin: it calls into LindenCore. |
| `Sources/linden` | The command-line tool. Also thin. |
| `Tests/LindenCoreTests` | Tests, using Swift Testing. |
| `docs/` | Objectives, threat model, third-party code. |

If you're adding logic to the app or the CLI, it probably belongs in
LindenCore, where it can be tested.

## How we work

1. **Test first.** Write a test that fails, see it fail, then write the code
   that makes it pass. A bug fix comes with a test that reproduces the bug.
2. **Treat input as hostile.** File names, file contents and model output
   are untrusted. Test odd names, links, files that vanish or change midway,
   and model answers that try to escape the chosen folder.
3. **Tests use a fresh temporary folder** (`TempDir`), never real user
   folders, the real Trash, or `~/Library`.
4. **No new dependencies, entitlements or network access** without
   discussing it in an issue first. Each one must be justified in the PR.
5. **Every source file starts with the GPL header:**

   ```swift
   // Linden — open-source file organizer for macOS
   // Copyright (C) 2026 Linden contributors
   // SPDX-License-Identifier: GPL-3.0-or-later
   ```

   Code reused from another GPL project (such as Forel) follows
   "Reusing code from Forel" in [docs/OBJECTIVES.md](docs/OBJECTIVES.md)
   and is listed in [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md).
6. **Keep personal data out of issues, PRs and tests.** Use made-up file
   and folder names, never names from your own Downloads.

## Checking your change

Run everything CI runs before you push:

```sh
scripts/check.sh
```

It runs:

- a build with warnings treated as errors;
- the tests, with LindenCore line coverage of at least 85%;
- a check that at least 80% of the LindenCore lines your change adds are
  tested;
- the tests again under the thread and address sanitizers;
- a release build;
- SwiftLint (a pinned version, downloaded and checksum-verified);
- `scripts/policy.sh`, the project rules: GPL headers, no networking, no UI
  imports in LindenCore, no paid-feature code.

CI also runs CodeQL security analysis, an unused-code check (Periphery) and
a duplicate-code check (jscpd, under 3%). All of these must pass before a PR
can merge.

To also test against the real on-device model (needs Apple Intelligence):

```sh
LINDEN_LIVE_MODEL_TESTS=1 swift test --filter AppleIntelligence
```

## Pull requests

- Branch from `main`. Name the branch after what it does, for example
  `fix/unreadable-files` or `feature/history-retention`.
- Keep a PR to one topic. Several small related fixes can share a PR, with
  one commit each.
- In the description, say what changed and why, how you tested it, and
  which issue it closes (`Closes #123`).
- Commits must not contain `Co-Authored-By` lines or AI-attribution lines.
  CI rejects them.
- `main` is protected: every change goes through a PR, the branch must be up
  to date with `main`, all checks must pass and all review conversations
  must be resolved. PRs are squash-merged.

## Issues and labels

Each issue gets one type label and one area label:

- type: `bug` or `enhancement`;
- area: `area: ai`, `area: rules`, `area: app`, `area: cli`,
  `area: watching`, `area: history` or `area: ci`.

A good bug report says what you did, what you expected, and what happened
instead, with the Linden version and macOS version. Use made-up file names.

## License

By contributing, you agree that your contributions are licensed under the
GNU General Public License v3.0 or later, the same as Linden. See
[LICENSE](LICENSE).
