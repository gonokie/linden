# Linden — notes for AI coding agents

Read `docs/OBJECTIVES.md` before any change. It sets the rules that win over
everything else: everything free (no Pro, licensing, or quota code), on-device
and private, a full windowed app, test-driven, secure by default.

## Layout

- `Sources/LindenCore` — all logic (rules, planning, file actions, AI
  validation). No SwiftUI/AppKit imports. Everything here is unit-tested.
- `Sources/LindenApp` — SwiftUI app: main window plus menu bar extra. Thin.
- `Sources/linden` — command-line tool. Thin.
- `Tests/LindenCoreTests` — Swift Testing tests.

## Workflow

- Test first: add a failing test, see it fail, then write the code.
- `scripts/check.sh` must pass before pushing: strict build, tests with a
  coverage floor (LindenCore at least 85%), thread and address sanitizers,
  release build, pinned SwiftLint, and `scripts/policy.sh` (GPL headers, no
  networking, no UI in LindenCore, nothing paid), and at least 80% of the
  LindenCore lines a change adds must be tested. CI runs the same steps, plus
  CodeQL, unused code (Periphery), duplicate code under 3% (jscpd), and a
  check that PR commits carry no co-author or AI lines.
- Work goes through pull requests; every PR must pass CI before merging.
- File-system tests use a fresh temporary directory, never real user folders.
- When reusing Forel code, follow "Reusing code from Forel" in
  `docs/OBJECTIVES.md` (strip Pro gating, keep GPL notices, record it in
  `docs/THIRD_PARTY.md`).
- Ask before committing, pushing, or adding dependencies or entitlements.

## Commits

- Commits are authored and pushed as the maintainer only. Never add
  `Co-Authored-By` or any AI attribution line to commits or PR descriptions.
