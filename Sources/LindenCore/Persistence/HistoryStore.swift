// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One change Linden made to the file system.
public struct HistoryEntry: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case move, trash }
    public enum Status: String, Sendable { case applied, undone }

    public let id: UUID
    public let runID: UUID
    public let date: Date
    public let ruleName: String
    public let kind: Kind
    public let originalPath: String
    public let resultPath: String
    /// The file as it was right after the change; Undo requires it unchanged.
    public let snapshot: FileSnapshot
    /// Folders created for this move, outermost first; Undo removes them if empty.
    public let createdFolders: [String]
    public var status: Status
    /// The real path (links resolved) of the folder the file came from, when
    /// the change was made. Undo refuses if that folder now resolves
    /// elsewhere. Nil for entries recorded before Linden kept it.
    public let originalFolder: String?

    public init(id: UUID, runID: UUID, date: Date, ruleName: String, kind: Kind, originalPath: String,
                resultPath: String, snapshot: FileSnapshot, createdFolders: [String], status: Status,
                originalFolder: String? = nil) {
        self.id = id
        self.runID = runID
        self.date = date
        self.ruleName = ruleName
        self.kind = kind
        self.originalPath = originalPath
        self.resultPath = resultPath
        self.snapshot = snapshot
        self.createdFolders = createdFolders
        self.status = status
        self.originalFolder = originalFolder
    }
}

/// A history file this build can't safely read.
enum HistoryStoreError: Error, Equatable, CustomStringConvertible {
    case newerVersion(Int)

    var description: String {
        switch self {
        case .newerVersion(let version):
            return "the history was written by a newer Linden (schema \(version), this build reads "
                + "\(HistoryStore.currentSchemaVersion)); update Linden or move the file aside"
        }
    }
}

/// Persists history in SQLite. Schema changes are numbered migrations,
/// tracked with `PRAGMA user_version`.
public final class HistoryStore {
    static let currentSchemaVersion = 2
    private let database: SQLiteDatabase

    /// Read by name, in this order, so a column added by a later migration
    /// can't shift what `decode` reads.
    private static let columns = "id, run_id, date, rule_name, kind, original_path, result_path, "
        + "device, inode, size, modified_ns, created_folders, status, original_folder"

    /// Pruned and cleared history holds file names the user wanted gone:
    /// overwrite removed rows instead of leaving them in free space.
    private static let secureDelete = "PRAGMA secure_delete = ON"

