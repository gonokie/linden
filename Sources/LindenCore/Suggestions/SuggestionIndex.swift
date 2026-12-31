// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// A remembered suggestion for one file, before validation against today's
/// folder (the engine re-validates every time it's used).
public struct CachedAnswer: Sendable, Equatable {
    public let folderName: String
    public let isNewFolder: Bool
    public let confidence: SuggestionConfidence
    public let reason: String
    /// The kind of document the model saw, so later files of that kind can
    /// follow it (see `DocumentKind.keepsTogether`).
    public let kind: DocumentKind?

    public init(folderName: String, isNewFolder: Bool, confidence: SuggestionConfidence, reason: String,
                kind: DocumentKind? = nil) {
        self.folderName = folderName
        self.isNewFolder = isNewFolder
        self.confidence = confidence
        self.reason = reason
        self.kind = kind
    }
}

/// Remembers the model's answer per file, keyed by path and snapshot, so
/// suggestions can be prepared in the background and shown instantly, and a
/// file gets the same answer until it changes. Also remembers dismissals.
///
/// Stores only the folder name, confidence, and the model's one-line reason;
/// never file contents. The file is readable by its owner only, and answers
/// for files that are gone are pruned.
public final class SuggestionIndex: @unchecked Sendable {
    /// Answers older than this are asked again, so they keep up with new folders.
    static let maxAge: TimeInterval = 7 * 86_400
    /// A file the model failed on is tried again after this, or when it changes.
    static let failureRetry: TimeInterval = 3_600
    private static let currentSchemaVersion = 4
    private let lock = NSLock()
    private let database: SQLiteDatabase

    public init(url: URL) throws {
        try PrivateFiles.prepareFolder(url.deletingLastPathComponent())
        database = try SQLiteDatabase(path: url.path)
        try migrate()
    }

    private init(database: SQLiteDatabase) throws {
        self.database = database
        try migrate()
    }

    public static func inMemory() throws -> SuggestionIndex {
        try SuggestionIndex(database: SQLiteDatabase(path: ":memory:"))
    }

    /// Version 1: answers. Version 2: the kind of each answered file.
    /// Version 3: whether the model refused the file.
    /// Version 4: the model identifier that produced each answer.
    private func migrate() throws {
        guard case .integer(let version) = try database.query("PRAGMA user_version").first?.first,
              version < Self.currentSchemaVersion else { return }
        try database.transaction {
            if version < 1 { try createAnswers() }
            if version < 2 { try database.execute("ALTER TABLE answers ADD COLUMN kind TEXT") }
            if version < 3 { try database.execute("ALTER TABLE answers ADD COLUMN refused INTEGER NOT NULL DEFAULT 0") }
            if version < 4 {
                try database.execute("ALTER TABLE answers ADD COLUMN model_id TEXT NOT NULL DEFAULT 'apple-intelligence'")
            }
            try database.execute("PRAGMA user_version = \(Self.currentSchemaVersion)")   // an Int, not user input
        }
    }

    private func createAnswers() throws {
        try database.executeScript("""
            CREATE TABLE answers (
                path TEXT PRIMARY KEY,
                parent TEXT NOT NULL,
                device INTEGER NOT NULL,
                inode INTEGER NOT NULL,
                size INTEGER NOT NULL,
                modified_ns INTEGER NOT NULL,
                folder TEXT,
                is_new INTEGER NOT NULL DEFAULT 0,
                confidence TEXT,
                reason TEXT,
                stored REAL NOT NULL,      -- seconds since 2001-01-01
                dismissed INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX answers_parent ON answers(parent);
            """)
    }

