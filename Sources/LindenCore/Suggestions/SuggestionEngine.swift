// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// What the model is told about one file. Deliberately small.
public struct FileSample: Sendable, Equatable {
    public let name: String
    public let kind: FileKind
    public let size: Int64
    public let created: Date
    /// Opening text of text files and PDFs, cleaned; nil for anything else.
    public let excerpt: String?
    /// Other files in the same series (see `SeriesGrouper`), decided together.
    public let relatedNames: [String]
    /// The site it was downloaded from (validated domain), if recorded.
    public let source: String?

    public init(name: String, kind: FileKind, size: Int64, created: Date, excerpt: String?,
                relatedNames: [String] = [], source: String? = nil) {
        self.name = name
        self.kind = kind
        self.size = size
        self.created = created
        self.excerpt = excerpt
        self.relatedNames = relatedNames
        self.source = source
    }

    func replacingExcerpt(_ excerpt: String?) -> FileSample {
        FileSample(name: name, kind: kind, size: size, created: created, excerpt: excerpt, relatedNames: relatedNames, source: source)
    }
}

/// An existing folder as the model sees it: its name and a few of the
/// names inside, so it can judge the folder's topic rather than guess from
/// the name alone.
public struct FolderProfile: Sendable, Equatable {
    public let name: String
    public let sampleNames: [String]
    /// How many files inside came from each download site.
    public let sites: [String: Int]
    /// The opening words of up to three files inside (untrusted file text,
    /// kept in memory only), so a folder of "1.png, 2.png" still has a topic.
    public let contentHints: [String]

    public init(name: String, sampleNames: [String], sites: [String: Int] = [:], contentHints: [String] = []) {
        self.name = name
        self.sampleNames = sampleNames
        self.sites = sites
        self.contentHints = contentHints
    }
}

public enum SuggestionConfidence: String, Sendable, Codable, Comparable, CaseIterable {
    case low, medium, high

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!   // swiftlint:disable:this force_unwrapping
    }
}

/// The model's raw answer. Untrusted until `SuggestionEngine` validates it.
public struct FolderProposal: Sendable, Equatable {
    public let folder: String
    public let confidence: SuggestionConfidence
    public let reason: String

    public init(folder: String, confidence: SuggestionConfidence, reason: String) {
        self.folder = folder
        self.confidence = confidence
        self.reason = reason
    }
}

/// The model's pick among existing folders.
public struct FolderChoice: Sendable, Equatable {
    /// Exactly one of the offered names, or nil for "none of these".
    public let folder: String?
    /// A few words on what the file is, used to explain the suggestion.
    public let fileIs: String
    /// The kind of document, from a fixed list, if the suggester says.
    public let kind: DocumentKind?

    public init(folder: String?, fileIs: String, kind: DocumentKind? = nil) {
        self.folder = folder
        self.fileIs = fileIs
        self.kind = kind
    }
}

/// Failures from a `FolderSuggester` that change how `SuggestionEngine`
/// handles the file or the rest of the run.
enum FolderSuggesterError: Error, Sendable, Equatable {
    /// The model refused to process this file (for example, Apple
    /// Intelligence's safety guardrail).
    case refused
    /// The model is temporarily throttled (for example, background
    /// rate-limiting). Stop the run without parking files.
    case rateLimited
}

/// Anything that can suggest folders: Apple's on-device model in the app, a
/// scripted fake in tests. Linden asks in small steps a small model handles
/// well, and decides the confidence itself.
public protocol FolderSuggester: Sendable {
    /// Step 1, a forced choice: the best existing folder, or none.
    func chooseExisting(for file: FileSample, among folders: [FolderProfile]) async throws -> FolderChoice
    /// Step 2, yes or no: does the file belong with what's already in this
    /// folder? Nil if this suggester can't check.
    func confirm(_ file: FileSample, belongsIn folder: FolderProfile) async throws -> Bool?
    /// Step 3, only when no existing folder fits: a name for a new folder.
    func proposeNewFolder(for file: FileSample, existingFolders: [FolderProfile]) async throws -> FolderProposal
}

