// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct RuleDraftError: LocalizedError, Equatable, Sendable {
    public let problems: [String]

    public var errorDescription: String? { problems.joined(separator: " ") }
}

/// Which kind of input a condition row needs in the editor.
public enum ConditionInput: Sendable { case text, number, kind }

/// One editable condition row. Every field exists at once so the editor can
/// switch a row's type without losing what was typed.
public struct ConditionDraft: Identifiable, Equatable, Sendable {
    public enum Field: String, CaseIterable, Identifiable, Sendable {
        case nameContains, nameStartsWith, nameEndsWith, extensionIs, kindIs
        case sizeAtLeast, sizeAtMost, modifiedBefore, modifiedWithin
        case downloadedFrom
        case addedBefore, addedWithin, createdBefore, createdWithin, openedBefore, openedWithin

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .nameContains: "Name contains"
            case .nameStartsWith: "Name starts with"
            case .nameEndsWith: "Name ends with"
            case .extensionIs: "Extension is one of"
            case .kindIs: "Kind is"
            case .sizeAtLeast: "Size is at least (MB)"
            case .sizeAtMost: "Size is at most (MB)"
            case .modifiedBefore: "Last modified more than (days ago)"
            case .modifiedWithin: "Last modified within (days)"
            case .downloadedFrom: "Downloaded from (site)"
            case .addedBefore: "Added more than (days ago)"
            case .addedWithin: "Added within (days)"
            case .createdBefore: "Created more than (days ago)"
            case .createdWithin: "Created within (days)"
            case .openedBefore: "Last opened more than (days ago)"
            case .openedWithin: "Last opened within (days)"
            }
        }

        public var input: ConditionInput {
            switch self {
            case .nameContains, .nameStartsWith, .nameEndsWith, .extensionIs, .downloadedFrom: .text
            case .kindIs: .kind
            case .sizeAtLeast, .sizeAtMost, .modifiedBefore, .modifiedWithin,
                 .addedBefore, .addedWithin, .createdBefore, .createdWithin, .openedBefore, .openedWithin: .number
            }
        }
    }

    public let id: UUID
    public var field: Field
    public var text: String
    public var number: Double
    public var kind: FileKind

    public init(field: Field = .nameContains, text: String = "", number: Double = 0, kind: FileKind = .pdf) {
        id = UUID()
        self.field = field
        self.text = text
        self.number = number
        self.kind = kind
    }

    init(_ condition: Condition) {
        let field = condition.editorField
        switch condition {
        case .nameContains(let text), .nameStartsWith(let text), .nameEndsWith(let text):
            self.init(field: field, text: text)
        case .extensionIs(let list):
            self.init(field: field, text: list.joined(separator: ", "))
        case .kindIs(let kind):
            self.init(field: field, kind: kind)
        case .sizeAtLeast(let bytes), .sizeAtMost(let bytes):
            self.init(field: field, number: Double(bytes) / Self.bytesPerMB)
        case .downloadedFrom(let site):
            self.init(field: field, text: site)
        case .modifiedBefore(let days), .modifiedWithin(let days),
             .addedBefore(let days), .addedWithin(let days),
             .createdBefore(let days), .createdWithin(let days),
             .openedBefore(let days), .openedWithin(let days):
            self.init(field: field, number: Double(days))
        }
    }

    /// Megabytes as Finder shows them (decimal).
    static let bytesPerMB = 1_000_000.0

    var extensions: [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespaces)).lowercased() }
            .filter { !$0.isEmpty }
    }

    private static let maxMegabytes: Double = 1_000_000_000
    private static let maxDays: Double = 365_000

    /// Nil when the row isn't filled in properly; `problem` says why.
    var condition: Condition? {
        guard problem(number: 1) == nil else { return nil }
        switch field {
        case .nameContains: return .nameContains(text: text)
        case .nameStartsWith: return .nameStartsWith(text: text)
        case .nameEndsWith: return .nameEndsWith(text: text)
        case .extensionIs: return .extensionIs(anyOf: extensions)
        case .kindIs: return .kindIs(kind: kind)
        case .sizeAtLeast: return .sizeAtLeast(bytes: Int64((number * Self.bytesPerMB).rounded()))
        case .sizeAtMost: return .sizeAtMost(bytes: Int64((number * Self.bytesPerMB).rounded()))
        case .modifiedBefore: return .modifiedBefore(daysAgo: Int(number.rounded()))
        case .modifiedWithin: return .modifiedWithin(days: Int(number.rounded()))
        case .downloadedFrom: return .downloadedFrom(site: DownloadSource.site(forTyped: text) ?? text)
        case .addedBefore: return .addedBefore(daysAgo: Int(number.rounded()))
        case .addedWithin: return .addedWithin(days: Int(number.rounded()))
        case .createdBefore: return .createdBefore(daysAgo: Int(number.rounded()))
        case .createdWithin: return .createdWithin(days: Int(number.rounded()))
        case .openedBefore: return .openedBefore(daysAgo: Int(number.rounded()))
        case .openedWithin: return .openedWithin(days: Int(number.rounded()))
        }
    }

    func problem(number position: Int) -> String? {
        switch field.input {
        case .text where field == .extensionIs:
            return extensions.isEmpty ? "Condition \(position) needs at least one extension." : nil
        case .text where field == .downloadedFrom:
            return DownloadSource.site(forTyped: text) == nil ? "Condition \(position) needs a site like dcu.ie." : nil
        case .text:
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Condition \(position) needs some text." : nil
        case .number:
            guard number.isFinite && number >= 0 else { return "Condition \(position) needs a number of 0 or more." }
            let limit = (field == .sizeAtLeast || field == .sizeAtMost) ? Self.maxMegabytes : Self.maxDays
            return number <= limit ? nil : "Condition \(position) number is too large."
        case .kind:
            return nil
        }
    }
}

