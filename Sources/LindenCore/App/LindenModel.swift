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
    /// How long history is kept before it's pruned.
    public internal(set) var historyRetention: HistoryRetention = .standard
    /// Watched folders that can't be watched right now, and why.
    var unavailableFolders: [WatchedFolder.ID: FolderAvailability] = [:]
    /// Undos and approvals still running, so a second click doesn't repeat them.
    public internal(set) var inProgress: Set<UUID> = []
    public private(set) var isWatching = false
    /// Set when the saved config couldn't be read. Saving is then refused, so
    /// the damaged file stays available for recovery.
    public private(set) var configError: String?
    /// The latest problem to show the user; the view clears it.
    public var lastError: String?
    /// Why AI suggestions can't be made with the selected model, if they can't.
    public private(set) var suggestionsUnavailableReason: String?
    /// Folders where Find is running.
    var findingFolders: Set<WatchedFolder.ID> = []
    /// Folders whose suggestions are being prepared in the background.
    public internal(set) var preparingFolders: Set<WatchedFolder.ID> = []
    /// Folders whose last suggestion run stopped early because the model was
    /// rate-limited; retried when the app comes to the foreground.
    public internal(set) var rateLimitedFolders: Set<WatchedFolder.ID> = []
    var suggestionResults: [WatchedFolder.ID: SuggestionResult] = [:]

    @ObservationIgnored let config: ConfigStore
    @ObservationIgnored let history: HistoryStore
    @ObservationIgnored let service: AutomationService
    @ObservationIgnored var suggester: (any FolderSuggester)?
    @ObservationIgnored private let suggesterFactory: SuggesterFactory?
    @ObservationIgnored let suggestionIndex: SuggestionIndex?
    /// Bumped when dismissals change, so views listing them refresh.
    var dismissalVersion = 0
    @ObservationIgnored let preparationDelay: Duration
    @ObservationIgnored var preparation: [WatchedFolder.ID: Task<Void, Never>] = [:]
    /// Each folder's latest suggestion run; a new one waits for it or replaces it.
    @ObservationIgnored var runs: [WatchedFolder.ID: Task<Void, Never>] = [:]
    /// Files approved or dismissed since the folder's current run started.
    @ObservationIgnored var settled: [WatchedFolder.ID: Set<SettledFile>] = [:]
    /// What files say, kept in memory for the session (never written to disk).
    @ObservationIgnored let contentCache = ContentCache()

    /// With a `suggestionIndex`, suggestions are prepared in the background
    /// `preparationDelay` after a watched folder stops changing, and Find
    /// reuses them. Without one, the model is asked only on Find.
    public init(config: ConfigStore, history: HistoryStore, service: AutomationService,
                suggester: (any FolderSuggester)? = nil, suggesterUnavailableReason: String? = nil,
                suggesterFactory: SuggesterFactory? = nil,
                suggestionIndex: SuggestionIndex? = nil, preparationDelay: Duration = .seconds(5),
                pruneInterval: Duration = .seconds(24 * 60 * 60)) {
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
            historyRetention = loaded.historyRetention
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
        checkFolders()
        service.setFolders(folders)
        pruneHistory()
        schedulePruning(every: pruneInterval)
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
        let standardized = url.standardizedFileURL
        return commit(folders + [WatchedFolder(url: standardized, rules: [],
                                               bookmark: FolderAvailability.bookmark(for: standardized))])
    }

    public func removeFolder(_ id: WatchedFolder.ID) {
        cancelRuns(in: id)
        rateLimitedFolders.remove(id)
        suggestionResults[id] = nil
        settled[id] = nil
        commit(folders.filter { $0.id != id })
    }

    public func setEnabled(_ enabled: Bool, for id: WatchedFolder.ID) {
        // A paused folder isn't prepared in the background; Find still works.
        if !enabled { preparation.removeValue(forKey: id)?.cancel() }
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
    func commit(_ newFolders: [WatchedFolder]) -> Bool {
        if let configError {
            lastError = configError
            return false
        }
        do {
            try config.save(AppConfig(folders: newFolders, modelChoice: modelChoice, historyRetention: historyRetention))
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

    /// Undoes every change of a run that's still in place. Nil if the run is
    /// already being undone, or if history couldn't be read (see `lastError`).
    public func undoRun(_ runID: UUID) async -> RunUndoReport? {
        let ids = Set(activity.filter { $0.runID == runID && $0.status == .applied }.map(\.id))
        guard inProgress.isDisjoint(with: ids) else { return nil }
        inProgress.formUnion(ids)
        defer { inProgress.subtract(ids) }
        let result: Result<RunUndoReport, UndoError> = await service.perform { runner in
            Result { () throws(UndoError) in try runner.undoRun(runID.uuidString) }
        }
        refreshActivity()
        switch result {
        case .success(let report): return report
        case .failure(let error):
            lastError = "Couldn't undo the run: \(error.explanation)."
            return nil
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
    /// Switches the active AI model without ever silently falling back to
    /// another backend. Clears in-memory suggestions and restarts background
    /// preparation if watching.
    @discardableResult
    public func selectModel(_ choice: ModelChoice) -> Bool {
        if let configError { lastError = configError; return false }
        do {
            try config.save(AppConfig(folders: folders, modelChoice: choice, historyRetention: historyRetention))
        } catch {
            lastError = "Couldn't save settings: \(error.localizedDescription)"
            return false
        }
        modelChoice = choice
        cancelAllRuns()
        rateLimitedFolders.removeAll()
        suggestionResults.removeAll()
        settled.removeAll()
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
}
