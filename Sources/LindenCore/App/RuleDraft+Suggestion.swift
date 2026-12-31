// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension RuleDraft {
    /// Shortest shared name start kept as a condition; shorter ones match
    /// too much to mean anything.
    static let minimumPrefix = 3

    /// A starter rule that would send files like this one to the suggested
    /// folder, for the user to review before saving: AI suggests, rules
    /// decide. Conditions come from the site the file was downloaded from,
    /// the extensions of the files suggested for the same folder, and the
    /// start of the name those files share. Without a site or a shared name
    /// start, an empty "Name contains" condition is left to fill in: an
    /// extension alone would catch every file of that type, and nothing at
    /// all would catch everything.
    public init(suggestion: Suggestion, alongside others: [Suggestion] = [], site: String? = nil) {
        self.init()
        name = "Move to \(suggestion.folderName)"
        template = suggestion.folderName
        let similar = [suggestion] + others.filter { $0.folderName == suggestion.folderName && $0.id != suggestion.id }
        let names = similar.map(\.source.lastPathComponent)

        var starters: [ConditionDraft] = []
        if let site { starters.append(ConditionDraft(field: .downloadedFrom, text: site)) }
        if names.count > 1, let prefix = Self.sharedStart(of: names.map { ($0 as NSString).deletingPathExtension }) {
            starters.append(ConditionDraft(field: .nameStartsWith, text: prefix))
        }
        let extensions = Set(names.map { ($0 as NSString).pathExtension.lowercased() }.filter { !$0.isEmpty })
        let narrows = !starters.isEmpty
        if !extensions.isEmpty {
            starters.append(ConditionDraft(field: .extensionIs, text: extensions.sorted().joined(separator: ", ")))
        }
        if !narrows { starters.append(ConditionDraft(field: .nameContains)) }
        conditions = starters
    }

    /// The start every name shares, ignoring case, cut back to end on a
    /// letter so "Invoice_2024_0" becomes "Invoice". Nil if too short.
    static func sharedStart(of names: [String]) -> String? {
        guard var shared = names.first.map(Array.init) else { return nil }
        for name in names.dropFirst() {
            let count = zip(shared, name).prefix { $0.lowercased() == $1.lowercased() }.count
            shared = Array(shared.prefix(count))
        }
        while let last = shared.last, !last.isLetter { shared.removeLast() }
        return shared.count >= minimumPrefix ? String(shared) : nil
    }
}

extension LindenModel {
    /// A starter rule for a suggestion, using the other suggestions for the
    /// same folder and the site the file was downloaded from, if recorded.
    public func ruleDraft(from suggestion: Suggestion, alongside others: [Suggestion] = []) -> RuleDraft {
        RuleDraft(suggestion: suggestion, alongside: others, site: DownloadSource.site(of: suggestion.source))
    }
}
