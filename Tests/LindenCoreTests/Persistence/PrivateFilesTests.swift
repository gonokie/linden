// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

/// History, the suggestion index, and settings hold file names and paths:
/// only their owner may read them, sidecar files and folders included.
@Suite("Private files: Linden's data is readable by its owner only")
struct PrivateFilesTests {
    let tmp: TempDir
    init() throws { tmp = try TempDir() }

    func permissions(_ path: String) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
    }

    func loosen(_ paths: [String]) throws {
        for path in paths { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
    }

    @Test("History's WAL and shared-memory files are owner-only")
    func walSidecars() throws {
        let url = tmp.url.appendingPathComponent("Linden/history.sqlite")
        let store = try HistoryStore(url: url)
        try store.record(sampleEntry())
        for suffix in ["", "-wal", "-shm"] {
            #expect(try permissions(url.path + suffix) == 0o600, "history.sqlite\(suffix)")
        }
    }

    @Test("Files and folders left too open by an older Linden are tightened when opened")
    func tightensExisting() throws {
        let folder = tmp.url.appendingPathComponent("Linden", isDirectory: true)
        let url = folder.appendingPathComponent("history.sqlite")
        let first = try HistoryStore(url: url)
        try first.record(sampleEntry())
        let files = ["", "-wal", "-shm"].map { url.path + $0 }
        try loosen(files + [folder.path])

        let second = try HistoryStore(url: url)
        #expect(try second.entries(limit: 1).count == 1)
        for path in files { #expect(try permissions(path) == 0o600, "\(path)") }
        #expect(try permissions(folder.path) == 0o700)
    }

    @Test("The suggestion index's folder is tightened too")
    func suggestionIndexFolder() throws {
        let folder = tmp.url.appendingPathComponent("Linden", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try loosen([folder.path])
        _ = try SuggestionIndex(url: folder.appendingPathComponent("suggestions.sqlite"))
        #expect(try permissions(folder.path) == 0o700)
    }

    @Test("Saving settings tightens an existing folder and never leaves a readable copy behind")
    func configFolder() throws {
        let folder = tmp.url.appendingPathComponent("Linden", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try loosen([folder.path])
        let url = folder.appendingPathComponent("config.json")
        try ConfigStore(url: url).save(AppConfig())
        #expect(try permissions(folder.path) == 0o700)
        #expect(try permissions(url.path) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["config.json"])
        try ConfigStore(url: url).save(AppConfig(historyRetention: .forever))
        #expect(try ConfigStore(url: url).loadConfig().historyRetention == .forever)
    }
}
