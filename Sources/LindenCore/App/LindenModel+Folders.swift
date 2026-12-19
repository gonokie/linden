// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension LindenModel {
    /// Adds every folder among `urls`, such as items dropped from Finder.
    /// Returns the new folders' IDs; anything skipped is explained together
    /// in `lastError`.
    @discardableResult
    public func addFolders(_ urls: [URL]) -> [WatchedFolder.ID] {
        var added: [WatchedFolder.ID] = []
        var problems: [String] = []
        for url in urls {
            if addFolder(url), let folder = folders.last {
                added.append(folder.id)
            } else if let problem = lastError, !problems.contains(problem) {
                problems.append(problem)
            }
        }
        lastError = problems.isEmpty ? nil : problems.joined(separator: "\n")
        return added
    }

    /// Whether Linden already watches the folder at `url`.
    public func isWatching(folderAt url: URL) -> Bool {
        let path = FolderAutomation.canonicalPath(url)
        return folders.contains { FolderAutomation.canonicalPath($0.url) == path }
    }
}
