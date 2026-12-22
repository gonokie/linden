// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

/// Resolves a `ModelChoice` into a live `FolderSuggester` (injected from
/// `LindenModels` so `LindenCore` stays free of networking code).
public typealias SuggesterFactory = @Sendable (ModelChoice) -> ResolvedModel

/// Everything the app window shows and does. Lives on the main actor; file
/// changes run on the automation queue (`AutomationService.perform`), so the
/// window, Run Now, Undo, and the watcher never race each other.
@MainActor
@Observable
public final class LindenModel {
    public private(set) var folders: [WatchedFolder] = []
    public private(set) var modelChoice: ModelChoice = .appleIntelligence
    public private(set) var capabilityProfile: ModelCapabilityProfile = .unavailable
    public private(set) var activity: [HistoryEntry] = []
    /// Undos and approvals still running, so a second click doesn't repeat them.
    public private(set) var inProgress: Set<UUID> = []
    public private(set) var isWatching = false
    /// Set when the saved config couldn't be read. Saving is then refused, so
    /// the damaged file stays available for recovery.
    public private(set) var configError: String?
    /// The latest problem to show the user; the view clears it.
    public var lastError: String?
    /// Why AI suggestions can't be made with the selected model, if they can't.
    public private(set) var suggestionsUnavailableReason: String?
    public private(set) var isFindingSuggestions = false
    /// Folders whose suggestions are being prepared in the background.
    public private(set) var preparingFolders: Set<WatchedFolder.ID> = []
    /// Folders whose last suggestion run stopped early because the model was
    /// rate-limited; retried when the app comes to the foreground.
    public private(set) var rateLimitedFolders: Set<WatchedFolder.ID> = []
    var suggestionResults: [WatchedFolder.ID: SuggestionResult] = [:]

    @ObservationIgnored private let config: ConfigStore
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let service: AutomationService
    @ObservationIgnored private var suggester: (any FolderSuggester)?
    @ObservationIgnored private let suggesterFactory: SuggesterFactory?
    @ObservationIgnored private let suggestionIndex: SuggestionIndex?
    @ObservationIgnored private let preparationDelay: Duration
    @ObservationIgnored private var preparation: [WatchedFolder.ID: Task<Void, Never>] = [:]
    /// What files say, kept in memory for the session (never written to disk).
    @ObservationIgnored private let contentCache = ContentCache()

    /// With a `suggestionIndex`, suggestions are prepared in the background
    /// `preparationDelay` after a watched folder stops changing, and Find
    /// reuses them. Without one, the model is asked only on Find.
    public init(config: ConfigStore, history: HistoryStore, service: AutomationService,
                suggester: (any FolderSuggester)? = nil, suggesterUnavailableReason: String? = nil,
                suggesterFactory: SuggesterFactory? = nil,
                suggestionIndex: SuggestionIndex? = nil, preparationDelay: Duration = .seconds(5)) {
        self.config = config
        self.history = history
        self.service = service
        self.suggesterFactory = suggesterFactory
        self.suggestionIndex = suggestionIndex
        self.preparationDelay = preparationDelay
        do {
            let loaded = try config.loadConfig()
            folders = loaded.folders
            modelChoice = loaded.modelChoice
        } catch {
            configError = "Linden couldn't read its settings at \(config.url.path) (\(error)). "
                + "Changes won't be saved until the file is fixed or removed."
        }
        if let suggesterFactory {
            applyResolved(suggesterFactory(modelChoice))
        } else {
            self.suggester = suggester
            suggestionsUnavailableReason = suggester == nil
                ? (suggesterUnavailableReason ?? "AI suggestions aren't available.") : nil
            capabilityProfile = suggester == nil ? .unavailable : .appleIntelligence
        }
        service.setFolders(folders)
        refreshActivity()
    }

