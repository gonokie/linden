// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum PathConfinementError: Error, Equatable, Sendable {
    case rootUnavailable
    case symbolicLink
    case notADirectory
    /// An app bundle or other package: a folder on disk, a single item in Finder.
    case package
    case escapesRoot
}

/// Turns a proposed folder name into a destination that is guaranteed to be a
/// direct child of a root folder the user chose.
///
/// This is a planning-time check. The executor must still re-check right
/// before acting, because the file system can change in between.
public enum PathConfinement {
    public static func destination(root: URL, folderName: String) throws -> URL {
        let name = try FolderName.validate(folderName)

        // The root itself may be a link the user chose on purpose (/var is
        // one), so resolve it once and work from the real location.
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedRoot.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PathConfinementError.rootUnavailable
        }

        let candidate = resolvedRoot.appendingPathComponent(name, isDirectory: true)

        // Inspect the entry itself without following it: a link named like
        // the target could point anywhere, even somewhere harmless today.
        if let attributes = try? FileManager.default.attributesOfItem(atPath: candidate.path),
           let type = attributes[.type] as? FileAttributeType {
            if type == .typeSymbolicLink { throw PathConfinementError.symbolicLink }
            if type != .typeDirectory { throw PathConfinementError.notADirectory }
            if isPackage(candidate) { throw PathConfinementError.package }
        }

        // Defense in depth: FolderName already makes escaping impossible.
        guard isInside(candidate, root: resolvedRoot) else { throw PathConfinementError.escapesRoot }
        return candidate
    }

    /// Whether `url` is an app bundle or other package (`.app`, `.pages`,
    /// `.rtfd`, …). Moving files into one can break it, so it's never a
    /// destination.
    static func isPackage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    }

    /// Whether `url` is strictly below `root`, comparing whole path
    /// components after removing `.` and `..` (so `/a/b2` is not inside `/a/b`).
    public static func isInside(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.pathComponents
        let base = root.standardizedFileURL.pathComponents
        return path.count > base.count && Array(path.prefix(base.count)) == base
    }
}
