// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SQLite3

struct SQLiteError: Error, Equatable, CustomStringConvertible {
    let code: Int32
    let message: String
    var description: String { "SQLite error \(code): \(message)" }
}

enum SQLiteValue: Equatable {
    case integer(Int64)
    case real(Double)
    case text(String)
    case null
}

/// A deliberately small wrapper around the SQLite that ships with macOS.
/// Every value goes through a bound parameter, never string concatenation.
/// Not thread-safe: one connection per owner.
final class SQLiteDatabase {
    private var handle: OpaquePointer?
    /// Tells SQLite to copy bound strings immediately.
    static let busyTimeoutMilliseconds: Int32 = 5000
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Opens or creates the database. File databases are made readable and
    /// writable by their owner only, since history holds file paths.
    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        // SQLite gives the WAL and shared-memory files the database's mode,
        // so a database that starts owner-only keeps them owner-only too.
        if path != ":memory:" { PrivateFiles.createFile(at: path) }
        let status = sqlite3_open_v2(path, &handle, flags, nil)
        guard status == SQLITE_OK else {
            let error = SQLiteError(code: status, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open")
            sqlite3_close(handle)
            throw error
        }
        // The app and the CLI can share a database: wait for the other
        // writer rather than failing (a failed history write reverts a move).
        sqlite3_busy_timeout(handle, Self.busyTimeoutMilliseconds)
        if path != ":memory:" {
            try execute("PRAGMA journal_mode = WAL")
            PrivateFiles.restrictDatabase(at: path)
        }
        try execute("PRAGMA foreign_keys = ON")
    }

    deinit { sqlite3_close(handle) }

    func execute(_ sql: String, _ parameters: [SQLiteValue] = []) throws {
        _ = try query(sql, parameters)
    }

    @discardableResult
    func query(_ sql: String, _ parameters: [SQLiteValue] = []) throws -> [[SQLiteValue]] {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        defer { sqlite3_finalize(statement) }

        for (offset, value) in parameters.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .integer(let number): try check(sqlite3_bind_int64(statement, index, number))
            case .real(let number): try check(sqlite3_bind_double(statement, index, number))
            case .text(let text): try check(sqlite3_bind_text(statement, index, text, -1, Self.transient))
            case .null: try check(sqlite3_bind_null(statement, index))
            }
        }

        var rows: [[SQLiteValue]] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { try check(status); break }
            rows.append((0..<sqlite3_column_count(statement)).map { column(statement, $0) })
        }
        return rows
    }

    /// Runs several statements with no parameters (schema migrations only).
    func executeScript(_ sql: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(handle, sql, nil, nil, &message)
        defer { sqlite3_free(message) }
        guard status == SQLITE_OK else {
            throw SQLiteError(code: status, message: message.map { String(cString: $0) } ?? "unknown")
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func column(_ statement: OpaquePointer?, _ index: Int32) -> SQLiteValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER: return .integer(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT: return .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT: return .text(String(cString: sqlite3_column_text(statement, index)))
        default: return .null
        }
    }

    private func check(_ status: Int32) throws {
        guard status == SQLITE_OK || status == SQLITE_ROW || status == SQLITE_DONE else {
            throw SQLiteError(code: status, message: String(cString: sqlite3_errmsg(handle)))
        }
    }
}
