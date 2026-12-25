// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Whether a watched folder can be watched right now. FSEvents says nothing
/// about a folder that's gone, so Linden checks at launch, on wake, and when
/// drives come and go.
public enum FolderAvailability: Hashable, Sendable {
    case available
    case missing
    /// The folder is on a drive (under /Volumes) that isn't mounted.
    case driveNotConnected(String)
    /// The folder was renamed or moved; its bookmark found it here. Linden
    /// doesn't follow it on its own: the user confirms the new place.
    case moved(URL)

    /// Short wording for the sidebar, or nil when all is well.
    public var problem: String? {
        switch self {
        case .available: nil
        case .missing: "Not found"
        case .driveNotConnected(let name): "Drive \"\(name)\" not connected"
        case .moved(let url): "Moved to \(url.lastPathComponent)"
        }
    }

    /// A bookmark that can find the folder again after a rename or move.
    public static func bookmark(for folder: URL) -> Data? {
        try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    public static func check(_ folder: URL, bookmark: Data?) -> FolderAvailability {
        if isFolder(folder) { return .available }
        let parts = folder.standardizedFileURL.pathComponents
        if parts.count > 2, parts[1] == "Volumes", !isFolder(URL(fileURLWithPath: "/Volumes/\(parts[2])")) {
            return .driveNotConnected(parts[2])
        }
        if let found = resolve(bookmark), isFolder(found), !isInTrash(found) {
            return .moved(found)
        }
        return .missing
    }

    private static func resolve(_ bookmark: Data?) -> URL? {
        guard let bookmark else { return nil }
        var isStale = false
        return try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                        relativeTo: nil, bookmarkDataIsStale: &isStale)
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// ~/.Trash, or a drive's .Trashes: a folder dragged there isn't "moved".
    private static func isInTrash(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}
