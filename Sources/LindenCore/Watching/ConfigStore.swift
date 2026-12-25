// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum ConfigStoreError: Error, Equatable, Sendable {
    case newerVersion(Int)
}

/// Everything persisted in `config.json`: watched folders, the chosen AI
/// model, and how long history is kept.
public struct AppConfig: Equatable, Sendable {
    var folders: [WatchedFolder]
    public var modelChoice: ModelChoice
    public var historyRetention: HistoryRetention

    init(folders: [WatchedFolder] = [], modelChoice: ModelChoice = .appleIntelligence,
         historyRetention: HistoryRetention = .standard) {
        self.folders = folders
        self.modelChoice = modelChoice
        self.historyRetention = historyRetention
    }
}

/// Watched folders, rules, and model choice as pretty-printed JSON that people
/// can read, back up, and share. Shared by the app and the `linden` tool.
public struct ConfigStore: Sendable {
    public static let currentVersion = 1
    public let url: URL

    public init(url: URL) { self.url = url }

    private struct File: Codable {
        // periphery:ignore - written to disk so later versions can migrate; read through VersionOnly
        var version: Int
        var folders: [WatchedFolder]
        var modelChoice: ModelChoice?
        var historyRetention: HistoryRetention?
    }

    private struct VersionOnly: Decodable { var version: Int }

    /// The saved configuration, or empty defaults if nothing was saved yet.
    /// A damaged file throws and is left untouched, so rules are never lost.
    public func loadConfig() throws -> AppConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return AppConfig() }
        let data = try Data(contentsOf: url)
        let version = try JSONDecoder().decode(VersionOnly.self, from: data).version
        guard version <= Self.currentVersion else { throw ConfigStoreError.newerVersion(version) }
        let file = try JSONDecoder().decode(File.self, from: data)
        return AppConfig(folders: file.folders, modelChoice: file.modelChoice ?? .appleIntelligence,
                         historyRetention: file.historyRetention ?? .standard)
    }

    /// Writes atomically (a crash leaves the old file intact), readable and
    /// writable by the owner only.
    func save(_ config: AppConfig) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let file = File(version: Self.currentVersion, folders: config.folders,
                        modelChoice: config.modelChoice == .appleIntelligence ? nil : config.modelChoice,
                        historyRetention: config.historyRetention == .standard ? nil : config.historyRetention)
        let data = try encoder.encode(file)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
