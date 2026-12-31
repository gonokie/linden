// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import LindenCore
import LindenModels

// Command-line companion to the app.
//   linden dry-run <folder> <rules.json>         show what the rules would do (changes nothing)
//   linden run <folder> <rules.json> --yes       do it, recording every change
//   linden watch <folder> <rules.json> --yes     keep doing it as files arrive (Ctrl-C to stop)
//   linden suggest <folder> <rules.json>         ask Apple Intelligence about unmatched files (changes nothing)
//   linden history [count]                       list recent changes
//   linden undo [--run] <id-or-prefix>          reverse one change, or a whole run with --run
//   linden check-name <root> <folder-name>       check a folder name against the safety rules
//
// History lives in ~/Library/Application Support/Linden/history.sqlite,
// or in $LINDEN_DATA_DIR if set (shared with the app).

let arguments = Array(CommandLine.arguments.dropFirst())

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(code)
}

func usage() -> Never {
    let text = """
    usage:
      linden dry-run <folder> <rules.json>
      linden run <folder> <rules.json> --yes
      linden watch <folder> <rules.json> --yes
      linden suggest <folder> <rules.json>
      linden history [count]
      linden undo [--run] <id-or-prefix>
      linden check-name <root-folder> <folder-name>

    """
    FileHandle.standardError.write(Data(text.utf8))
    exit(64)  // EX_USAGE
}

func expand(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
}

func openHistory() -> HistoryStore {
    do {
        return try HistoryStore(url: LindenModel.dataDirectory().appendingPathComponent("history.sqlite"))
    } catch {
        fail("cannot open history: \(error)")
    }
}

func makePlan(folder: String, rulesPath: String) -> (URL, Plan) {
    let root = expand(folder)
    do {
        let rules = try JSONDecoder().decode([Rule].self, from: Data(contentsOf: expand(rulesPath)))
        return (root.resolvingSymlinksInPath(), try DryRun.plan(root: root, rules: rules))
    } catch {
        fail(String(describing: error))
    }
}

func printPlan(_ plan: Plan) {
    for step in plan.steps {
        switch step.operation {
        case .move(let target):
            print("  move   \(step.source.lastPathComponent)  →  \(target.path)   [\(step.ruleName)]")
        case .trash:
            print("  trash  \(step.source.lastPathComponent)   [\(step.ruleName)]")
        }
    }
    for skip in plan.skipped where skip.reason != .noMatchingRule {
        print("  skip   \(skip.url.lastPathComponent)  (\(skip.reason.explanation))")
    }
    let unmatched = plan.skipped.filter { $0.reason == .noMatchingRule }.count
    print("\n\(plan.steps.count) planned, \(plan.skipped.count - unmatched) skipped, \(unmatched) not matched by any rule")
}

let timestamp: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter
}()