/// A validated proposal, ready for the user to approve or dismiss.
public struct Suggestion: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let source: URL
    public let snapshot: FileSnapshot
    /// A single, validated folder name directly inside the watched folder.
    public let folderName: String
    public let isNewFolder: Bool
    /// The exact, conflict-free destination file URL.
    public let destination: URL
    public let confidence: SuggestionConfidence
    public let reason: String

    /// The approved suggestion as an ordinary planned step, so it gets every
    /// safety check the rules get (snapshot re-check, no overwrite, no links).
    public func plannedStep(root: URL) -> PlannedStep {
        PlannedStep(source: source, ruleName: "AI suggestion", operation: .move(to: destination),
                    sourceSnapshot: snapshot, boundary: root.standardizedFileURL.resolvingSymlinksInPath())
    }
}

public struct SuggestionProblem: Sendable, Hashable {
    public let url: URL
    public let message: String
}

public struct SuggestionResult: Sendable, Equatable {
    public var suggestions: [Suggestion] = []
    public var problems: [SuggestionProblem] = []
    /// How many groups of files the model was asked about (not remembered).
    public var asked = 0
    /// Whether files were left for a later run because of the limit.
    public var hasMore = false
    /// Files still waiting for the model: while a run goes on, those not yet
    /// asked about; at its end, those left for a later run.
    public var filesWaiting = 0
    /// True when the run stopped early because the model was rate-limited.
    public var wasRateLimited = false
}

/// Asks the model about files no rule matches, then treats every answer as
/// untrusted: one folder name, validated by `FolderName`, resolved by
/// `PathConfinement` (inside the watched folder, never through a link), and a
/// destination name that never overwrites. Moves nothing by itself.
public struct SuggestionEngine: Sendable {
    public let suggester: any FolderSuggester
    /// Most groups of files the model is asked about per run (remembered
    /// answers don't count); the on-device model takes a second or two each.
    public let limit: Int
    /// Most existing folders offered to the model for one file (see `FolderShortlist`).
    public static let shortlistSize = 8
    /// Remembered answers and dismissals; nil asks the model every time.
    public let index: SuggestionIndex?
    /// What files say, in memory, so folders aren't re-read every run.
    public let contentCache: ContentCache
    /// Identifies the active model in `SuggestionIndex` so switching models
    /// never mixes cached answers.
    let modelID: String

    public init(suggester: any FolderSuggester, limit: Int = 25, index: SuggestionIndex? = nil,
                contentCache: ContentCache = ContentCache(),
                modelID: String = ModelChoice.appleIntelligence.cacheIdentifier) {
        self.suggester = suggester
        self.limit = limit
        self.index = index
        self.contentCache = contentCache
        self.modelID = modelID
    }

    /// Newest files first. `progress` gets the results so far before the
    /// first question and after each answer from the model. Stops between answers when the task is cancelled.
    public func suggest(root: URL, rules: [Rule], now: Date = Date(),
                        progress: (@Sendable (SuggestionResult) async -> Void)? = nil) async throws -> SuggestionResult {
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let unmatched = try Self.unmatchedFiles(root: resolvedRoot, rules: rules, now: now)
        var folders = try await loadFolders(in: resolvedRoot)

        var result = SuggestionResult()
        var claimed = Set<String>()
        let groups = pendingGroups(unmatched)
        result.filesWaiting = groups.filter(\.needsModel).map(\.members.count).reduce(0, +)
        if result.filesWaiting > 0, let progress { await progress(result) }
        for group in groups {
            if let skipMessage = skipReason(for: group) {
                result.problems += group.members.map { SuggestionProblem(url: $0.url, message: skipMessage) }
                continue
            }
            if group.needsModel {
                guard result.asked < limit else {
                    result.hasMore = true
                    continue
                }
                try Task.checkCancellation()
                result.asked += 1
                result.filesWaiting -= group.members.count
            }
            guard try await apply(group, root: resolvedRoot, folders: &folders, claimed: &claimed, result: &result) else { break }
            if group.needsModel, let progress { await progress(result) }
        }
        if !Task.isCancelled {
            try? index?.prune(in: resolvedRoot, keeping: Set(unmatched.map(\.url.path)))
        }
        return result
    }

    private func skipReason(for group: PendingGroup) -> String? {
        if group.refused { return Self.refusedEarlier }
        if group.failedRecently { return Self.failedEarlier }
        return nil
    }

