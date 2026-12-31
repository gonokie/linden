// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The suggestions going to one folder, so they can be reviewed and approved
/// together.
public struct SuggestionGroup: Identifiable, Sendable, Equatable {
    public let folderName: String
    public let suggestions: [Suggestion]

    public var id: String { folderName }
    /// New only if no file was matched to an existing folder of that name.
    public var isNewFolder: Bool { suggestions.allSatisfy(\.isNewFolder) }
    /// The least sure answer in the group, so a group never looks surer than
    /// its weakest file.
    public var lowestConfidence: SuggestionConfidence { suggestions.map(\.confidence).min() ?? .low }
}

extension [Suggestion] {
    /// Groups by destination folder: biggest groups first, then by name, with
    /// each group's files in the order given.
    public func groupedByFolder() -> [SuggestionGroup] {
        var order: [String] = []
        var byFolder: [String: [Suggestion]] = [:]
        for suggestion in self {
            if byFolder[suggestion.folderName] == nil { order.append(suggestion.folderName) }
            byFolder[suggestion.folderName, default: []].append(suggestion)
        }
        return order.map { SuggestionGroup(folderName: $0, suggestions: byFolder[$0] ?? []) }
            .sorted {
                $0.suggestions.count != $1.suggestions.count ? $0.suggestions.count > $1.suggestions.count
                    : $0.folderName.localizedStandardCompare($1.folderName) == .orderedAscending
            }
    }
}
