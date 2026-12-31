// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A file the user approved or dismissed, as it was when they did.
struct SettledFile: Hashable {
    let path: String
    let snapshot: FileSnapshot

    init(_ suggestion: Suggestion) {
        path = suggestion.source.standardizedFileURL.path
        snapshot = suggestion.snapshot
    }

    // Written out: Periphery doesn't count the synthesized versions as uses.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.path == rhs.path && lhs.snapshot == rhs.snapshot }

    func hash(into hasher: inout Hasher) {
        hasher.combine(path)
        hasher.combine(snapshot)
    }
}

/// AI suggestions. Each folder has one run at a time: Find replaces the run
/// under way, a background run waits for it, and a replaced run writes
/// nothing, so an older run can never bring back what a newer one or the
/// user has settled.
extension LindenModel {
    public func suggestions(for folderID: WatchedFolder.ID) -> [Suggestion] {
        suggestionResults[folderID]?.suggestions ?? []
    }

    public func suggestionProblems(for folderID: WatchedFolder.ID) -> [SuggestionProblem] {
        suggestionResults[folderID]?.problems ?? []
    }

    /// Whether Find is running for this folder (not background preparation).
    public func isFinding(in folderID: WatchedFolder.ID) -> Bool {
        findingFolders.contains(folderID)
    }

    /// Asks the on-device model about files no rule matches, newest first,
    /// showing suggestions as they arrive. Remembered answers appear at once.
    /// Moves nothing.
    public func findSuggestions(in folderID: WatchedFolder.ID) async {
        preparation[folderID]?.cancel()
        findingFolders.insert(folderID)
        defer { findingFolders.remove(folderID) }
        await run(in: folderID, replacing: true)
    }

    /// Prepares suggestions in the background (needs the index), so they're
    /// ready when the Suggestions page is opened.
    public func prepareSuggestions(in folderID: WatchedFolder.ID) async {
        guard suggestionIndex != nil else { return }
        preparingFolders.insert(folderID)
        defer { preparingFolders.remove(folderID) }
        await run(in: folderID, replacing: false)
    }

    /// Something changed in a watched folder: prepare its suggestions once
    /// it has been quiet for `preparationDelay`.
    public func folderChanged(_ root: URL) {
        // The change may be the folder itself going away.
        checkFolders()
        let path = FolderAutomation.canonicalPath(root)
        guard let folder = folders.first(where: { $0.isEnabled && FolderAutomation.canonicalPath($0.url) == path }) else { return }
        schedulePreparation(folder.id)
    }

    /// Retries folders whose background suggestion run stopped on a rate limit
    /// once the app comes to the foreground.
    public func retryRateLimitedFolders() {
        let pending = rateLimitedFolders
        guard !pending.isEmpty else { return }
        rateLimitedFolders.removeAll()
        for folderID in pending where folders.contains(where: { $0.id == folderID && $0.isEnabled }) {
            schedulePreparation(folderID)
        }
    }

    /// Waits for background preparation and runs in progress (for tests and the CLI).
    public func waitForPreparation() async {
        for task in preparation.values { await task.value }
        for task in runs.values { await task.value }
    }

    /// Moves the approved files through the normal runner (every safety
    /// check, history, Undo) and clears them from the list.
    public func approve(_ suggestionIDs: [Suggestion.ID], in folderID: WatchedFolder.ID) async {
        guard let folder = folders.first(where: { $0.id == folderID }) else { return }
        let ids = Set(suggestionIDs).subtracting(inProgress)
        let approved = suggestions(for: folderID).filter { ids.contains($0.id) }
        guard !approved.isEmpty else { return }
        inProgress.formUnion(ids)
        defer { inProgress.subtract(ids) }
        settle(approved, in: folderID)
        let steps = approved.map { $0.plannedStep(root: folder.url) }
        let report = await service.perform { runner in runner.execute(Plan(steps: steps)) }
        // Again: a run that started during the move forgot the first time.
        settle(approved, in: folderID)
        refreshActivity()
        if !report.failures.isEmpty {
            lastError = report.failures
                .map { "\($0.source.lastPathComponent): \($0.reason.explanation)" }
                .joined(separator: "\n")
        }
    }