    /// Returns false when rate-limited so the caller stops the batch cleanly.
    private func apply(_ group: PendingGroup, root: URL, folders: inout RunFolders,
                       claimed: inout Set<String>, result: inout SuggestionResult) async throws -> Bool {
        let members = group.members
        do {
            let decision = group.needsModel ? try await decideWithFallback(await sample(for: members), folders: folders) : group.cached
            guard let decided = decision else { return true }
            let adjusted = folders.adjust(decided)
            try add(adjusted, for: members, root: root, claimed: &claimed, to: &result)
            remember(adjusted, for: members)
            folders.remember(adjusted, files: members.map(\.name))
        } catch is CancellationError {
            throw CancellationError()
        } catch FolderSuggesterError.rateLimited {
            result.wasRateLimited = true
            result.asked -= 1
            result.filesWaiting += members.count
            return false
        } catch FolderSuggesterError.refused {
            result.problems += members.map { SuggestionProblem(url: $0.url, message: Self.refusedEarlier) }
            rememberRefusal(for: members)
        } catch {
            let message = (error as? ModelError).map { "The model couldn't suggest a folder: \($0.underlying)" }
                ?? "Ignored an unusable suggestion: \(error)"
            result.problems += members.map { SuggestionProblem(url: $0.url, message: message) }
            rememberFailure(for: members)
        }
        return true
    }

    private func loadFolders(in root: URL) async throws -> RunFolders {
        let onDisk = await withContentHints(try Self.existingFolders(in: root), root: root)
        let remembered = ((try? index?.newFolders(in: root, modelID: modelID)) ?? [])
            .filter { new in !onDisk.contains { $0.name == new.name } }
        let kindFolders = ((try? index?.kindFolders(in: root, modelID: modelID)) ?? [:])
            .filter { $0.key.keepsTogether }
        return RunFolders(profiles: onDisk + remembered, proposedNew: Set(remembered.map(\.name)), kindFolders: kindFolders)
    }

    private func sample(for group: [FileInfo]) async -> FileSample {
        var excerpts: [String?] = []
        for info in group.prefix(4) { excerpts.append(await contentCache.read(info)) }
        excerpts += Array(repeating: nil, count: group.count - excerpts.count)
        let lead = excerpts.firstIndex { $0 != nil } ?? 0
        return FileSample(name: group[lead].name, kind: FileKind(for: group[lead]), size: group[lead].size,
                          created: group[lead].created, excerpt: excerpts[lead],
                          relatedNames: group.enumerated().filter { $0.offset != lead }.map(\.element.name),
                          source: group.lazy.compactMap { DownloadSource.site(of: $0.url) }.first)
    }

    public static let failedEarlier = "No usable suggestion earlier; Linden will try again in an hour or when the file changes."
    public static let refusedEarlier = "The model refused this file; Linden won't try again until it changes."

    /// Validates the folder against today's disk and adds one suggestion per file.
    private func add(_ decision: Decision, for group: [FileInfo], root: URL,
                     claimed: inout Set<String>, to result: inout SuggestionResult) throws {
        let folder = try PathConfinement.destination(root: root, folderName: decision.folderName)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue
        // From the disk today, not the answer: a remembered "new" folder may
        // have been made since (by approving another file into it).
        let isNew = !exists
        let confidence = isNew ? min(decision.confidence, .medium) : decision.confidence
        var suggestions: [Suggestion] = []
        var claiming = claimed
        for info in group {
            guard let snapshot = info.snapshot,
                  let destination = Planner.freeName(info.name, in: folder, claimed: claiming,
                                                     itemExists: Planner.entryExists)
            else { throw SuggestionEngineError.noFreeName }
            claiming.insert(destination.path)
            suggestions.append(Suggestion(id: UUID(), source: info.url, snapshot: snapshot, folderName: decision.folderName,
                                          isNewFolder: isNew, destination: destination, confidence: confidence,
                                          reason: decision.reason))
        }
        claimed = claiming
        result.suggestions += suggestions
    }

    struct ModelError: Error { let underlying: any Error }

