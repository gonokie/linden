// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import Testing
@testable import LindenCore

/// A watched folder, a stand-in Trash, and an in-memory history, all in a
/// temporary directory. Tests never touch the user's real Trash.
final class ExecutionFixture {
    let tmp: TempDir
    let root: URL
    let outside: URL
    let trash: URL
    let store: HistoryStore
    let runner: PlanRunner
    let rules = [Rule(name: "PDFs", conditions: [.extensionIs(anyOf: ["pdf"])], action: .moveToSubfolder(template: "Docs/{year}")),
                 Rule(name: "Junk", conditions: [.extensionIs(anyOf: ["tmp"])], action: .trash)]

    init() throws {
        tmp = try TempDir()
        let base = tmp.url.resolvingSymlinksInPath()
        root = base.appendingPathComponent("Inbox", isDirectory: true)
        outside = base.appendingPathComponent("Outside", isDirectory: true)
        trash = base.appendingPathComponent("Trash", isDirectory: true)
        for folder in [root, outside, trash] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        store = try HistoryStore.inMemory()
        let trashFolder = trash
        runner = PlanRunner(history: store, trash: { url in
            let target = trashFolder.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        })
    }

    @discardableResult
    func write(_ name: String, _ text: String = "hello", in folder: URL? = nil) throws -> URL {
        let url = (folder ?? root).appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func plan() throws -> Plan { try DryRun.plan(root: root, rules: rules) }
    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    func contents(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
}

@Suite("PlanRunner: carrying out a plan safely")
struct PlanRunnerTests {
    @Test("Moves land exactly where Dry Run said, creating folders and recording history")
    func moveMatchesPlan() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf", "invoice")
        let plan = try fixture.plan()
        let report = fixture.runner.execute(plan)

        guard case .move(let target) = plan.steps.first?.operation else {
            Issue.record("expected a move")
            return
        }
        #expect(report.failures.isEmpty)
        #expect(!fixture.exists(fixture.root.appendingPathComponent("a.pdf")))
        #expect(try fixture.contents(target) == "invoice")

        let entry = try #require(report.applied.first)
        #expect(entry.kind == .move && entry.resultPath == target.path)
        #expect(entry.createdFolders.count == 2)   // Docs and Docs/<year>
        #expect(try fixture.store.entries(limit: 10) == [entry])
    }

    @Test("A file edited after planning is left alone")
    func sourceChanged() throws {
        let fixture = try ExecutionFixture()
        let file = try fixture.write("a.pdf", "v1")
        let plan = try fixture.plan()
        try Data("version two".utf8).write(to: file)

        let report = fixture.runner.execute(plan)
        #expect(report.applied.isEmpty)
        #expect(report.failures.map(\.reason) == [.sourceChanged])
        #expect(try fixture.contents(file) == "version two")
    }

    @Test("A different file put in place of the planned one is left alone")
    func sourceReplaced() throws {
        let fixture = try ExecutionFixture()
        let file = try fixture.write("a.pdf", "same")
        let plan = try fixture.plan()
        try FileManager.default.removeItem(at: file)
        try fixture.write("a.pdf", "same")   // same size, new file

        let report = fixture.runner.execute(plan)
        #expect(report.failures.map(\.reason) == [.sourceChanged])
        #expect(fixture.exists(file))
    }

    @Test("A destination that appears after planning is never overwritten")
    func destinationAppeared() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf", "mine")
        let plan = try fixture.plan()
        guard case .move(let target) = plan.steps.first?.operation else {
            Issue.record("expected a move")
            return
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("someone else's".utf8).write(to: target)

        let report = fixture.runner.execute(plan)
        #expect(report.failures.map(\.reason) == [.destinationExists])
        #expect(try fixture.contents(target) == "someone else's")
        #expect(fixture.exists(fixture.root.appendingPathComponent("a.pdf")))
    }

    @Test("A folder swapped for a symbolic link after planning is refused")
    func symlinkSwap() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf")
        let plan = try fixture.plan()
        try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("Docs"), withDestinationURL: fixture.outside)

