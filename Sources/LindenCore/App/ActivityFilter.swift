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

/// The changes Linden made at one time (one Run Now, approval, or automatic
/// pass), shown together in Activity.
public struct ActivityRun: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let entries: [HistoryEntry]

    /// When the run's newest change was made.
    public var date: Date { entries.map(\.date).max() ?? .distantPast }

    /// "PDFs · 2 files", "AI suggestion · 1 file", or "3 rules · 7 files".
    public var title: String {
        let rules = Set(entries.map(\.ruleName))
        let source = rules.count == 1 ? entries[0].ruleName : "\(rules.count) rules"
        return "\(source) · \(entries.count) \(entries.count == 1 ? "file" : "files")"
    }

    public var appliedCount: Int { entries.count { $0.status == .applied } }
    /// Undo Run only helps when it would undo more than one change.
    public var canUndoAsRun: Bool { appliedCount > 1 }
}

extension [HistoryEntry] {
    /// Groups entries by run, newest run first, keeping each run's entries
    /// in the order given.
    public func groupedByRun() -> [ActivityRun] {
        var order: [UUID] = []
        var byRun: [UUID: [HistoryEntry]] = [:]
        for entry in self {
            if byRun[entry.runID] == nil { order.append(entry.runID) }
            byRun[entry.runID, default: []].append(entry)
        }
        return order.map { ActivityRun(id: $0, entries: byRun[$0] ?? []) }
            .sorted { $0.date > $1.date }
    }
}

extension HistoryEntry {
    /// Where the file went, briefly: "Trash", the path inside the folder it
    /// came from ("Invoices/2026"), or the full path (with ~) elsewhere.
    public var destination: String {
        if kind == .trash { return "Trash" }
        let from = Self.withoutPrivate((originalPath as NSString).deletingLastPathComponent)
        let to = Self.withoutPrivate((resultPath as NSString).deletingLastPathComponent)
        if to == from { return (to as NSString).lastPathComponent }
        if to.hasPrefix(from + "/") { return String(to.dropFirst(from.count + 1)) }
        return (to as NSString).abbreviatingWithTildeInPath
    }

    /// /tmp, /var and /etc are links to /private/…, and history can record
    /// either spelling, so compare without it.
    private static func withoutPrivate(_ path: String) -> String {
        for top in ["/tmp", "/var", "/etc"] where path == "/private" + top || path.hasPrefix("/private" + top + "/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }
}