    /// Folders are keyed by their real path, so /var/… and /private/var/…
    /// (or any other spelling through a link) are the same folder.
    private static func folderKey(_ folder: URL) -> String {
        guard let resolved = realpath(folder.path, nil) else { return folder.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func snapshotValues(_ snapshot: FileSnapshot) -> [SQLiteValue] {
        [.integer(Int64(bitPattern: snapshot.device)), .integer(Int64(bitPattern: snapshot.inode)),
         .integer(snapshot.size), .integer(snapshot.modifiedNanoseconds)]
    }

    private static let matchesSnapshot = "device = ? AND inode = ? AND size = ? AND modified_ns = ?"

    public func answer(for url: URL, snapshot: FileSnapshot,
                       modelID: String = ModelChoice.appleIntelligence.cacheIdentifier,
                       now: Date = Date()) throws -> CachedAnswer? {
        let rows = try lock.withLock {
            try database.query("""
                SELECT folder, is_new, confidence, reason, kind FROM answers
                WHERE path = ? AND \(Self.matchesSnapshot) AND dismissed = 0 AND model_id = ?
                      AND folder IS NOT NULL AND stored >= ?
                """, [.text(url.path)] + snapshotValues(snapshot)
                    + [.text(modelID), .real(now.addingTimeInterval(-Self.maxAge).timeIntervalSinceReferenceDate)])
        }
        guard let row = rows.first, case .text(let folder) = row[0], case .integer(let isNew) = row[1],
              case .text(let rawConfidence) = row[2], let confidence = SuggestionConfidence(rawValue: rawConfidence),
              case .text(let reason) = row[3] else { return nil }
        var kind: DocumentKind?
        if case .text(let raw) = row[4] { kind = DocumentKind(rawValue: raw) }
        return CachedAnswer(folderName: folder, isNewFolder: isNew != 0, confidence: confidence, reason: reason, kind: kind)
    }

    public func store(_ answer: CachedAnswer, for url: URL, snapshot: FileSnapshot,
                      modelID: String = ModelChoice.appleIntelligence.cacheIdentifier,
                      now: Date = Date()) throws {
        try lock.withLock {
            try database.execute("""
                INSERT OR REPLACE INTO answers (path, parent, device, inode, size, modified_ns,
                                                folder, is_new, confidence, reason, stored, dismissed, kind, model_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)
                """, [.text(url.path), .text(Self.folderKey(url.deletingLastPathComponent()))] + snapshotValues(snapshot) + [
                    .text(answer.folderName), .integer(answer.isNewFolder ? 1 : 0), .text(answer.confidence.rawValue),
                    .text(String(answer.reason.prefix(300))), .real(now.timeIntervalSinceReferenceDate),
                    answer.kind.map { .text($0.rawValue) } ?? .null, .text(modelID),
                ])
        }
    }

    /// Remembers that the model gave no usable answer for the file, so runs
    /// move on instead of asking about it again and again.
    public func storeFailure(for url: URL, snapshot: FileSnapshot,
                             modelID: String = ModelChoice.appleIntelligence.cacheIdentifier,
                             now: Date = Date()) throws {
        try lock.withLock {
            try database.execute("""
                INSERT OR REPLACE INTO answers (path, parent, device, inode, size, modified_ns, stored, dismissed, model_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?)
                """, [.text(url.path), .text(Self.folderKey(url.deletingLastPathComponent()))] + snapshotValues(snapshot)
                    + [.real(now.timeIntervalSinceReferenceDate), .text(modelID)])
        }
    }

    public func failedRecently(_ url: URL, snapshot: FileSnapshot,
                               modelID: String = ModelChoice.appleIntelligence.cacheIdentifier,
                               now: Date = Date()) throws -> Bool {
        try lock.withLock {
            try !database.query("""
                SELECT 1 FROM answers
                WHERE path = ? AND \(Self.matchesSnapshot) AND dismissed = 0 AND refused = 0 AND model_id = ?
                      AND folder IS NULL AND stored >= ?
                """, [.text(url.path)] + snapshotValues(snapshot)
                    + [.text(modelID), .real(now.addingTimeInterval(-Self.failureRetry).timeIntervalSinceReferenceDate)]).isEmpty
        }
    }

    /// Remembers that the model refused this file, so Linden won't ask again
    /// until the file changes.
    public func storeRefusal(for url: URL, snapshot: FileSnapshot,
                             modelID: String = ModelChoice.appleIntelligence.cacheIdentifier,
                             now: Date = Date()) throws {
        try lock.withLock {
            try database.execute("""
                INSERT OR REPLACE INTO answers (path, parent, device, inode, size, modified_ns, stored, dismissed, refused, model_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, 0, 1, ?)
                """, [.text(url.path), .text(Self.folderKey(url.deletingLastPathComponent()))] + snapshotValues(snapshot)
                    + [.real(now.timeIntervalSinceReferenceDate), .text(modelID)])
        }
    }

    public func wasRefused(_ url: URL, snapshot: FileSnapshot,
                           modelID: String = ModelChoice.appleIntelligence.cacheIdentifier) throws -> Bool {
        try lock.withLock {
            try !database.query("""
                SELECT 1 FROM answers
                WHERE path = ? AND \(Self.matchesSnapshot) AND dismissed = 0 AND refused = 1 AND model_id = ?
                """, [.text(url.path)] + snapshotValues(snapshot) + [.text(modelID)]).isEmpty
        }
    }

    /// Hides the file from suggestions until it changes.
    public func dismiss(_ url: URL, snapshot: FileSnapshot) throws {
        try lock.withLock {
            try database.execute("""
                INSERT OR REPLACE INTO answers (path, parent, device, inode, size, modified_ns, stored, dismissed)
                VALUES (?, ?, ?, ?, ?, ?, ?, 1)
                """, [.text(url.path), .text(Self.folderKey(url.deletingLastPathComponent()))] + snapshotValues(snapshot)
                    + [.real(Date().timeIntervalSinceReferenceDate)])
        }
    }

    public func isDismissed(_ url: URL, snapshot: FileSnapshot) throws -> Bool {
        try lock.withLock {
            try !database.query("SELECT 1 FROM answers WHERE path = ? AND \(Self.matchesSnapshot) AND dismissed = 1",
                                [.text(url.path)] + snapshotValues(snapshot)).isEmpty
        }
    }

    /// Files directly in `folder` the user dismissed, with each file as it
    /// was then; it stays hidden only while it's unchanged.
    public func dismissed(in folder: URL) throws -> [(path: String, snapshot: FileSnapshot)] {
        let rows = try lock.withLock {
            try database.query("""
                SELECT path, device, inode, size, modified_ns FROM answers
                WHERE parent = ? AND dismissed = 1 ORDER BY path
                """, [.text(Self.folderKey(folder))])
        }
        return rows.compactMap { row in
            guard case .text(let path) = row[0], case .integer(let device) = row[1], case .integer(let inode) = row[2],
                  case .integer(let size) = row[3], case .integer(let modified) = row[4] else { return nil }
            return (path, FileSnapshot(device: UInt64(bitPattern: device), inode: UInt64(bitPattern: inode),
                                       size: size, modifiedNanoseconds: modified))
        }
    }

    /// Un-dismisses the file, so it's suggested again.
    public func restore(_ url: URL) throws {
        try lock.withLock { try database.execute("DELETE FROM answers WHERE path = ? AND dismissed = 1", [.text(url.path)]) }
    }

    /// Forgets every remembered answer for files directly in `folder`, so the
    /// model is asked again; dismissals are kept.
    public func forgetAnswers(in folder: URL) throws {
        try lock.withLock {
            try database.execute("DELETE FROM answers WHERE parent = ? AND dismissed = 0", [.text(Self.folderKey(folder))])
        }
    }

    /// New folders already suggested for files directly in `folder`, with
    /// those files' names, so later files can be offered the same folder.
    public func newFolders(in folder: URL,
                           modelID: String = ModelChoice.appleIntelligence.cacheIdentifier) throws -> [FolderProfile] {
        let rows = try lock.withLock {
            try database.query("""
                SELECT folder, path FROM answers
                WHERE parent = ? AND is_new = 1 AND dismissed = 0 AND model_id = ? ORDER BY folder, path
                """, [.text(Self.folderKey(folder)), .text(modelID)])
        }
        var order: [String] = []
        var names: [String: [String]] = [:]
        for row in rows {
            guard case .text(let name) = row[0], case .text(let path) = row[1] else { continue }
            if names[name] == nil { order.append(name) }
            names[name, default: []].append((path as NSString).lastPathComponent)
        }
        return order.map { FolderProfile(name: $0, sampleNames: Array(names[$0, default: []].prefix(6))) }
    }

    /// For each kind of file answered in `folder`, the folder most of them
    /// were suggested for, so a later run (or a later batch) keeps them
    /// together instead of starting a new folder.
    public func kindFolders(in folder: URL,
                            modelID: String = ModelChoice.appleIntelligence.cacheIdentifier) throws -> [DocumentKind: String] {
        let rows = try lock.withLock {
            try database.query("""
                SELECT kind, folder FROM answers
                WHERE parent = ? AND kind IS NOT NULL AND folder IS NOT NULL AND dismissed = 0 AND model_id = ?
                GROUP BY kind, folder ORDER BY COUNT(*) DESC, MIN(stored)
                """, [.text(Self.folderKey(folder)), .text(modelID)])
        }
        var result: [DocumentKind: String] = [:]
        for row in rows {
            guard case .text(let raw) = row[0], let kind = DocumentKind(rawValue: raw), case .text(let name) = row[1],
                  result[kind] == nil else { continue }
            result[kind] = name
        }
        return result
    }

    /// Forgets files directly in `folder` that aren't in `paths`.
    public func prune(in folder: URL, keeping paths: Set<String>) throws {
        try lock.withLock {
            let rows = try database.query("SELECT path FROM answers WHERE parent = ?", [.text(Self.folderKey(folder))])
            try database.transaction {
                for row in rows {
                    guard case .text(let path) = row[0], !paths.contains(path) else { continue }
                    try database.execute("DELETE FROM answers WHERE path = ?", [.text(path)])
                }
            }
        }
    }
}