    struct Decision {
        let folderName: String
        let isNew: Bool
        let confidence: SuggestionConfidence
        let reason: String
        /// From the model in this run, rather than remembered.
        var fresh = true
        /// The kind the model saw, so later files of that kind can follow.
        var kind: DocumentKind?
    }

    /// Asks in steps and works out Linden's own confidence; the model's
    /// self-rating is never more than an upper bound.
    /// - Download site shared with most files of one folder, and the yes/no
    ///   check agrees: high, without asking the model to choose.
    /// - Existing folder picked and confirmed by the yes/no check: high.
    /// - Existing folder picked but this suggester can't check: medium.
    /// - Pick rejected by the check: ask for a new folder instead. If that
    ///   still lands on the rejected folder, low, and the reason says so.
    /// - New folder: at most medium, since nothing corroborates it.
    func decide(_ sample: FileSample, folders: RunFolders) async throws -> Decision {
        // Shortcuts only for real folders, not ones invented earlier in the run.
        if let decision = try await siteDecision(sample, profiles: folders.onDisk) { return decision }
        let mention = Self.mention(name: sample.name, text: sample.excerpt ?? "", among: folders.onDisk)
        if let mention, mention.inName, let decision = try await nameMentionDecision(sample, folder: mention.folder) {
            return decision
        }
        let shortlist = FolderShortlist.rank(sample, among: folders.profiles, limit: Self.shortlistSize)
        let choice = shortlist.isEmpty ? nil : try await asking { try await suggester.chooseExisting(for: sample, among: shortlist) }
        let kind = choice?.kind
        if let decision = folders.sameKind(as: kind) { return decision }
        // A university named on a CV says less than the file being a CV.
        if let mention, !mention.inName, kind?.keepsTogether != true {
            return try await textMentionDecision(sample, folder: mention.folder, kind: kind)
        }
        var rejected: String?
        if let choice, let picked = choice.folder, let profile = shortlist.first(where: { $0.name == picked }) {
            let reason = Self.sentence(choice.fileIs) + " Similar files are already in \(picked)."
            switch try await confirmOrNil(sample, belongsIn: profile) {
            case true?: return Decision(folderName: picked, isNew: false, confidence: .high, reason: reason, kind: kind)
            case nil: return Decision(folderName: picked, isNew: false, confidence: .medium, reason: reason, kind: kind)
            case false?: rejected = picked
            }
        }
        if let kind, let decision = Self.kindFolder(kind, names: folders.profiles.map(\.name)) { return decision }
        var decision = try await newFolderDecision(sample, shortlist: shortlist, names: folders.profiles.map(\.name), rejected: rejected)
        decision.kind = kind
        return decision
    }

    private func newFolderDecision(_ sample: FileSample, shortlist: [FolderProfile], names: [String],
                                   rejected: String?) async throws -> Decision {
        let proposal = try await asking { try await suggester.proposeNewFolder(for: sample, existingFolders: shortlist) }
        let name = try FolderName.validate(proposal.folder)
        let reason = String(proposal.reason.prefix(300))
        let existing = names.first { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            ?? Self.snap(name, to: names)
        guard let existing else {
            return Decision(folderName: name, isNew: true, confidence: min(proposal.confidence, .medium), reason: reason)
        }
        if existing == rejected {
            return Decision(folderName: existing, isNew: false, confidence: .low,
                            reason: "Linden's check doubts this folder fits. " + reason)
        }
        return Decision(folderName: existing, isNew: false, confidence: min(proposal.confidence, .medium), reason: reason)
    }

    private func asking<T>(_ question: () async throws -> T) async throws -> T {
        do {
            return try await question()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as FolderSuggesterError {
            throw error
        } catch {
            throw ModelError(underlying: error)
        }
    }

    private static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard let first = trimmed.first else { return "" }
        return first.uppercased() + trimmed.dropFirst() + "."
    }
}

enum SuggestionEngineError: Error, Sendable {
    case noFreeName
}

extension SuggestionResult {
    /// What to tell the user when the run stopped before every file was
    /// looked at, or nil when it didn't.
    public var stopNote: String? {
        guard wasRateLimited else { return nil }
        let files = filesWaiting == 1 ? "1 file wasn't" : "\(filesWaiting) files weren't"
        return "Stopped early: the model is limiting requests, so \(files) looked at. Try again in a few minutes."
    }
}
