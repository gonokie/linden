// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Calls back into the main actor when the watcher finishes a run or sees a change.
@MainActor
final class ReportRelay {
    var handler: () -> Void = {}
    var changed: (URL) -> Void = { _ in }
}

extension LindenModel {
    /// What the Suggestions page shows while the model works on a folder,
    /// with how many files are still waiting; nil when it isn't working.
    public func suggestionStatus(for folderID: WatchedFolder.ID) -> String? {
        let preparing = preparingFolders.contains(folderID)
        guard isFindingSuggestions || preparing else { return nil }
        return Self.suggestionStatus(preparing: !isFindingSuggestions,
                                     filesWaiting: suggestionResults[folderID]?.filesWaiting ?? 0)
    }

    static func suggestionStatus(preparing: Bool, filesWaiting: Int) -> String {
        let doing = preparing ? "Preparing…" : "Finding…"
        guard filesWaiting > 0 else { return doing }
        return "\(doing) \(filesWaiting) \(filesWaiting == 1 ? "file" : "files") left"
    }
}

/// What's waiting and whether Linden is watching, for badges and the menu bar.
extension LindenModel {
    /// Suggestions waiting for approval across every watched folder.
    public var waitingSuggestionCount: Int {
        folders.reduce(0) { $0 + suggestions(for: $1.id).count }
    }

    /// One line for the menu bar: whether Linden is watching, and what's waiting.
    public var statusSummary: String {
        Self.statusSummary(watching: isWatching, folders: folders.count(where: \.isEnabled),
                           waiting: waitingSuggestionCount)
    }

    static func statusSummary(watching: Bool, folders: Int, waiting: Int) -> String {
        let state = if !watching {
            "Paused"
        } else if folders == 0 {
            "No folders to watch"
        } else {
            "Watching \(folders) \(folders == 1 ? "folder" : "folders")"
        }
        guard waiting > 0 else { return state }
        return "\(state) · \(waiting) \(waiting == 1 ? "suggestion" : "suggestions") waiting"
    }
}

extension LindenModel {
    /// Whether an Undo or an approval for this entry or suggestion is running.
    public func isInProgress(_ id: UUID) -> Bool { inProgress.contains(id) }
}
