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
                 createdFolders: ["/w/Docs"], status: .applied, originalFolder: "/w")
}

/// An entry with a caller-chosen id and run id, so prefix tests can plant
/// collisions deterministically instead of relying on random UUIDs.
func controlledEntry(id: UUID, runID: UUID = UUID(), date: Date = fixedNow) -> HistoryEntry {
    HistoryEntry(id: id, runID: runID, date: date, ruleName: "PDFs", kind: .move,
                 originalPath: "/w/a.pdf", resultPath: "/w/Docs/a.pdf",
                 snapshot: FileSnapshot(device: 1, inode: 2, size: 3, modifiedNanoseconds: 4),
                 createdFolders: [], status: .applied)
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

    @Test("A column added by a later migration doesn't hide the history")
    func extraColumn() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("history.sqlite")
        let store = try HistoryStore(url: url)
        let entry = sampleEntry()
        try store.record(entry)

        // A later Linden adds a column. This build must still read what it wrote.
        let raw = try SQLiteDatabase(path: url.path)
        try raw.execute("ALTER TABLE history ADD COLUMN later_version_note TEXT")

        #expect(try store.entries(limit: 10).map(\.id) == [entry.id])
        #expect(try store.entry(id: entry.id) == entry)
        #expect(try store.entry(reference: String(entry.id.uuidString.prefix(8))) == .found(entry))
        #expect(try store.entries(runID: entry.runID) == [entry])
    }

    @Test("History written before the original folder was kept is still read, and gains the column")
    func upgradesVersionOne() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("history.sqlite")
        let raw = try SQLiteDatabase(path: url.path)
        try raw.executeScript("""
            CREATE TABLE history (
                id TEXT PRIMARY KEY, run_id TEXT NOT NULL, date REAL NOT NULL, rule_name TEXT NOT NULL,
                kind TEXT NOT NULL, original_path TEXT NOT NULL, result_path TEXT NOT NULL,
                device INTEGER NOT NULL, inode INTEGER NOT NULL, size INTEGER NOT NULL,
                modified_ns INTEGER NOT NULL, created_folders TEXT NOT NULL, status TEXT NOT NULL);
            CREATE INDEX history_date ON history(date DESC);
            INSERT INTO history VALUES ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222',
                0, 'PDFs', 'move', '/w/a.pdf', '/w/Docs/a.pdf', 1, 2, 3, 4, '[]', 'applied');
            PRAGMA user_version = 1;
            """)

        let store = try HistoryStore(url: url)
        #expect(try store.schemaVersion() == HistoryStore.currentSchemaVersion)
        let old = try #require(try store.entries(limit: 10).first)
        #expect(old.originalPath == "/w/a.pdf")
        #expect(old.originalFolder == nil)

        let new = sampleEntry()
        try store.record(new)
        #expect(try store.entry(id: new.id)?.originalFolder == "/w")
    }

    @Test("A history file from a newer Linden is refused, not read as is")
    func newerSchemaRefused() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("history.sqlite")
        let raw = try SQLiteDatabase(path: url.path)
        try raw.execute("PRAGMA user_version = \(HistoryStore.currentSchemaVersion + 1)")

        #expect(throws: HistoryStoreError.newerVersion(HistoryStore.currentSchemaVersion + 1)) {
            try HistoryStore(url: url)
        }
    }
}

@Suite("HistoryStore: entries and runs can be referenced by id or a unique short prefix")
struct HistoryReferenceTests {
    struct Planted {
        let store: HistoryStore
        let alpha: HistoryEntry    // unique id prefix
        let bravo: HistoryEntry    // shares an id prefix with charlie
        let charlie: HistoryEntry  // shares an id prefix with bravo
    }