extension Condition {
    /// The editor row this condition is edited with. One place, so the draft
    /// and the rule always name the same thing.
    var editorField: ConditionDraft.Field {
        switch self {
        case .nameContains: .nameContains
        case .nameStartsWith: .nameStartsWith
        case .nameEndsWith: .nameEndsWith
        case .extensionIs: .extensionIs
        case .kindIs: .kindIs
        case .sizeAtLeast: .sizeAtLeast
        case .sizeAtMost: .sizeAtMost
        case .downloadedFrom: .downloadedFrom
        case .modifiedBefore: .modifiedBefore
        case .modifiedWithin: .modifiedWithin
        case .addedBefore: .addedBefore
        case .addedWithin: .addedWithin
        case .createdBefore: .createdBefore
        case .createdWithin: .createdWithin
        case .openedBefore: .openedBefore
        case .openedWithin: .openedWithin
        }
    }
}

/// The rule editor's state: every field editable, validated in plain words,
/// and turned into a `Rule` only when it's valid.
public struct RuleDraft: Identifiable, Equatable, Sendable {
    public enum ActionKind: String, CaseIterable, Identifiable, Sendable {
        case moveToSubfolder, moveToFolder, trash
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .moveToSubfolder: "Move into a folder here"
            case .moveToFolder: "Move to another folder"
            case .trash: "Move to the Trash"
            }
        }
    }

    public let id: UUID
    public var name: String
    public var isEnabled: Bool
    public var match: MatchMode
    public var conditions: [ConditionDraft]
    public var actionKind: ActionKind
    /// Subfolder template (inside the watched folder, or inside `folderPath`).
    public var template: String
    public var folderPath: String

    /// A blank rule with one empty condition.
    public init() {
        id = UUID()
        name = ""
        isEnabled = true
        match = .all
        conditions = [ConditionDraft()]
        actionKind = .moveToSubfolder
        template = ""
        folderPath = ""
    }

    public init(_ rule: Rule) {
        id = rule.id
        name = rule.name
        isEnabled = rule.isEnabled
        match = rule.match
        conditions = rule.conditions.map(ConditionDraft.init)
        switch rule.action {
        case .moveToSubfolder(let template):
            actionKind = .moveToSubfolder
            self.template = template
            folderPath = ""
        case .moveToFolder(let path, let template):
            actionKind = .moveToFolder
            self.template = template ?? ""
            folderPath = path
        case .trash:
            actionKind = .trash
            template = ""
            folderPath = ""
        }
    }

    /// Everything that stops this draft from being saved, in plain words.
    public var problems: [String] {
        var problems: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { problems.append("Give the rule a name.") }
        if conditions.isEmpty { problems.append("Add at least one condition.") }
        for (offset, condition) in conditions.enumerated() {
            if let problem = condition.problem(number: offset + 1) { problems.append(problem) }
        }
        switch actionKind {
        case .moveToSubfolder:
            if let problem = templateProblem(template, required: true) { problems.append(problem) }
        case .moveToFolder:
            let expanded = (folderPath as NSString).expandingTildeInPath
            if !expanded.hasPrefix("/") { problems.append("Choose the folder to move files to.") }
            if let problem = templateProblem(template, required: false) { problems.append(problem) }
        case .trash:
            break
        }
        return problems
    }

    private func templateProblem(_ template: String, required: Bool) -> String? {
        let trimmed = template.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return required ? "Enter a folder name or template, like Invoices/{year}." : nil }
        let sample = FileInfo(url: URL(fileURLWithPath: "/example/sample.pdf"), type: .regularFile,
                              size: 0, created: Date(), modified: Date(), isBusy: false)
        do {
            _ = try PathTemplate.expand(trimmed, for: sample, calendar: .current)
            return nil
        } catch {
            return "The folder template is not valid: \(Self.describe(error))"
        }
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case PathTemplateError.emptySegment: return "it has an empty folder name (//)."
        case PathTemplateError.unclosedToken: return "a { has no matching }."
        case PathTemplateError.unknownToken(let token): return "{\(token)} is not a known token."
        case PathTemplateError.invalidSegment(let segment, let reason):
            return "\"\(segment)\" can't be a folder name (\(reason))."
        default: return String(describing: error)
        }
    }

    public func makeRule() throws(RuleDraftError) -> Rule {
        let problems = problems
        guard problems.isEmpty else { throw RuleDraftError(problems: problems) }
        let action: Action
        let trimmedTemplate = template.trimmingCharacters(in: .whitespaces)
        switch actionKind {
        case .moveToSubfolder: action = .moveToSubfolder(template: trimmedTemplate)
        case .moveToFolder: action = .moveToFolder(path: folderPath, subfolderTemplate: trimmedTemplate.isEmpty ? nil : trimmedTemplate)
        case .trash: action = .trash
        }
        return Rule(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), isEnabled: isEnabled,
                    match: match, conditions: conditions.compactMap(\.condition), action: action)
    }
}
