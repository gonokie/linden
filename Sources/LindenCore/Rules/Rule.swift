// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One test a file must pass. Pure: works only on `FileInfo`.
public enum Condition: Codable, Hashable, Sendable {
    case nameContains(text: String)
    case nameStartsWith(text: String)
    case nameEndsWith(text: String)
    case extensionIs(anyOf: [String])
    case kindIs(kind: FileKind)
    case sizeAtLeast(bytes: Int64)
    case sizeAtMost(bytes: Int64)
    case modifiedBefore(daysAgo: Int)
    case modifiedWithin(days: Int)
    /// Downloaded from a site, matched on its registrable domain, so
    /// "loop.dcu.ie" matches "dcu.ie". Files with no download record never match.
    case downloadedFrom(site: String)
    /// When the file arrived in the watched folder ("date added" in Finder).
    case addedBefore(daysAgo: Int)
    case addedWithin(days: Int)
    case createdBefore(daysAgo: Int)
    case createdWithin(days: Int)
    /// When the file was last opened, as the system recorded it.
    case openedBefore(daysAgo: Int)
    case openedWithin(days: Int)

    public func matches(_ file: FileInfo, now: Date) -> Bool {
        switch self {
        case .nameContains(let text), .nameStartsWith(let text), .nameEndsWith(let text):
            return Self.find(text, in: file.baseName, options: nameComparisonOptions)
        case .extensionIs(let extensions):
            let wanted = Set(extensions.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() })
            return !file.fileExtension.isEmpty && wanted.contains(file.fileExtension)
        case .kindIs(let kind):
            return FileKind(for: file) == kind
        case .sizeAtLeast(let bytes):
            return file.size >= bytes
        case .sizeAtMost(let bytes):
            return file.size <= bytes
        case .modifiedBefore(let days), .addedBefore(let days), .createdBefore(let days), .openedBefore(let days):
            return date(in: file).map { $0 < now.addingTimeInterval(-Double(days) * 86_400) } ?? false
        case .modifiedWithin(let days), .addedWithin(let days), .createdWithin(let days), .openedWithin(let days):
            return date(in: file).map { $0 >= now.addingTimeInterval(-Double(days) * 86_400) } ?? false
        case .downloadedFrom(let site):
            guard let wanted = DownloadSource.site(forTyped: site) else { return false }
            return file.downloadSite == wanted
        }
    }

    /// The date this condition compares. A file with no recorded date never
    /// matches, so an unopened file doesn't count as "opened recently".
    private func date(in file: FileInfo) -> Date? {
        switch self {
        case .modifiedBefore, .modifiedWithin: file.modified
        case .addedBefore, .addedWithin: file.added
        case .createdBefore, .createdWithin: file.created
        case .openedBefore, .openedWithin: file.lastOpened
        default: nil
        }
    }

    /// How a name condition compares: anywhere, at the start, or at the end.
    private var nameComparisonOptions: String.CompareOptions {
        switch self {
        case .nameStartsWith: .anchored
        case .nameEndsWith: [.anchored, .backwards]
        default: []
        }
    }

    /// True when the answer can change while nothing in the folder changes, so
    /// the folder has to be re-checked on a timer rather than on a file event.
    public var isTimeBased: Bool {
        switch self {
        case .modifiedBefore, .modifiedWithin,
             .addedBefore, .addedWithin,
             .createdBefore, .createdWithin,
             .openedBefore, .openedWithin:
            return true
        case .nameContains, .nameStartsWith, .nameEndsWith, .extensionIs, .kindIs,
             .sizeAtLeast, .sizeAtMost, .downloadedFrom:
            return false
        }
    }

    /// Case- and accent-insensitive search. Blank text never matches, so an
    /// unfinished rule can't accidentally match every file.
    private static func find(_ text: String, in name: String, options: String.CompareOptions) -> Bool {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return false }
        return name.range(of: needle, options: options.union([.caseInsensitive, .diacriticInsensitive])) != nil
    }
}

public enum MatchMode: String, Codable, Sendable {
    case all, any
}

public enum Action: Codable, Hashable, Sendable {
    /// Into a folder inside the watched folder, e.g. "Invoices/{year}".
    /// Every segment is validated, so it can never leave the watched folder.
    case moveToSubfolder(template: String)
    /// Into a folder the user picked anywhere (absolute or "~/..."), with an
    /// optional template for subfolders inside it.
    case moveToFolder(path: String, subfolderTemplate: String?)
    /// To the Trash, never a permanent delete.
    case trash
}

public struct Rule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var match: MatchMode
    public var conditions: [Condition]
    public var action: Action

    public init(id: UUID = UUID(), name: String, isEnabled: Bool = true, match: MatchMode = .all,
                conditions: [Condition], action: Action) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.match = match
        self.conditions = conditions
        self.action = action
    }

    /// No conditions means no match: an empty rule must never sweep a folder.
    public func matches(_ file: FileInfo, now: Date) -> Bool {
        guard !conditions.isEmpty else { return false }
        switch match {
        case .all: return conditions.allSatisfy { $0.matches(file, now: now) }
        case .any: return conditions.contains { $0.matches(file, now: now) }
        }
    }

    // JSON uses "enabled" and lets id, enabled, and match be left out.
    private enum CodingKeys: String, CodingKey {
        case id, name, isEnabled = "enabled", match, conditions, action
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        match = try container.decodeIfPresent(MatchMode.self, forKey: .match) ?? .all
        conditions = try container.decode([Condition].self, forKey: .conditions)
        action = try container.decode(Action.self, forKey: .action)
    }
}
