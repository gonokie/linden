// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Seeing and restoring dismissed suggestions, and asking the model afresh.
extension LindenModel {
    /// Files in the folder still hidden because the user dismissed them:
    /// those that have changed or gone since are no longer hidden.
    public func dismissedFiles(in folderID: WatchedFolder.ID) -> [URL] {
        _ = dismissalVersion
        guard let index = suggestionIndex, let folder = folders.first(where: { $0.id == folderID }) else { return [] }
        do {
            return try index.dismissed(in: folder.url).compactMap { file in
                let url = URL(fileURLWithPath: file.path)
                return FileSnapshot.take(url) == file.snapshot ? url : nil
            }
        } catch {
            lastError = "Couldn't read dismissed suggestions: \(error)"
            return []
        }
    }

    /// Un-dismisses the file and looks for suggestions again, so it's back
    /// in the list.
    public func restoreDismissed(_ url: URL, in folderID: WatchedFolder.ID) async {
        do {
            try suggestionIndex?.restore(url)
        } catch {
            lastError = "Couldn't restore the suggestion: \(error)"
            return
        }
        dismissalVersion += 1
        await findSuggestions(in: folderID)
    }

    /// Forgets the folder's remembered answers and asks the model again about
    /// every file, so suggestions keep up with folders added or reorganized.
    /// Dismissed files stay hidden.
    public func refreshSuggestions(in folderID: WatchedFolder.ID) async {
        guard let folder = folders.first(where: { $0.id == folderID }) else { return }
        cancelRuns(in: folderID)
        do {
            try suggestionIndex?.forgetAnswers(in: folder.url)
        } catch {
            lastError = "Couldn't refresh suggestions: \(error)"
            return
        }
        suggestionResults[folderID] = nil
        await findSuggestions(in: folderID)
    }
}
