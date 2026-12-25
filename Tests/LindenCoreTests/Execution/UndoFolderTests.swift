// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import Testing
@testable import LindenCore

/// Undo moves a file back into the folder it came from. If that folder was
/// swapped for a link since, the file must not follow the link.
@Suite("Undo: the original folder is checked for links, like a move's destination")
struct UndoFolderTests {
    /// Trashes `cache.tmp` from the fixture's watched folder, so the file
    /// lives outside the watched folder and the folder can be swapped freely.
    func trashOnce(_ fixture: ExecutionFixture) throws -> HistoryEntry {
        try fixture.write("cache.tmp", "keep me")
        return try #require(fixture.runner.execute(try fixture.plan()).applied.first)
    }

    func swapForLink(_ folder: URL, to target: URL) throws {
        try FileManager.default.moveItem(at: folder, to: folder.deletingLastPathComponent().appendingPathComponent("Moved aside"))
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: target)
    }

    func isEmpty(_ folder: URL) throws -> Bool {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty
    }

    @Test("Each change records the real path of the folder the file came from")
    func recordsOriginalFolder() throws {
        let fixture = try ExecutionFixture()
        let entry = try trashOnce(fixture)
        let resolved = try #require(realpath(fixture.root.path, nil))
        defer { free(resolved) }
        #expect(entry.originalFolder == String(cString: resolved))
        #expect(try fixture.store.entry(id: entry.id)?.originalFolder == entry.originalFolder)
    }

    @Test("Undo refuses when the original folder was replaced by a link")
    func refusesLinkedOriginalFolder() throws {
        let fixture = try ExecutionFixture()
        let entry = try trashOnce(fixture)
        try swapForLink(fixture.root, to: fixture.outside)

        #expect(throws: UndoError.originalFolderMoved) { try fixture.runner.undo(entry.id) }
        #expect(try isEmpty(fixture.outside))
        #expect(fixture.exists(URL(fileURLWithPath: entry.resultPath)))
        #expect(try fixture.store.entry(id: entry.id)?.status == .applied)
    }

    @Test("Undo refuses when a folder above the original was replaced by a link")
    func refusesLinkedAncestor() throws {
        let fixture = try ExecutionFixture()
        let parent = fixture.tmp.url.resolvingSymlinksInPath().appendingPathComponent("Parent", isDirectory: true)
        let watched = parent.appendingPathComponent("Inbox", isDirectory: true)
        let decoy = fixture.outside.appendingPathComponent("Inbox", isDirectory: true)
        for folder in [watched, decoy] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let file = try fixture.write("cache.tmp", "keep me", in: watched)
        let step = PlannedStep(source: file, ruleName: "Junk", operation: .trash,
                               sourceSnapshot: FileSnapshot.take(file), boundary: nil)
        let entry = try #require(fixture.runner.execute(Plan(steps: [step])).applied.first)
        // The last folder is still a real folder, but the path now leads elsewhere.
        try swapForLink(parent, to: fixture.outside)

        #expect(throws: UndoError.originalFolderMoved) { try fixture.runner.undo(entry.id) }
        #expect(try isEmpty(decoy))
        #expect(fixture.exists(URL(fileURLWithPath: entry.resultPath)))
    }

    @Test("An entry from before Linden kept the folder is still refused if the folder is now a link")
    func refusesLinkForOlderEntry() throws {
        let fixture = try ExecutionFixture()
        let recorded = try trashOnce(fixture)
        let older = HistoryEntry(id: UUID(), runID: recorded.runID, date: recorded.date, ruleName: recorded.ruleName,
                                 kind: recorded.kind, originalPath: recorded.originalPath, resultPath: recorded.resultPath,
                                 snapshot: recorded.snapshot, createdFolders: [], status: .applied)
        try fixture.store.record(older)
        try swapForLink(fixture.root, to: fixture.outside)

        #expect(throws: UndoError.originalFolderMoved) { try fixture.runner.undo(older.id) }
        #expect(try isEmpty(fixture.outside))
    }

    @Test("An entry from before Linden kept the folder is undone when the folder is real")
    func undoesOlderEntry() throws {
        let fixture = try ExecutionFixture()
        let recorded = try trashOnce(fixture)
        let older = HistoryEntry(id: UUID(), runID: recorded.runID, date: recorded.date, ruleName: recorded.ruleName,
                                 kind: recorded.kind, originalPath: recorded.originalPath, resultPath: recorded.resultPath,
                                 snapshot: recorded.snapshot, createdFolders: [], status: .applied)
        try fixture.store.record(older)

        try fixture.runner.undo(older.id)
        #expect(try fixture.contents(URL(fileURLWithPath: older.originalPath)) == "keep me")
    }

    @Test("A folder deleted and made again at the same place is still the original folder")
    func recreatedFolderIsFine() throws {
        let fixture = try ExecutionFixture()
        let entry = try trashOnce(fixture)
        try FileManager.default.removeItem(at: fixture.root)
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)

        try fixture.runner.undo(entry.id)
        #expect(try fixture.contents(URL(fileURLWithPath: entry.originalPath)) == "keep me")
    }
}