        let report = fixture.runner.execute(plan)
        guard case .unsafeDestination = report.failures.first?.reason else {
            Issue.record("expected unsafeDestination, got \(report.failures)")
            return
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.outside.path).isEmpty)
        #expect(fixture.exists(fixture.root.appendingPathComponent("a.pdf")))
    }

    @Test("A move into an app bundle or other package is refused")
    func refusesPackage() throws {
        let fixture = try ExecutionFixture()
        let file = try fixture.write("a.pdf")
        let bundle = fixture.root.appendingPathComponent("Tool.app")
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let step = PlannedStep(source: file, ruleName: "x",
                               operation: .move(to: bundle.appendingPathComponent("Contents/a.pdf")),
                               sourceSnapshot: FileSnapshot.take(file), boundary: fixture.root)

        let report = fixture.runner.execute(Plan(steps: [step]))
        guard case .unsafeDestination = report.failures.first?.reason else {
            Issue.record("expected unsafeDestination, got \(report.failures)")
            return
        }
        #expect(fixture.exists(file))
    }

    @Test("A step without a snapshot can't be verified, so it isn't run")
    func unverifiable() throws {
        let fixture = try ExecutionFixture()
        let file = try fixture.write("a.pdf")
        let step = PlannedStep(source: file, ruleName: "x",
                               operation: .move(to: fixture.root.appendingPathComponent("b.pdf")),
                               sourceSnapshot: nil, boundary: fixture.root)
        let report = fixture.runner.execute(Plan(steps: [step], skipped: []))
        #expect(report.failures.map(\.reason) == [.unverifiable])
        #expect(fixture.exists(file))
    }

    @Test("Trash goes through the injected Trash and is recorded")
    func trash() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("cache.tmp")
        let report = fixture.runner.execute(try fixture.plan())
        let entry = try #require(report.applied.first)
        #expect(entry.kind == .trash)
        #expect(entry.resultPath == fixture.trash.appendingPathComponent("cache.tmp").path)
        #expect(fixture.exists(fixture.trash.appendingPathComponent("cache.tmp")))
    }

    @Test("Moving directly into a package such as an .app bundle is refused")
    func refusesPackageBaseFolder() throws {
        let fixture = try ExecutionFixture()
        let bundle = fixture.tmp.url.appendingPathComponent("Tool.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let file = try fixture.write("a.pdf", "data")
        let snapshot = try #require(FileSnapshot.take(file))
        let step = PlannedStep(source: file, ruleName: "Into app",
                               operation: .move(to: bundle.appendingPathComponent("a.pdf")),
                               sourceSnapshot: snapshot, boundary: bundle)
        let report = fixture.runner.execute(Plan(steps: [step]))
        #expect(report.applied.isEmpty)
        guard case .unsafeDestination = report.failures.first?.reason else {
            Issue.record("expected unsafeDestination, got \(String(describing: report.failures.first?.reason))")
            return
        }
        #expect(fixture.exists(file))
        #expect(!fixture.exists(bundle.appendingPathComponent("a.pdf")))
    }

    @Test("A cross-volume move cleans up the destination copy if removing the original fails")
    func crossVolumeCleansUpCopyOnUnlinkFailure() throws {
        let fixture = try ExecutionFixture()
        let source = try fixture.write("a.pdf", "important")
        let destination = fixture.outside.appendingPathComponent("a.pdf")
        #expect(throws: ExecutionFailureReason.self) {
            try PlanRunner.copyAndRemove(from: source, to: destination, removeSource: { _ in EACCES })
        }
        #expect(fixture.exists(source))
        #expect(!fixture.exists(destination))
    }
}

@Suite("Undo: reversing only what is safe to reverse")
struct UndoTests {
    func runOnce(_ fixture: ExecutionFixture) throws -> HistoryEntry {
        try #require(fixture.runner.execute(try fixture.plan()).applied.first)
    }

    @Test("Undo puts the file back and removes the folders the move created")
    func undoMove() throws {
        let fixture = try ExecutionFixture()
        let original = try fixture.write("a.pdf", "data")
        let entry = try runOnce(fixture)

        try fixture.runner.undo(entry.id)
        #expect(try fixture.contents(original) == "data")
        #expect(!fixture.exists(fixture.root.appendingPathComponent("Docs")))
        #expect(try fixture.store.entry(id: entry.id)?.status == .undone)
    }

    @Test("Folders that gained other files are kept")
    func keepsNonEmptyFolders() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf")
        let entry = try runOnce(fixture)
        try fixture.write("other.txt", in: URL(fileURLWithPath: entry.resultPath).deletingLastPathComponent())

