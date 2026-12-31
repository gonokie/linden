// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@MainActor
@Suite("Activity: undoing a run, searching, and filtering")
struct ActivityTests {
    let fixture: ExecutionFixture

    init() throws { fixture = try ExecutionFixture() }

    func makeModel() throws -> (LindenModel, WatchedFolder.ID) {
        let model = LindenModel(config: ConfigStore(url: fixture.tmp.url.appendingPathComponent("config.json")),
                                history: fixture.store, service: AutomationService(runner: fixture.runner))
        model.addFolder(fixture.root)
        let folderID = try #require(model.folders.first?.id)
        fixture.rules.forEach { model.saveRule($0, in: folderID) }
        return (model, folderID)
    }

    func entry(_ name: String, rule: String = "PDFs", kind: HistoryEntry.Kind = .move,
               result: String = "/Users/me/Docs/2026", status: HistoryEntry.Status = .applied,
               run: UUID = UUID()) -> HistoryEntry {
        HistoryEntry(id: UUID(), runID: run, date: Date(), ruleName: rule, kind: kind,
                     originalPath: "/Users/me/Inbox/\(name)", resultPath: "\(result)/\(name)",
                     snapshot: FileSnapshot(device: 1, inode: 1, size: 1, modifiedNanoseconds: 0),
                     createdFolders: [], status: status)
    }

    @Test("Undo Run reverses every file the run moved and refreshes Activity")
    func undoRun() async throws {
        let (model, folderID) = try makeModel()
        let files = try ["a.pdf", "b.pdf", "c.tmp"].map { try fixture.write($0) }
        _ = await model.execute(try model.preview(folderID))
        let runID = try #require(model.activity.first?.runID)
        #expect(model.activity.appliedCount(inRun: runID) == 3)

        let report = try #require(await model.undoRun(runID))
        #expect(report.undone.count == 3)
        #expect(report.failed.isEmpty)
        #expect(files.allSatisfy { fixture.exists($0) })
        #expect(model.activity.allSatisfy { $0.status == .undone })
        #expect(model.activity.appliedCount(inRun: runID) == 0)
    }

    @Test("Undo Run keeps going past a file it can't undo and says which and why")
    func undoRunPartly() async throws {
        let (model, folderID) = try makeModel()
        try ["a.pdf", "b.pdf"].forEach { try fixture.write($0) }
        _ = await model.execute(try model.preview(folderID))
        let edited = try #require(model.activity.first { $0.originalPath.hasSuffix("b.pdf") })
        try Data("changed since".utf8).write(to: URL(fileURLWithPath: edited.resultPath))

        let report = try #require(await model.undoRun(edited.runID))
        #expect(report.undone.count == 1)
        #expect(report.failed.keys.sorted() == [edited.id])
        let summary = try #require(report.problem(in: model.activity))
        #expect(summary.contains("b.pdf"))
        #expect(summary.contains("1 of 2"))
    }

    @Test("A second Undo Run click while the first is running is ignored")
    func undoRunTwice() async throws {
        let (model, folderID) = try makeModel()
        try fixture.write("a.pdf")
        _ = await model.execute(try model.preview(folderID))
        let entry = try #require(model.activity.first)

        let first = Task { await model.undoRun(entry.runID) }
        let second = Task { (model.isInProgress(entry.id), await model.undoRun(entry.runID)) }
        let (wasRunning, secondResult) = await second.value
        #expect(wasRunning)
        #expect(secondResult == nil)
        #expect(await first.value?.undone == [entry.id])
        #expect(!model.isInProgress(entry.id))
    }

    @Test("A run that completed cleanly reports no problem")
    func noProblem() {
        #expect(RunUndoReport(runID: nil, undone: [UUID()], failed: [:]).problem(in: []) == nil)
    }

    @Test("Search matches the file name, rule, or destination, ignoring case and accents")
    func search() {
        let entries = [entry("Résumé.pdf", rule: "CVs"), entry("photo.jpg", rule: "Pictures", result: "/Users/me/Photos"),
                       entry("old.tmp", rule: "Junk", kind: .trash, result: "/Users/me/.Trash")]
        func names(_ text: String) -> [String] {
            ActivityFilter(text: text).apply(to: entries).map { ($0.originalPath as NSString).lastPathComponent }
        }
        #expect(names("") == ["Résumé.pdf", "photo.jpg", "old.tmp"])
        #expect(names("resume") == ["Résumé.pdf"])
        #expect(names("pictures") == ["photo.jpg"])
        #expect(names("photos") == ["photo.jpg"])
        #expect(names("  JUNK ") == ["old.tmp"])
        #expect(names("nothing like it").isEmpty)
    }

    @Test("Filtering by status shows changes still in place or only those undone")
    func status() {
        let entries = [entry("a.pdf"), entry("b.pdf", status: .undone)]
        #expect(ActivityFilter(status: .all).apply(to: entries).count == 2)
        #expect(ActivityFilter(status: .active).apply(to: entries).map(\.status) == [.applied])
        #expect(ActivityFilter(status: .undone).apply(to: entries).map(\.status) == [.undone])
        #expect(ActivityFilter(text: "a.pdf", status: .undone).apply(to: entries).isEmpty)
        #expect(ActivityFilter.Status.allCases.map(\.displayName) == ["All", "In Place", "Undone"])
    }

    @Test("An empty list says why: nothing matches the search, or nothing has that status")
    func emptyMessage() {
        #expect(ActivityFilter(text: "pdf", status: .active).emptyMessage == nil, "the standard search message")
        #expect(ActivityFilter(text: "  ", status: .active).emptyMessage == "No changes are still in place.")
        #expect(ActivityFilter(status: .undone).emptyMessage == "Nothing has been undone.")
        #expect(ActivityFilter(status: .all).emptyMessage == "No activity yet.")
    }
}