    /// alpha has a unique id; bravo/charlie share an id prefix and a 4-char
    /// run prefix, but have distinct run ids (and distinct 8-char run prefixes).
    func plant() throws -> Planted {
        let store = try HistoryStore.inMemory()
        let alpha = controlledEntry(id: try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111")))
        let bravo = controlledEntry(
            id: try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001")),
            runID: try #require(UUID(uuidString: "2222BBBB-2222-2222-2222-222222222221")))
        let charlie = controlledEntry(
            id: try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002")),
            runID: try #require(UUID(uuidString: "2222CCCC-2222-2222-2222-222222222222")))
        try store.record(alpha)
        try store.record(bravo)
        try store.record(charlie)
        return Planted(store: store, alpha: alpha, bravo: bravo, charlie: charlie)
    }

    @Test("A full entry id resolves to exactly that entry")
    func fullEntryID() throws {
        let planted = try plant()
        #expect(try planted.store.entry(reference: planted.alpha.id.uuidString) == .found(planted.alpha))
    }

    @Test("A unique 8-character entry prefix resolves")
    func uniqueEntryPrefix() throws {
        let planted = try plant()
        #expect(try planted.store.entry(reference: "11111111") == .found(planted.alpha))
    }

    @Test("An entry prefix shared by two entries is ambiguous")
    func ambiguousEntryPrefix() throws {
        let planted = try plant()
        #expect(try planted.store.entry(reference: "0000") == .ambiguous)
    }

    @Test("A longer entry prefix disambiguates")
    func disambiguatingEntryPrefix() throws {
        let planted = try plant()
        let reference = "00000000-0000-0000-0000-000000000002"
        #expect(try planted.store.entry(reference: reference) == .found(planted.charlie))
    }

    @Test("An entry prefix with no match is notFound")
    func missingEntryPrefix() throws {
        let planted = try plant()
        #expect(try planted.store.entry(reference: "FFFF") == .notFound)
    }

    @Test("Entry prefixes shorter than 4 characters are not accepted")
    func tooShortEntryPrefix() throws {
        let planted = try plant()
        #expect(try planted.store.entry(reference: "000") == .notFound)
    }

    @Test("Garbage that is neither a uuid nor a prefix is notFound")
    func garbageEntryReference() throws {
        let planted = try plant()
        #expect(try planted.store.entry(reference: "not-a-uuid") == .notFound)
    }

    @Test("SQLite LIKE wildcards in entry or run references do not match arbitrary rows")
    func rejectsLikeWildcards() throws {
        let store = try HistoryStore.inMemory()
        let only = controlledEntry(id: try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111")),
                                   runID: try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222")))
        try store.record(only)
        for wildcard in ["%%%%", "____", "1111%", "1111_", "2222%"] {
            #expect(try store.entry(reference: wildcard) == .notFound)
            #expect(try store.entries(runReference: wildcard) == .notFound)
        }
    }

    @Test("entries(runID:) returns every entry of that run, newest first")
    func entriesByRunID() throws {
        let planted = try plant()
        let sibling = controlledEntry(
            id: try #require(UUID(uuidString: "44444444-4444-4444-4444-444444444444")),
            runID: planted.bravo.runID, date: fixedNow.addingTimeInterval(60))
        try planted.store.record(sibling)
        let found = try planted.store.entries(runID: planted.bravo.runID).map(\.id)
        #expect(found == [sibling.id, planted.bravo.id])
    }

    @Test("A run can be referenced by its full id or a unique prefix")
    func runReferenceFound() throws {
        let planted = try plant()
        guard case .found(let byFull) = try planted.store.entries(runReference: planted.bravo.runID.uuidString) else {
            Issue.record("expected found by full run id"); return
        }
        #expect(byFull.map(\.id) == [planted.bravo.id])

        guard case .found(let byPrefix) = try planted.store.entries(runReference: "2222BBBB") else {
            Issue.record("expected found by run prefix"); return
        }
        #expect(byPrefix.map(\.id) == [planted.bravo.id])
    }

    @Test("A run prefix shared by two runs is ambiguous")
    func runReferenceAmbiguous() throws {
        let planted = try plant()
        #expect(try planted.store.entries(runReference: "2222") == .ambiguous)
    }

    @Test("An unknown run reference is notFound, and short run prefixes are rejected")
    func runReferenceMissing() throws {
        let planted = try plant()
        #expect(try planted.store.entries(runReference: "9999") == .notFound)
        #expect(try planted.store.entries(runReference: "999") == .notFound)
    }
}

/// Hands a connection to the task that releases its lock.
final class LockedDatabase: @unchecked Sendable {   // used by one task at a time
    let database: SQLiteDatabase
    init(_ database: SQLiteDatabase) { self.database = database }
}
