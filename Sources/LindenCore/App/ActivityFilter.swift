// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What Activity shows: entries whose file name, rule, or destination
/// contains the search text, with the chosen status.
public struct ActivityFilter: Sendable, Equatable {
    public enum Status: String, CaseIterable, Sendable, Identifiable {
        case all, active, undone

        public var id: Self { self }
        public var displayName: String {
            switch self {
            case .all: "All"
            case .active: "In Place"
            case .undone: "Undone"
            }
        }
    }

    public var text: String
    public var status: Status

    public init(text: String = "", status: Status = .all) {
        self.text = text
        self.status = status
    }

    /// What to say when nothing passes the filter. Nil when search text is
    /// what hides everything, so the standard "no results" message fits.
    public var emptyMessage: String? {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch status {
        case .all: return "No activity yet."
        case .active: return "No changes are still in place."
        case .undone: return "Nothing has been undone."
        }
    }

    public func apply(to entries: [HistoryEntry]) -> [HistoryEntry] {
        entries.filter(matches)
    }

    public func matches(_ entry: HistoryEntry) -> Bool {
        switch status {
        case .all: break
        case .active: guard entry.status == .applied else { return false }
        case .undone: guard entry.status == .undone else { return false }
        }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        let fields = [(entry.originalPath as NSString).lastPathComponent, entry.ruleName,
                      (entry.resultPath as NSString).deletingLastPathComponent]
        return fields.contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

extension [HistoryEntry] {
    /// How many changes from this run are still in place, so can be undone.
    public func appliedCount(inRun runID: UUID) -> Int {
        count { $0.runID == runID && $0.status == .applied }
    }
}

extension RunUndoReport {
    /// Why some files stayed where they are, or nil if the whole run was
    /// undone. `entries` supplies the file names.
    public func problem(in entries: [HistoryEntry]) -> String? {
        guard !failed.isEmpty else { return nil }
        let names = Dictionary(entries.map { ($0.id, ($0.originalPath as NSString).lastPathComponent) },
                               uniquingKeysWith: { first, _ in first })
        let reasons = failed.map { id, error in "\(names[id] ?? "a file"): \(error.explanation)" }.sorted()
        let total = undone.count + failed.count
        return "Linden didn't undo \(failed.count) of \(total) files. " + reasons.joined(separator: "; ") + "."
    }
}
