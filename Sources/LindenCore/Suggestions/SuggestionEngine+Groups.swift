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
            let refused = cached == nil && wasRefused(members)
            let failed = cached == nil && !refused && failedRecently(members)
            return PendingGroup(members: members, cached: cached, refused: refused, failedRecently: failed)
        }
    }

    struct PendingGroup {
        let members: [FileInfo]
        let cached: Decision?
        let refused: Bool
        let failedRecently: Bool
        var needsModel: Bool { cached == nil && !refused && !failedRecently }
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

    /// The remembered answer, if every file in the group has the same one.
    func cachedDecision(for group: [FileInfo]) -> Decision? {
        guard let index else { return nil }
        let answers = group.map { info in info.snapshot.flatMap { try? index.answer(for: info.url, snapshot: $0, modelID: modelID) } }
        guard let first = answers.first ?? nil, answers.allSatisfy({ $0 == first }),
              let name = try? FolderName.validate(first.folderName) else { return nil }
        return Decision(folderName: name, isNew: first.isNewFolder, confidence: first.confidence, reason: first.reason,
                        fresh: false, kind: first.kind)
    }

    func failedRecently(_ group: [FileInfo]) -> Bool {
        guard let index else { return false }
        return group.allSatisfy { info in
            info.snapshot.map { (try? index.failedRecently(info.url, snapshot: $0, modelID: modelID)) ?? false } ?? false
        }
    }

    func wasRefused(_ group: [FileInfo]) -> Bool {
        guard let index else { return false }
        return group.allSatisfy { info in
            info.snapshot.map { (try? index.wasRefused(info.url, snapshot: $0, modelID: modelID)) ?? false } ?? false
        }
    }

    func rememberFailure(for group: [FileInfo]) {
        guard let index else { return }
        for info in group {
            guard let snapshot = info.snapshot else { continue }
            try? index.storeFailure(for: info.url, snapshot: snapshot, modelID: modelID)
        }
    }

    func rememberRefusal(for group: [FileInfo]) {
        guard let index else { return }
        for info in group {
            guard let snapshot = info.snapshot else { continue }
            try? index.storeRefusal(for: info.url, snapshot: snapshot, modelID: modelID)
        }
    }

    func remember(_ decision: Decision, for group: [FileInfo]) {
        guard let index, decision.fresh else { return }
        let answer = CachedAnswer(folderName: decision.folderName, isNewFolder: decision.isNew,
                                  confidence: decision.confidence, reason: decision.reason, kind: decision.kind)
        for info in group {
            guard let snapshot = info.snapshot else { continue }
            try? index.store(answer, for: info.url, snapshot: snapshot, modelID: modelID)
        }
    }

    /// On a content refusal, retries once without the excerpt (name, kind and
    /// site only); if refused again, falls back to the best shortlist folder.
    func decideWithFallback(_ sample: FileSample, folders: RunFolders) async throws -> Decision {
        do {
            return try await decide(sample, folders: folders)
        } catch FolderSuggesterError.refused {
            if sample.excerpt != nil {
                do {
                    return try await decide(sample.replacingExcerpt(nil), folders: folders)
                } catch FolderSuggesterError.refused {
                    return try shortlistFallback(sample, folders: folders)
                }
            }
            return try shortlistFallback(sample, folders: folders)
        }
    }

    private func shortlistFallback(_ sample: FileSample, folders: RunFolders) throws -> Decision {
        guard let best = FolderShortlist.best(sample, among: folders.profiles) else {
            throw FolderSuggesterError.refused
        }
        return Decision(folderName: best.name, isNew: folders.proposedNew.contains(best.name), confidence: .low,
                        reason: "The model couldn't read this file; \(best.name) is the closest existing folder.")
    }

    /// Runs the yes/no check. Propagates cancellation and rate-limiting,
    /// retries once without the excerpt on a refusal, and treats any other
    /// failure as "couldn't check".
    func confirmOrNil(_ sample: FileSample, belongsIn folder: FolderProfile) async throws -> Bool? {
        do {
            return try await suggester.confirm(sample, belongsIn: folder)
        } catch is CancellationError {
            throw CancellationError()
        } catch FolderSuggesterError.rateLimited {
            throw FolderSuggesterError.rateLimited
        } catch FolderSuggesterError.refused where sample.excerpt != nil {
            return try await confirmOrNil(sample.replacingExcerpt(nil), belongsIn: folder)
        } catch {
            return nil
        }
    }
}