/// The first 8 characters of an id — unique enough in practice and accepted
/// by `undo`. This is what `run` and `watch` print next to each change.
func shortID(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

switch (arguments.first, arguments.count) {
case ("dry-run", 3):
    let (root, plan) = makePlan(folder: arguments[1], rulesPath: arguments[2])
    print("Dry run of \(root.path) (nothing was changed)\n")
    printPlan(plan)

case ("run", 3), ("run", 4):
    guard arguments.count == 4, arguments[3] == "--yes" else {
        fail("`run` changes files. Preview with `linden dry-run`, then add --yes to go ahead.", code: 64)
    }
    let (root, plan) = makePlan(folder: arguments[1], rulesPath: arguments[2])
    let report = PlanRunner(history: openHistory()).execute(plan)
    print("Ran rules on \(root.path)\n")
    for entry in report.applied {
        let verb = entry.kind == .move ? "moved  " : "trashed"
        print("  \(verb) \((entry.originalPath as NSString).lastPathComponent)  →  \(entry.resultPath)  [\(shortID(entry.id))]")
    }
    for failure in report.failures {
        print("  failed \(failure.source.lastPathComponent)  (\(failure.reason.explanation))")
    }
    let runSummary = report.applied.first.map { " Run \(shortID($0.runID))." } ?? ""
    let hint = "Undo one change with `linden undo <id>` (a short prefix works), "
               + "or the whole run with `linden undo --run <run-id>`; see `linden history`."
    print("\n\(report.applied.count) done, \(report.failures.count) failed.\(runSummary) \(hint)")
    if !report.failures.isEmpty { exit(1) }

case ("watch", 3), ("watch", 4):
    guard arguments.count == 4, arguments[3] == "--yes" else {
        fail("`watch` changes files. Preview with `linden dry-run`, then add --yes to go ahead.", code: 64)
    }
    let root = expand(arguments[1])
    let rules: [Rule]
    do {
        rules = try JSONDecoder().decode([Rule].self, from: Data(contentsOf: expand(arguments[2])))
    } catch {
        fail(String(describing: error))
    }
    let service = AutomationService(runner: PlanRunner(history: openHistory()), onReport: { report in
        for entry in report.applied {
            let verb = entry.kind == .move ? "moved  " : "trashed"
            let name = (entry.originalPath as NSString).lastPathComponent
            print("\(timestamp.string(from: entry.date))  \(verb) \(name)  →  \(entry.resultPath)  [\(shortID(entry.id))]")
        }
        if let runID = report.applied.first?.runID {
            print("  → undo this run: linden undo --run \(shortID(runID))")
        }
        for failure in report.failures {
            print("failed \(failure.source.lastPathComponent)  (\(failure.reason.explanation))")
        }
    })
    service.setFolders([WatchedFolder(url: root, rules: rules)])
    service.start()
    print("Watching \(root.path). Press Ctrl-C to stop.")
    // Ctrl-C, and `kill` or launchd (SIGTERM): finish the move or history
    // write in progress, then exit.
    let stopSignals = [SIGINT, SIGTERM].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler {
            service.stop()
            print("\nStopped.")
            exit(0)
        }
        source.resume()
        return source
    }
    withExtendedLifetime(stopSignals) { dispatchMain() }

case ("suggest", 3):
    let savedChoice = (try? ConfigStore(url: LindenModel.dataDirectory().appendingPathComponent("config.json")).loadConfig().modelChoice)
        ?? .appleIntelligence
    let resolved = ModelFactory.resolve(savedChoice)
    guard let suggester = resolved.suggester else {
        fail(resolved.unavailableReason ?? "AI suggestions aren't available.")
    }
    let root = expand(arguments[1])
    let rules: [Rule]
    do {
        rules = try JSONDecoder().decode([Rule].self, from: Data(contentsOf: expand(arguments[2])))
    } catch {
        fail(String(describing: error))
    }
    // Top-level code runs on the main thread, so don't block it waiting:
    // let the task finish, then exit from inside it.
    Task {
        do {
            // Every unmatched file, in batches; the in-memory index keeps
            // earlier answers so each file is asked about once.
            let start = Date()
            let engine = SuggestionEngine(suggester: suggester, index: try SuggestionIndex.inMemory(),
                                          modelID: savedChoice.cacheIdentifier)
            var result: SuggestionResult
            var asked = 0
            var reasons: [URL: String] = [:]   // the first real reason, not "failed earlier"
            repeat {
                result = try await engine.suggest(root: root, rules: rules)
                asked += result.asked
                for problem in result.problems where problem.message != SuggestionEngine.failedEarlier {
                    reasons[problem.url] = reasons[problem.url] ?? problem.message
                }
                FileHandle.standardError.write(Data("asked about \(asked) groups so far, \(result.filesWaiting) files left…\n".utf8))
            } while result.hasMore && !result.wasRateLimited
            print("Suggestions for files no rule matches (nothing was changed), "
                  + "\(Int(Date().timeIntervalSince(start)))s for \(asked) model questions\n")
            for suggestion in result.suggestions {
                let badge = suggestion.isNewFolder ? " (new folder)" : ""
                print("  \(suggestion.source.lastPathComponent)  →  \(suggestion.folderName)\(badge)   "
                      + "[\(suggestion.confidence.rawValue)] \(suggestion.reason)")
            }
            for problem in result.problems {
                print("  skip   \(problem.url.lastPathComponent)  (\(reasons[problem.url] ?? problem.message))")
            }
            print("\n\(result.suggestions.count) suggestions, \(result.problems.count) skipped")
            if let note = result.stopNote { print(note) }
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
        exit(0)
    }
    dispatchMain()

case ("history", 1), ("history", 2):
    let count = arguments.count == 2 ? Int(arguments[1]) ?? 20 : 20
    let entries: [HistoryEntry]
    do {
        entries = try openHistory().entries(limit: count)
    } catch {
        fail(String(describing: error))
    }
    if entries.isEmpty { print("No history yet.") }
    for entry in entries {
        let status = entry.status == .undone ? " (undone)" : ""
        print("\(entry.id.uuidString)  \(timestamp.string(from: entry.date))  \(entry.kind.rawValue)  "
              + "\(entry.originalPath)  →  \(entry.resultPath)\(status)")
    }

case ("undo", 2), ("undo", 3):
    let runner = PlanRunner(history: openHistory())
    if arguments[1] == "--run" {
        guard arguments.count == 3 else { fail("usage: linden undo --run <run-id-or-prefix>", code: 64) }
        do throws(UndoError) {
            let result = try runner.undoRun(arguments[2])
            if result.failed.isEmpty {
                print("Undone \(result.undone.count) change(s) from run \(result.runID.map { shortID($0) } ?? "?").")
            } else {
                print("Undone \(result.undone.count), could not undo \(result.failed.count):")
                for (id, error) in result.failed {
                    print("  \(shortID(id)): \(error.explanation)")
                }
                exit(1)
            }
        } catch {
            fail("cannot undo run: \(error.explanation)")
        }
    } else {
        guard arguments.count == 2 else { fail("usage: linden undo [--run] <id-or-prefix>", code: 64) }
        do throws(UndoError) {
            try runner.undo(arguments[1])
            print("Undone.")
        } catch {
            fail("cannot undo: \(error.explanation)")
        }
    }

case ("check-name", 3):
    do {
        let destination = try PathConfinement.destination(root: expand(arguments[1]), folderName: arguments[2])
        print("ok: \(destination.path)")
    } catch {
        print("refused: \(error)")
        exit(1)
    }

default:
    usage()
}