    /// Where settings and history live: ~/Library/Application Support/Linden,
    /// or $LINDEN_DATA_DIR when set (for development and trying things out
    /// without touching real settings).
    nonisolated public static func dataDirectory() throws -> URL {
        if let custom = ProcessInfo.processInfo.environment["LINDEN_DATA_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return try HistoryStore.defaultURL().deletingLastPathComponent()
    }

    /// The real app: settings and history in `dataDirectory()`.
    public static func live(suggesterFactory: @escaping SuggesterFactory) throws -> LindenModel {
        let directory = try dataDirectory()
        let history = try HistoryStore(url: directory.appendingPathComponent("history.sqlite"))
        let relay = ReportRelay()
        let service = AutomationService(runner: PlanRunner(history: history), onChange: { root in
            Task { @MainActor in relay.changed(root) }
        }, onReport: { _ in
            Task { @MainActor in relay.handler() }
        })
        let index = try SuggestionIndex(url: directory.appendingPathComponent("suggestions.sqlite"))
        let model = LindenModel(config: ConfigStore(url: directory.appendingPathComponent("config.json")),
                                history: history, service: service,
                                suggesterFactory: suggesterFactory, suggestionIndex: index)
        relay.handler = { [weak model] in model?.refreshActivity() }
        relay.changed = { [weak model] root in model?.folderChanged(root) }
        return model
    }

    // MARK: - Watching

    public func startWatching() {
        service.start()
        isWatching = true
        // Catch up on files that arrived while Linden wasn't watching.
        for folder in folders where folder.isEnabled { schedulePreparation(folder.id) }
    }

    public func stopWatching() {
        service.stop()
        isWatching = false
        preparation.values.forEach { $0.cancel() }
    }

    // MARK: - Folders and rules

    @discardableResult
    public func addFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            lastError = "\(url.lastPathComponent) is not a folder."
            return false
        }
        guard !isWatching(folderAt: url) else {
            lastError = "Linden is already watching \(url.lastPathComponent)."
            return false
        }
        return commit(folders + [WatchedFolder(url: url.standardizedFileURL, rules: [])])
    }

    public func removeFolder(_ id: WatchedFolder.ID) {
        preparation[id]?.cancel()
        preparation.removeValue(forKey: id)
        rateLimitedFolders.remove(id)
        commit(folders.filter { $0.id != id })
    }

    public func setEnabled(_ enabled: Bool, for id: WatchedFolder.ID) {
        update(id) { $0.isEnabled = enabled }
    }

    /// Adds the rule, or replaces the rule with the same id.
    public func saveRule(_ rule: Rule, in folderID: WatchedFolder.ID) {
        update(folderID) { folder in
            if let index = folder.rules.firstIndex(where: { $0.id == rule.id }) {
                folder.rules[index] = rule
            } else {
                folder.rules.append(rule)
            }
        }
    }

    public func deleteRule(_ ruleID: Rule.ID, in folderID: WatchedFolder.ID) {
        update(folderID) { $0.rules.removeAll { $0.id == ruleID } }
    }

    /// Moves the rule at `source` so it ends up at index `destination`.
    public func moveRule(in folderID: WatchedFolder.ID, from source: Int, to destination: Int) {
        update(folderID) { folder in
            guard folder.rules.indices.contains(source), folder.rules.indices.contains(destination) else { return }
            folder.rules.insert(folder.rules.remove(at: source), at: destination)
        }
    }

    func update(_ id: WatchedFolder.ID, _ change: (inout WatchedFolder) -> Void) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        var updated = folders
        change(&updated[index])
        commit(updated)
    }

    @discardableResult
    private func commit(_ newFolders: [WatchedFolder]) -> Bool {
        if let configError {
            lastError = configError
            return false
        }
        do {
            try config.save(AppConfig(folders: newFolders, modelChoice: modelChoice))
        } catch {
            lastError = "Couldn't save settings: \(error.localizedDescription)"
            return false
        }
        folders = newFolders
        service.setFolders(newFolders)
        return true
    }

    // MARK: - Preview, Run Now, Activity, Undo

    public func preview(_ folderID: WatchedFolder.ID) throws -> Plan {
        guard let folder = folders.first(where: { $0.id == folderID }) else { return Plan() }
        return try DryRun.plan(root: folder.url, rules: folder.rules)
    }

    /// Executes a previously previewed plan without re-scanning the folder, so
    /// only the files the user confirmed (with their verified snapshots) move.
    public func execute(_ plan: Plan) async -> RunReport {
        let report = await service.perform { runner in runner.execute(plan) }
        refreshActivity()
        return report
    }

    /// Nil on success, otherwise why Undo was refused.
    public func undo(_ entryID: HistoryEntry.ID) async -> UndoError? {
        guard inProgress.insert(entryID).inserted else { return nil }
        defer { inProgress.remove(entryID) }
        let result: Result<Void, UndoError> = await service.perform { runner in
            Result { () throws(UndoError) in try runner.undo(entryID) }
        }
        refreshActivity()
        if case .failure(let error) = result { return error }
        return nil
    }

    // MARK: - AI suggestions

    public func suggestions(for folderID: WatchedFolder.ID) -> [Suggestion] {
        suggestionResults[folderID]?.suggestions ?? []
    }

    public func suggestionProblems(for folderID: WatchedFolder.ID) -> [SuggestionProblem] {
        suggestionResults[folderID]?.problems ?? []
    }

    /// Asks the on-device model about files no rule matches, newest first,
    /// showing suggestions as they arrive. Remembered answers appear at once.
    /// Moves nothing.
    public func findSuggestions(in folderID: WatchedFolder.ID) async {
        preparation[folderID]?.cancel()
        isFindingSuggestions = true
        defer { isFindingSuggestions = false }
        await runSuggestions(in: folderID)
    }

    /// Prepares suggestions in the background (needs the index), so they're
    /// ready when the Suggestions page is opened.
    public func prepareSuggestions(in folderID: WatchedFolder.ID) async {
        guard suggestionIndex != nil else { return }
        preparingFolders.insert(folderID)
        defer { preparingFolders.remove(folderID) }
        await runSuggestions(in: folderID)
    }

    /// Something changed in a watched folder: prepare its suggestions once
    /// it has been quiet for `preparationDelay`.
    public func folderChanged(_ root: URL) {
        let path = FolderAutomation.canonicalPath(root)
        guard let folder = folders.first(where: { $0.isEnabled && FolderAutomation.canonicalPath($0.url) == path }) else { return }
        schedulePreparation(folder.id)
    }

    private func schedulePreparation(_ folderID: WatchedFolder.ID) {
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

    /// Runs the engine until every unmatched file has an answer, merging
    /// partial results into what's shown so the list doesn't flicker.
    private func runSuggestions(in folderID: WatchedFolder.ID) async {
        guard let suggester, let folder = folders.first(where: { $0.id == folderID }) else { return }
        let engine = SuggestionEngine(suggester: suggester, index: suggestionIndex,
                                      contentCache: contentCache, modelID: modelChoice.cacheIdentifier)
        do {
            var result: SuggestionResult
            repeat {
                result = try await engine.suggest(root: folder.url, rules: folder.rules) { [weak self] partial in
                    await self?.showPartial(partial, in: folderID)
                }
                suggestionResults[folderID] = result
            } while result.hasMore && !result.wasRateLimited && !Task.isCancelled
            if result.wasRateLimited {
                rateLimitedFolders.insert(folderID)
            } else {
                rateLimitedFolders.remove(folderID)
            }
        } catch is CancellationError {
            return
        } catch {
            lastError = "Couldn't look for suggestions: \(error.localizedDescription)"
        }
    }

    public func refreshActivity() {
        do {
            activity = try history.entries(limit: 500)
        } catch {
            lastError = "Couldn't read history: \(error)"
        }
    }
}