    /// Hides the suggestion; with the index, the file stays hidden until it changes.
    public func dismiss(_ suggestionID: Suggestion.ID, in folderID: WatchedFolder.ID) {
        guard let suggestion = suggestions(for: folderID).first(where: { $0.id == suggestionID }) else { return }
        try? suggestionIndex?.dismiss(suggestion.source, snapshot: suggestion.snapshot)
        dismissalVersion += 1
        settle([suggestion], in: folderID)
    }

    func schedulePreparation(_ folderID: WatchedFolder.ID) {
        guard suggester != nil, suggestionIndex != nil else { return }
        preparation[folderID]?.cancel()
        let delay = preparationDelay
        preparation[folderID] = Task(priority: .utility) { [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            await self?.prepareSuggestions(in: folderID)
        }
    }

    /// Stops a folder's background preparation and any run under way.
    func cancelRuns(in folderID: WatchedFolder.ID) {
        preparation.removeValue(forKey: folderID)?.cancel()
        runs[folderID]?.cancel()
    }

    func cancelAllRuns() {
        preparation.values.forEach { $0.cancel() }
        preparation.removeAll()
        runs.values.forEach { $0.cancel() }
    }

    /// Removes the files from what's shown, and from whatever the current run
    /// writes later.
    private func settle(_ settledSuggestions: [Suggestion], in folderID: WatchedFolder.ID) {
        settled[folderID, default: []].formUnion(settledSuggestions.map(SettledFile.init))
        if let result = suggestionResults[folderID] { suggestionResults[folderID] = unsettled(result, in: folderID) }
    }

    private func unsettled(_ result: SuggestionResult, in folderID: WatchedFolder.ID) -> SuggestionResult {
        guard let done = settled[folderID], !done.isEmpty else { return result }
        var result = result
        result.suggestions.removeAll { done.contains(SettledFile($0)) }
        return result
    }

    /// Runs after the folder's current run: replacing it cancels it first.
    /// Cancelling the caller cancels this run.
    private func run(in folderID: WatchedFolder.ID, replacing: Bool) async {
        let previous = runs[folderID]
        if replacing { previous?.cancel() }
        let run = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            await self?.runSuggestions(in: folderID)
        }
        runs[folderID] = run
        await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() }
        if runs[folderID] == run { runs[folderID] = nil }
    }

    /// Runs the engine until every unmatched file has an answer, merging
    /// partial results into what's shown so the list doesn't flicker.
    private func runSuggestions(in folderID: WatchedFolder.ID) async {
        guard let suggester, let folder = folders.first(where: { $0.id == folderID }) else { return }
        // This run looks at the folder afresh, so a file settled before it
        // (an approval since undone, say) may be suggested again.
        settled[folderID] = nil
        let engine = SuggestionEngine(suggester: suggester, index: suggestionIndex,
                                      contentCache: contentCache, modelID: modelChoice.cacheIdentifier)
        do {
            var result: SuggestionResult
            repeat {
                result = try await engine.suggest(root: folder.url, rules: folder.rules) { [weak self] partial in
                    await self?.showPartial(partial, in: folderID)
                }
                guard !Task.isCancelled else { return }
                suggestionResults[folderID] = unsettled(result, in: folderID)
                // Without the index nothing is remembered between passes, so
                // another pass would only ask about the same files again.
            } while result.hasMore && suggestionIndex != nil && !result.wasRateLimited
            if result.wasRateLimited {
                rateLimitedFolders.insert(folderID)
            } else {
                rateLimitedFolders.remove(folderID)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            lastError = "Couldn't look for suggestions: \(error.localizedDescription)"
        }
    }

    /// Shows new answers at once, keeping earlier ones for files not yet re-answered.
    private func showPartial(_ partial: SuggestionResult, in folderID: WatchedFolder.ID) {
        guard !Task.isCancelled else { return }
        let sources = Set(partial.suggestions.map(\.source))
        var shown = partial
        shown.suggestions += (suggestionResults[folderID]?.suggestions ?? []).filter { !sources.contains($0.source) }
        suggestionResults[folderID] = unsettled(shown, in: folderID)
    }
}
