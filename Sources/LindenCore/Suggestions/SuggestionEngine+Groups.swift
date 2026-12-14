// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension SuggestionEngine {
    /// The files no rule matches, grouped (`SeriesGrouper`), newest first,
    /// without dismissed files, each with its remembered answer if any.
    func pendingGroups(_ unmatched: [FileInfo]) -> [PendingGroup] {
        Self.newestFirst(SeriesGrouper.group(unmatched)).compactMap { group in
            let members = undismissed(group)
            guard !members.isEmpty else { return nil }
            let cached = cachedDecision(for: members)
            return PendingGroup(members: members, cached: cached, failedRecently: cached == nil && failedRecently(members))
        }
    }

    struct PendingGroup {
        let members: [FileInfo]
        let cached: Decision?
        let failedRecently: Bool
        var needsModel: Bool { cached == nil && !failedRecently }
    }

    private func undismissed(_ group: [FileInfo]) -> [FileInfo] {
        group.filter { info in
            guard let index, let snapshot = info.snapshot else { return true }
            return !((try? index.isDismissed(info.url, snapshot: snapshot)) ?? false)
        }
    }

    static func newestFirst(_ groups: [[FileInfo]]) -> [[FileInfo]] {
        groups.enumerated().sorted { first, second in
            let newest = (first.element.map(\.modified).max() ?? .distantPast, second.element.map(\.modified).max() ?? .distantPast)
            return newest.0 != newest.1 ? newest.0 > newest.1 : first.offset < second.offset
        }.map(\.element)
    }
}