    /// Opens (creating if needed) the store at `url`. The containing folder
    /// is created readable by the owner only.
    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        database = try SQLiteDatabase(path: url.path)
        try database.execute(Self.secureDelete)
        try migrate()
    }

    private init(database: SQLiteDatabase) throws {
        self.database = database
        try database.execute(Self.secureDelete)
        try migrate()
    }

    /// A throwaway store, for tests and previews.
    public static func inMemory() throws -> HistoryStore {
        try HistoryStore(database: SQLiteDatabase(path: ":memory:"))
    }

    /// The default location: ~/Library/Application Support/Linden/history.sqlite
    public static func defaultURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Linden", isDirectory: true)
            .appendingPathComponent("history.sqlite")
    }

    func schemaVersion() throws -> Int {
        guard case .integer(let version) = try database.query("PRAGMA user_version").first?.first else { return 0 }
        return Int(version)
    }

    private func migrate() throws {
        let migrations: [Int: String] = [
            1: """
            CREATE TABLE history (
                id TEXT PRIMARY KEY,
                run_id TEXT NOT NULL,
                date REAL NOT NULL,          -- seconds since 2001-01-01 (Foundation reference date)
                rule_name TEXT NOT NULL,
                kind TEXT NOT NULL,
                original_path TEXT NOT NULL,
                result_path TEXT NOT NULL,
                device INTEGER NOT NULL,
                inode INTEGER NOT NULL,
                size INTEGER NOT NULL,
                modified_ns INTEGER NOT NULL,
                created_folders TEXT NOT NULL,
                status TEXT NOT NULL
            );
            CREATE INDEX history_date ON history(date DESC);
            """,
            // Older entries keep NULL: Undo still checks their folder isn't a link.
            2: "ALTER TABLE history ADD COLUMN original_folder TEXT;",
        ]
        var version = try schemaVersion()
        guard version <= Self.currentSchemaVersion else { throw HistoryStoreError.newerVersion(version) }
        while version < Self.currentSchemaVersion {
            let next = version + 1
            guard let sql = migrations[next] else { throw SQLiteError(code: -1, message: "missing migration \(next)") }
            try database.transaction {
                try database.executeScript(sql)
                try database.execute("PRAGMA user_version = \(next)")   // an Int, not user input
            }
            version = next
        }
    }

    public func record(_ entry: HistoryEntry) throws {
        let folders = String(bytes: try JSONEncoder().encode(entry.createdFolders), encoding: .utf8) ?? "[]"
        try database.execute("""
            INSERT INTO history (id, run_id, date, rule_name, kind, original_path, result_path,
                                 device, inode, size, modified_ns, created_folders, status, original_folder)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                .text(entry.id.uuidString), .text(entry.runID.uuidString), .real(entry.date.timeIntervalSinceReferenceDate),
                .text(entry.ruleName), .text(entry.kind.rawValue), .text(entry.originalPath), .text(entry.resultPath),
                .integer(Int64(bitPattern: entry.snapshot.device)), .integer(Int64(bitPattern: entry.snapshot.inode)),
                .integer(entry.snapshot.size), .integer(entry.snapshot.modifiedNanoseconds),
                .text(folders), .text(entry.status.rawValue), entry.originalFolder.map(SQLiteValue.text) ?? .null,
            ])
    }

    public func entries(limit: Int) throws -> [HistoryEntry] {
        try database.query("SELECT \(Self.columns) FROM history ORDER BY date DESC, rowid DESC LIMIT ?",
                           [.integer(Int64(limit))])
            .compactMap(Self.decode)
    }

    public func entry(id: UUID) throws -> HistoryEntry? {
        try database.query("SELECT \(Self.columns) FROM history WHERE id = ?", [.text(id.uuidString)])
            .first.flatMap(Self.decode)
    }

    /// The outcome of looking up an entry by a user-supplied reference.
    public enum HistoryReferenceMatch: Sendable, Equatable {
        case found(HistoryEntry)
        case notFound
        /// More than one entry starts with this prefix; use a longer one.
        case ambiguous
    }

    /// Resolves a full entry id, or a short unique prefix of one. Prefixes
    /// shorter than 4 characters are rejected to avoid accidental matches.
    /// True when `text` is a valid UUID prefix (at least 4 hex or hyphen
    /// characters), so SQLite LIKE wildcards can never match arbitrary rows.
    private static func isValidReferencePrefix(_ text: String) -> Bool {
        text.count >= 4 && text.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x46)
                || (byte >= 0x61 && byte <= 0x66) || byte == 0x2D
        }
    }

    public func entry(reference: String) throws -> HistoryReferenceMatch {
        if let id = UUID(uuidString: reference) {
            return try entry(id: id).map { .found($0) } ?? .notFound
        }
        guard Self.isValidReferencePrefix(reference) else { return .notFound }
        let matches = try database.query(
            "SELECT \(Self.columns) FROM history WHERE lower(id) LIKE ? ORDER BY date DESC, rowid DESC LIMIT 2",
            [.text(reference.lowercased() + "%")]
        ).compactMap(Self.decode)
        switch matches.count {
        case 0: return .notFound
        case 1: return .found(matches[0])
        default: return .ambiguous
        }
    }

    /// Every entry belonging to one run, newest first.
    public func entries(runID: UUID) throws -> [HistoryEntry] {
        try database.query(
            "SELECT \(Self.columns) FROM history WHERE run_id = ? ORDER BY date DESC, rowid DESC",
            [.text(runID.uuidString)]
        ).compactMap(Self.decode)
    }

    /// The outcome of looking up a run's entries by a user-supplied reference.
    public enum RunReferenceMatch: Sendable, Equatable {
        case found([HistoryEntry])
        case notFound
        /// More than one run starts with this prefix; use a longer one.
        case ambiguous
    }

    /// Resolves a run by its full id or a short unique prefix, returning the
    /// entries in that run (newest first). Prefixes shorter than 4 characters
    /// are rejected.
    public func entries(runReference: String) throws -> RunReferenceMatch {
        if let runID = UUID(uuidString: runReference) {
            let result = try entries(runID: runID)
            return result.isEmpty ? .notFound : .found(result)
        }
        guard Self.isValidReferencePrefix(runReference) else { return .notFound }
        let rows = try database.query(
            "SELECT DISTINCT run_id FROM history WHERE lower(run_id) LIKE ? LIMIT 2",
            [.text(runReference.lowercased() + "%")]
        )
        let runIDs = rows.compactMap { row -> UUID? in
            guard case .text(let value) = row.first else { return nil }
            return UUID(uuidString: value)
        }
        switch runIDs.count {
        case 0: return .notFound
        case 1: return try .found(entries(runID: runIDs[0]))
        default: return .ambiguous
        }
    }

    /// Removes entries recorded before `date`, applied or undone, and
    /// returns how many. Removed rows are overwritten on disk.
    @discardableResult
    public func deleteEntries(before date: Date) throws -> Int {
        try delete("DELETE FROM history WHERE date < ?", [.real(date.timeIntervalSinceReferenceDate)])
    }

    /// Removes every entry.
    public func deleteAll() throws {
        _ = try delete("DELETE FROM history")
    }

    /// Runs a delete, then copies the WAL back into the database and empties
    /// it, so the removed rows don't survive in the WAL file either.
    private func delete(_ sql: String, _ parameters: [SQLiteValue] = []) throws -> Int {
        try database.execute(sql, parameters)
        guard case .integer(let count) = try database.query("SELECT changes()").first?.first else { return 0 }
        let removed = Int(count)
        if removed > 0 { try database.query("PRAGMA wal_checkpoint(TRUNCATE)") }
        return removed
    }

    public func markUndone(id: UUID) throws {
        try database.execute("UPDATE history SET status = ? WHERE id = ?",
                             [.text(HistoryEntry.Status.undone.rawValue), .text(id.uuidString)])
    }

    /// Column order matches `columns` above.
    private static func decode(_ row: [SQLiteValue]) -> HistoryEntry? {
        guard row.count == 14,
              case .text(let id) = row[0], let id = UUID(uuidString: id),
              case .text(let runID) = row[1], let runID = UUID(uuidString: runID),
              case .real(let date) = row[2],
              case .text(let ruleName) = row[3],
              case .text(let kind) = row[4], let kind = HistoryEntry.Kind(rawValue: kind),
              case .text(let original) = row[5],
              case .text(let result) = row[6],
              case .integer(let device) = row[7],
              case .integer(let inode) = row[8],
              case .integer(let size) = row[9],
              case .integer(let modified) = row[10],
              case .text(let folders) = row[11],
              let createdFolders = try? JSONDecoder().decode([String].self, from: Data(folders.utf8)),
              case .text(let status) = row[12], let status = HistoryEntry.Status(rawValue: status)
        else { return nil }
        let originalFolder: String? = if case .text(let folder) = row[13] { folder } else { nil }
        return HistoryEntry(
            id: id, runID: runID, date: Date(timeIntervalSinceReferenceDate: date), ruleName: ruleName, kind: kind,
            originalPath: original, resultPath: result,
            snapshot: FileSnapshot(device: UInt64(bitPattern: device), inode: UInt64(bitPattern: inode),
                                   size: size, modifiedNanoseconds: modified),
            createdFolders: createdFolders, status: status, originalFolder: originalFolder)
    }
}
