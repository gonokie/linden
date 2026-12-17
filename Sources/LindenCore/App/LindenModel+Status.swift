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
