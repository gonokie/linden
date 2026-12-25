// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension LindenModel {
    public func availability(of id: WatchedFolder.ID) -> FolderAvailability {
        unavailableFolders[id] ?? .available
    }

    /// Checks every watched folder; call at launch, on wake, and when drives
    /// mount or unmount. Folders that came back are watched again.
    public func checkFolders() {
        var next: [WatchedFolder.ID: FolderAvailability] = [:]
        for folder in folders {
            let availability = FolderAvailability.check(folder.url, bookmark: folder.bookmark)
            if availability != .available { next[folder.id] = availability }
        }
        let cameBack = folders.filter { unavailableFolders[$0.id] != nil && next[$0.id] == nil }
        unavailableFolders = next
        guard !cameBack.isEmpty else { return }
        // FSEvents can't watch a folder that doesn't exist: start again.
        service.setFolders(folders)
        if isWatching {
            for folder in cameBack where folder.isEnabled { schedulePreparation(folder.id) }
        }
    }

    /// Points a folder that was renamed, moved, or lost at `url`, keeping its
    /// rules and settings.
    @discardableResult
    public func relocateFolder(_ id: WatchedFolder.ID, to url: URL) -> Bool {
        guard FolderAvailability.check(url, bookmark: nil) == .available else {
            lastError = "\(url.lastPathComponent) is not a folder."
            return false
        }
        let path = FolderAutomation.canonicalPath(url)
        guard !folders.contains(where: { $0.id != id && FolderAutomation.canonicalPath($0.url) == path }) else {
            lastError = "Linden is already watching \(url.lastPathComponent)."
            return false
        }
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return false }
        var updated = folders
        let standardized = url.standardizedFileURL
        updated[index].url = standardized
        updated[index].bookmark = FolderAvailability.bookmark(for: standardized)
        // Suggestions name files at the old place.
        cancelRuns(in: id)
        suggestionResults[id] = nil
        settled[id] = nil
        guard commit(updated) else { return false }
        checkFolders()
        return true
    }
}
