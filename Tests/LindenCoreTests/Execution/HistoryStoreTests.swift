// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

func sampleEntry(original: String = "/w/a.pdf", result: String = "/w/Docs/a.pdf",
                 date: Date = fixedNow, kind: HistoryEntry.Kind = .move) -> HistoryEntry {
    HistoryEntry(id: UUID(), runID: UUID(), date: date, ruleName: "PDFs", kind: kind,
                 originalPath: original, resultPath: result,
                 snapshot: FileSnapshot(device: 16_777_234, inode: UInt64.max - 1, size: 42,
                                        modifiedNanoseconds: 1_700_000_000_123_456_789),
                 createdFolders: ["/w/Docs"], status: .applied)
}

@Suite("HistoryStore: every change Linden makes is recorded in SQLite")
struct HistoryStoreTests {
    @Test("Entries round-trip exactly, including large inode numbers and odd paths")
    func roundTrip() throws {
        let store = try HistoryStore.inMemory()
        let entry = sampleEntry(original: "/w/it's \"quoted\"; DROP TABLE history;--.pdf")
        try store.record(entry)
        #expect(try store.entry(id: entry.id) == entry)
    }

    @Test("Newest entries come first")
    func ordering() throws {
        let store = try HistoryStore.inMemory()
        let old = sampleEntry(date: daysAgo(2))
        let new = sampleEntry(date: daysAgo(1))
        try store.record(old)
        try store.record(new)
        #expect(try store.entries(limit: 10).map(\.id) == [new.id, old.id])
        #expect(try store.entries(limit: 1).map(\.id) == [new.id])
    }

    @Test("Marking an entry undone is persisted")
    func markUndone() throws {
        let store = try HistoryStore.inMemory()
        let entry = sampleEntry()
        try store.record(entry)
        try store.markUndone(id: entry.id)
        #expect(try store.entry(id: entry.id)?.status == .undone)
    }

    @Test("History survives reopening, and the file is readable only by its owner")
    func persistenceAndPermissions() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("Linden/history.sqlite")
        let entry = sampleEntry()
        do {
            let store = try HistoryStore(url: url)
            try store.record(entry)
        }
        let reopened = try HistoryStore(url: url)
        #expect(try reopened.entry(id: entry.id) == entry)

        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        #expect(try reopened.schemaVersion() == HistoryStore.currentSchemaVersion)
    }

    @Test("Recording waits for another writer, such as the CLI, instead of failing")
    func waitsForOtherWriter() async throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("history.sqlite")
        let store = try HistoryStore(url: url)
        let other = LockedDatabase(try SQLiteDatabase(path: url.path))
        try other.database.execute("BEGIN IMMEDIATE")   // another process is writing
        let release = Task.detached {
            try await Task.sleep(for: .milliseconds(300))
            try other.database.execute("COMMIT")
        }
        try store.record(sampleEntry())
        try await release.value
        #expect(try store.entries(limit: 5).count == 1)
    }

    @Test("An unknown entry is nil, not an error")
    func missingEntry() throws {
        #expect(try HistoryStore.inMemory().entry(id: UUID()) == nil)
    }
}

/// Hands a connection to the task that releases its lock.
final class LockedDatabase: @unchecked Sendable {   // used by one task at a time
    let database: SQLiteDatabase
    init(_ database: SQLiteDatabase) { self.database = database }
}