extension LindenModel {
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

    /// Waits for background preparation in progress (for tests and the CLI).
    public func waitForPreparation() async {
        for task in preparation.values { await task.value }
    }

    /// Moves the approved files through the normal runner (every safety
    /// check, history, Undo) and clears them from the list.
    public func approve(_ suggestionIDs: [Suggestion.ID], in folderID: WatchedFolder.ID) async {
        guard let folder = folders.first(where: { $0.id == folderID }) else { return }
        let ids = Set(suggestionIDs).subtracting(inProgress)
        inProgress.formUnion(ids)
        defer { inProgress.subtract(ids) }
        let steps = suggestions(for: folderID).filter { ids.contains($0.id) }.map { $0.plannedStep(root: folder.url) }
        guard !steps.isEmpty else { return }
        let report = await service.perform { runner in runner.execute(Plan(steps: steps)) }
        suggestionResults[folderID]?.suggestions.removeAll { ids.contains($0.id) }
        refreshActivity()
        if !report.failures.isEmpty {
            lastError = report.failures
                .map { "\($0.source.lastPathComponent): \($0.reason.explanation)" }
                .joined(separator: "\n")
        }
    }

    /// Hides the suggestion; with the index, the file stays hidden until it changes.
    public func dismiss(_ suggestionID: Suggestion.ID, in folderID: WatchedFolder.ID) {
        if let suggestion = suggestionResults[folderID]?.suggestions.first(where: { $0.id == suggestionID }) {
            try? suggestionIndex?.dismiss(suggestion.source, snapshot: suggestion.snapshot)
        }
        suggestionResults[folderID]?.suggestions.removeAll { $0.id == suggestionID }
    }

    /// Switches the active AI model without ever silently falling back to
    /// another backend. Clears in-memory suggestions and restarts background
    /// preparation if watching.
    @discardableResult
    public func selectModel(_ choice: ModelChoice) -> Bool {
        if let configError { lastError = configError; return false }
        do {
            try config.save(AppConfig(folders: folders, modelChoice: choice))
        } catch {
            lastError = "Couldn't save settings: \(error.localizedDescription)"
            return false
        }
        modelChoice = choice
        preparation.values.forEach { $0.cancel() }
        preparation.removeAll()
        rateLimitedFolders.removeAll()
        suggestionResults.removeAll()
        if let suggesterFactory { applyResolved(suggesterFactory(choice)) }
        if isWatching && suggester != nil {
            for folder in folders where folder.isEnabled { schedulePreparation(folder.id) }
        }
        return true
    }

    private func applyResolved(_ resolved: ResolvedModel) {
        suggester = resolved.suggester
        suggestionsUnavailableReason = resolved.unavailableReason
        capabilityProfile = resolved.profile
    }
    /// Shows new answers at once, keeping earlier ones for files not yet re-answered.
    fileprivate func showPartial(_ partial: SuggestionResult, in folderID: WatchedFolder.ID) {
        let sources = Set(partial.suggestions.map(\.source))
        var shown = partial
        shown.suggestions += (suggestionResults[folderID]?.suggestions ?? []).filter { !sources.contains($0.source) }
        suggestionResults[folderID] = shown
    }
}
