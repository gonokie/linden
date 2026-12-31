// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Which files a rule being edited would pick up, worked out from files read
/// once when the editor opened, so typing never touches the disk.
public struct RuleMatchPreview: Equatable, Sendable {
    /// Names of the files this rule would take.
    public let matching: [String]
    /// Names of files it matches that an earlier rule takes first.
    public let takenEarlier: [String]

    public func summary(folder: String) -> String {
        let count = matching.count
        var text = count == 0 ? "Matches no files in \(folder) right now"
            : "Matches \(count) \(count == 1 ? "file" : "files") in \(folder)"
        if !takenEarlier.isEmpty {
            let more = takenEarlier.count
            text += " (\(more) more \(more == 1 ? "is" : "are") taken by an earlier rule)"
        }
        return text
    }
}

extension RuleDraft {
    /// The files among `files` the draft's conditions match, as the planner
    /// would see them (visible regular files only), with those an enabled
    /// rule in `earlier` takes first set apart. Nil until every condition is
    /// filled in, so a half-typed rule never shows a misleading count.
    public func preview(of files: [FileInfo], after earlier: [Rule], now: Date = Date()) -> RuleMatchPreview? {
        guard !conditions.isEmpty else { return nil }
        let parsed = conditions.compactMap(\.condition)
        guard parsed.count == conditions.count else { return nil }
        let rule = Rule(name: name, match: match, conditions: parsed, action: .trash)
        let earlier = earlier.filter(\.isEnabled)
        var matching: [String] = []
        var takenEarlier: [String] = []
        for file in files where file.type == .regularFile && !file.isHidden && rule.matches(file, now: now) {
            if earlier.contains(where: { $0.matches(file, now: now) }) {
                takenEarlier.append(file.name)
            } else {
                matching.append(file.name)
            }
        }
        return RuleMatchPreview(matching: matching, takenEarlier: takenEarlier)
    }
}

/// Common rules to start from; each opens in the editor to review first.
public enum RulePreset: CaseIterable, Identifiable, Sendable {
    case screenshots, invoices, oldInstallers

    public var id: Self { self }

    public var title: String {
        switch self {
        case .screenshots: "Screenshots by month"
        case .invoices: "Invoices by year"
        case .oldInstallers: "Old installers to the Trash"
        }
    }

    /// A new draft each time, so adding a preset twice gives two rules.
    public var draft: RuleDraft {
        var draft = RuleDraft()
        draft.name = title
        switch self {
        case .screenshots:
            draft.conditions = [ConditionDraft(field: .nameStartsWith, text: "Screenshot"),
                                ConditionDraft(field: .kindIs, kind: .image)]
            draft.template = "Screenshots/{year}-{month}"
        case .invoices:
            draft.conditions = [ConditionDraft(field: .nameContains, text: "invoice"),
                                ConditionDraft(field: .extensionIs, text: "pdf")]
            draft.template = "Invoices/{year}"
        case .oldInstallers:
            draft.conditions = [ConditionDraft(field: .extensionIs, text: "dmg, pkg"),
                                ConditionDraft(field: .addedBefore, number: 30)]
            draft.actionKind = .trash
        }
        return draft
    }
}

extension LindenModel {
    /// The entries directly in the folder, read once for the rule editor's
    /// preview. Entries that can't be read are left out.
    public func filesForPreview(in folderID: WatchedFolder.ID) -> [FileInfo] {
        guard let folder = folders.first(where: { $0.id == folderID }),
              let entries = try? FileManager.default.contentsOfDirectory(
                at: folder.url.standardizedFileURL.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)
        else { return [] }
        return entries.compactMap { try? FileInfo.read($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The rules checked before this one; a rule not yet saved goes last.
    public func rules(before ruleID: Rule.ID, in folderID: WatchedFolder.ID) -> [Rule] {
        guard let rules = folders.first(where: { $0.id == folderID })?.rules else { return [] }
        guard let index = rules.firstIndex(where: { $0.id == ruleID }) else { return rules }
        return Array(rules[..<index])
    }
}
