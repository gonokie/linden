// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum ConfigStoreError: Error, Equatable, Sendable {
    case newerVersion(Int)
}

/// Watched folders and their rules, as pretty-printed JSON that people can
/// read, back up, and share. Shared by the app and the `linden` tool.
public struct ConfigStore: Sendable {
    public static let currentVersion = 1
    public let url: URL

    public init(url: URL) { self.url = url }

    private struct File: Codable {
        // periphery:ignore - written to disk so later versions can migrate; read through VersionOnly
        var version: Int
        var folders: [WatchedFolder]
    }

    private struct VersionOnly: Decodable { var version: Int }

    /// The saved folders, or none if nothing was saved yet. A damaged file
    /// throws and is left untouched, so rules are never silently lost.
    public func load() throws -> [WatchedFolder] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        let version = try JSONDecoder().decode(VersionOnly.self, from: data).version
        guard version <= Self.currentVersion else { throw ConfigStoreError.newerVersion(version) }
        return try JSONDecoder().decode(File.self, from: data).folders
    }

    /// Writes atomically (a crash leaves the old file intact), readable and
    /// writable by the owner only.
    public func save(_ folders: [WatchedFolder]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(File(version: Self.currentVersion, folders: folders))
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