        try fixture.runner.undo(entry.id)
        #expect(fixture.exists(fixture.root.appendingPathComponent("a.pdf")))
        #expect(fixture.exists(URL(fileURLWithPath: entry.resultPath).deletingLastPathComponent().appendingPathComponent("other.txt")))
    }

    @Test("Undo refuses when the file was edited since")
    func refusesChangedFile() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf", "v1")
        let entry = try runOnce(fixture)
        try Data("edited later".utf8).write(to: URL(fileURLWithPath: entry.resultPath))

        #expect(throws: UndoError.fileChanged) { try fixture.runner.undo(entry.id) }
        #expect(fixture.exists(URL(fileURLWithPath: entry.resultPath)))
    }

    @Test("Undo refuses when something now occupies the original spot")
    func refusesOccupiedOriginal() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf", "first")
        let entry = try runOnce(fixture)
        try fixture.write("a.pdf", "newcomer")

        #expect(throws: UndoError.originalOccupied) { try fixture.runner.undo(entry.id) }
        #expect(try fixture.contents(fixture.root.appendingPathComponent("a.pdf")) == "newcomer")
    }

    @Test("Undo refuses when the file is gone")
    func refusesMissingFile() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf")
        let entry = try runOnce(fixture)
        try FileManager.default.removeItem(atPath: entry.resultPath)
        #expect(throws: UndoError.fileMissing) { try fixture.runner.undo(entry.id) }
    }

    @Test("Undoing twice is refused")
    func refusesTwice() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf")
        let entry = try runOnce(fixture)
        try fixture.runner.undo(entry.id)
        #expect(throws: UndoError.notApplied) { try fixture.runner.undo(entry.id) }
    }

    @Test("Undo of an unknown entry is refused")
    func unknownEntry() throws {
        let fixture = try ExecutionFixture()
        #expect(throws: UndoError.notFound) { try fixture.runner.undo(UUID()) }
    }

    @Test("Undo restores a trashed file")
    func undoTrash() throws {
        let fixture = try ExecutionFixture()
        let original = try fixture.write("cache.tmp", "keep me")
        let entry = try runOnce(fixture)
        try fixture.runner.undo(entry.id)
        #expect(try fixture.contents(original) == "keep me")
        #expect(!fixture.exists(fixture.trash.appendingPathComponent("cache.tmp")))
    }

    @Test("Undo accepts the entry's full id or a unique short prefix")
    func undoByReference() throws {
        let fixture = try ExecutionFixture()
        let original = try fixture.write("a.pdf", "data")
        let entry = try runOnce(fixture)

        try fixture.runner.undo(String(entry.id.uuidString.prefix(8)))
        #expect(try fixture.contents(original) == "data")
        #expect(try fixture.store.entry(id: entry.id)?.status == .undone)
    }

    @Test("Undo of an unknown prefix is refused")
    func undoUnknownPrefix() throws {
        let fixture = try ExecutionFixture()
        #expect(throws: UndoError.notFound) { try fixture.runner.undo("FFFFFFFF") }
    }

    @Test("Undo refuses an ambiguous prefix without touching files")
    func undoAmbiguousPrefix() throws {
        let store = try HistoryStore.inMemory()
        let runner = PlanRunner(history: store)
        // Two entries whose ids share an 8-character prefix.
        try store.record(controlledEntry(id: try #require(UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"))))
        try store.record(controlledEntry(id: try #require(UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-BBBBBBBBBBBB"))))
        #expect(throws: UndoError.ambiguous) { try runner.undo("AAAAAAAA") }
    }

    @Test("undoRun reverses every applied entry in a run, by full id or prefix")
    func undoRunReversesAll() throws {
        let fixture = try ExecutionFixture()
        let alpha = try fixture.write("a.pdf", "A")
        let bravo = try fixture.write("b.pdf", "B")
        let report = fixture.runner.execute(try fixture.plan())
        #expect(report.applied.count == 2)
        let runID = try #require(report.applied.first?.runID)

        let result = try fixture.runner.undoRun(String(runID.uuidString.prefix(8)))
        #expect(result.runID == runID)
        #expect(result.undone.count == 2)
        #expect(result.failed.isEmpty)
        #expect(try fixture.contents(alpha) == "A")
        #expect(try fixture.contents(bravo) == "B")
        for entry in report.applied {
            #expect(try fixture.store.entry(id: entry.id)?.status == .undone)
        }
    }

    @Test("undoRun reports entries that could not be undone and undoes the rest")
    func undoRunReportsFailures() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf", "A")
        try fixture.write("b.pdf", "B")
        let report = fixture.runner.execute(try fixture.plan())
        let runID = try #require(report.applied.first?.runID)
        let first = report.applied[0]
        try Data("edited".utf8).write(to: URL(fileURLWithPath: first.resultPath))

        let result = try fixture.runner.undoRun(runID.uuidString)
        #expect(result.undone.count == 1)
        #expect(result.failed[first.id] == .fileChanged)
        // The failed entry stays applied, the other is undone.
        #expect(try fixture.store.entry(id: first.id)?.status == .applied)
        #expect(try fixture.store.entry(id: report.applied[1].id)?.status == .undone)
    }

    @Test("undoRun of an unknown run is refused")
    func undoRunUnknown() throws {
        let fixture = try ExecutionFixture()
        #expect(throws: UndoError.notFound) { try fixture.runner.undoRun("FFFFFFFF") }
    }

    @Test("undoRun of an ambiguous run prefix is refused before touching files")
    func undoRunAmbiguous() throws {
        let store = try HistoryStore.inMemory()
        let runner = PlanRunner(history: store)
        let run1 = try #require(UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"))
        let run2 = try #require(UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-CCCCCCCCCCCC"))
        let entryID1 = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        let entryID2 = try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        try store.record(controlledEntry(id: entryID1, runID: run1))
        try store.record(controlledEntry(id: entryID2, runID: run2))
        #expect(throws: UndoError.ambiguous) { try runner.undoRun("BBBBBBBB") }
    }
}
