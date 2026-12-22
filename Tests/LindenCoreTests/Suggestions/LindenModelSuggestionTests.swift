// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@MainActor
@Suite("LindenModel: AI suggestions wait for approval")
struct LindenModelSuggestionTests {
    let fixture: ExecutionFixture

    init() throws {
        fixture = try ExecutionFixture()
    }

    func makeModel(suggester: (any FolderSuggester)?, unavailableReason: String? = nil,
                   index: SuggestionIndex? = nil) throws -> (LindenModel, WatchedFolder.ID) {
        let model = LindenModel(config: ConfigStore(url: fixture.tmp.url.appendingPathComponent("config.json")),
                                history: fixture.store, service: AutomationService(runner: fixture.runner),
                                suggester: suggester, suggesterUnavailableReason: unavailableReason,
                                suggestionIndex: index, preparationDelay: .zero)
        model.addFolder(fixture.root)
        let id = try #require(model.folders.first?.id)
        fixture.rules.forEach { model.saveRule($0, in: id) }
        return (model, id)
    }

    let travel = ScriptedSuggester { _, _ in FolderProposal(folder: "Travel", confidence: .high, reason: "A trip.") }

    @Test("Finding suggestions moves nothing")
    func findMovesNothing() async throws {
        let (model, id) = try makeModel(suggester: travel)
        let file = try fixture.write("flight.txt")
        await model.findSuggestions(in: id)
        #expect(model.suggestions(for: id).map(\.source.lastPathComponent) == ["flight.txt"])
        #expect(fixture.exists(file))
        #expect(model.activity.isEmpty)
    }

    @Test("While finding, the status counts the files still waiting for the model")
    func statusCountsFilesWaiting() async throws {
        let gated = GatedSuggester()
        let (model, id) = try makeModel(suggester: gated)
        for name in ["alpha", "bravo", "charlie"] { try fixture.write("\(name).txt") }
        #expect(model.suggestionStatus(for: id) == nil)

        let finding = Task { await model.findSuggestions(in: id) }
        await gated.entered()
        #expect(model.suggestionStatus(for: id) == "Finding… 3 files left")
        await gated.open()
        await finding.value
        #expect(model.suggestionStatus(for: id) == nil)
    }

    @Test("The status reads naturally for one file, none, and background preparation")
    func statusWording() {
        #expect(LindenModel.suggestionStatus(preparing: false, filesWaiting: 1) == "Finding… 1 file left")
        #expect(LindenModel.suggestionStatus(preparing: true, filesWaiting: 12) == "Preparing… 12 files left")
        #expect(LindenModel.suggestionStatus(preparing: true, filesWaiting: 0) == "Preparing…")
    }

    @Test("The waiting count adds up every watched folder and forgets folders no longer watched")
    func waitingCount() async throws {
        let (model, id) = try makeModel(suggester: travel)
        #expect(model.waitingSuggestionCount == 0)
        for name in ["flight", "hotel"] { try fixture.write("\(name).txt") }
        await model.findSuggestions(in: id)
        #expect(model.waitingSuggestionCount == 2)
        #expect(model.statusSummary == "Paused · 2 suggestions waiting")

        let suggestion = try #require(model.suggestions(for: id).first)
        model.dismiss(suggestion.id, in: id)
        #expect(model.waitingSuggestionCount == 1)

        model.removeFolder(id)
        #expect(model.waitingSuggestionCount == 0)
    }

    @Test("The menu bar summary says whether Linden is watching and what's waiting")
    func menuBarSummary() {
        #expect(LindenModel.statusSummary(watching: false, folders: 2, waiting: 0) == "Paused")
        #expect(LindenModel.statusSummary(watching: true, folders: 0, waiting: 0) == "No folders to watch")
        #expect(LindenModel.statusSummary(watching: true, folders: 1, waiting: 0) == "Watching 1 folder")
        #expect(LindenModel.statusSummary(watching: true, folders: 3, waiting: 1)
                == "Watching 3 folders · 1 suggestion waiting")
        #expect(LindenModel.statusSummary(watching: false, folders: 3, waiting: 4) == "Paused · 4 suggestions waiting")
    }

    @Test("Approving moves the file, records it in Activity, and clears the suggestion")
    func approve() async throws {
        let (model, id) = try makeModel(suggester: travel)
        try fixture.write("flight.txt")
        await model.findSuggestions(in: id)
        let suggestion = try #require(model.suggestions(for: id).first)

        await model.approve([suggestion.id], in: id)
        #expect(fixture.exists(fixture.root.appendingPathComponent("Travel/flight.txt")))
        #expect(model.activity.first?.ruleName == "AI suggestion")
        #expect(model.suggestions(for: id).isEmpty)
    }

    @Test("Approving again while the first approval is still running moves nothing twice")
    func doubleClickApprove() async throws {
        let (model, id) = try makeModel(suggester: travel)
        try fixture.write("flight.txt")
        await model.findSuggestions(in: id)
        let suggestion = try #require(model.suggestions(for: id).first)

        // The main actor runs these in order: the second click comes while
        // the first waits for the file to move.
        let first = Task { await model.approve([suggestion.id], in: id) }
        let second = Task {
            let wasRunning = model.isInProgress(suggestion.id)
            await model.approve([suggestion.id], in: id)
            return wasRunning
        }
        #expect(await second.value)
        await first.value
        #expect(model.lastError == nil)
        #expect(!model.isInProgress(suggestion.id))
        #expect(model.activity.count == 1)
        #expect(fixture.exists(fixture.root.appendingPathComponent("Travel/flight.txt")))
    }

    @Test("Dismissing removes a suggestion without touching the file")
    func dismiss() async throws {
        let (model, id) = try makeModel(suggester: travel)
        let file = try fixture.write("flight.txt")
        await model.findSuggestions(in: id)
        let suggestion = try #require(model.suggestions(for: id).first)

        model.dismiss(suggestion.id, in: id)
        #expect(model.suggestions(for: id).isEmpty)
        #expect(fixture.exists(file))
    }

    @Test("Without Apple Intelligence the reason is shown and nothing is asked")
    func unavailable() async throws {
        let (model, id) = try makeModel(suggester: nil, unavailableReason: "Turn on Apple Intelligence.")
        try fixture.write("flight.txt")
        await model.findSuggestions(in: id)
        #expect(model.suggestionsUnavailableReason == "Turn on Apple Intelligence.")
        #expect(model.suggestions(for: id).isEmpty)
    }

    @Test("Problems from the model are kept for the user to see")
    func problemsShown() async throws {
        let hostile = ScriptedSuggester { _, _ in FolderProposal(folder: "../../.ssh", confidence: .high, reason: "") }
        let (model, id) = try makeModel(suggester: hostile)
        try fixture.write("flight.txt")
        await model.findSuggestions(in: id)
        #expect(model.suggestions(for: id).isEmpty)
        #expect(model.suggestionProblems(for: id).count == 1)
    }

    @Test("Suggestions prepared in the background appear without asking the model again")
    func prepared() async throws {
        let (model, id) = try makeModel(suggester: travel, index: try SuggestionIndex.inMemory())
        try fixture.write("flight.txt")
        await model.prepareSuggestions(in: id)
        #expect(model.suggestions(for: id).map(\.folderName) == ["Travel"])
        await model.findSuggestions(in: id)
        #expect(travel.asked.count == 1)
        #expect(model.suggestions(for: id).count == 1)
    }

    @Test("A change in a watched folder prepares suggestions after it settles")
    func changeTriggersPreparation() async throws {
        let (model, id) = try makeModel(suggester: travel, index: try SuggestionIndex.inMemory())
        try fixture.write("flight.txt")
        model.folderChanged(fixture.root)
        await model.waitForPreparation()
        #expect(model.suggestions(for: id).map(\.source.lastPathComponent) == ["flight.txt"])
    }

    @Test("Without an index, nothing is prepared in the background")
    func noIndexNoBackground() async throws {
        let (model, id) = try makeModel(suggester: travel)
        try fixture.write("flight.txt")
        model.folderChanged(fixture.root)
        await model.waitForPreparation()
        #expect(model.suggestions(for: id).isEmpty)
        #expect(travel.asked.isEmpty)
    }

    @Test("A dismissed suggestion doesn't come back on the next search")
    func dismissRemembered() async throws {
        let (model, id) = try makeModel(suggester: travel, index: try SuggestionIndex.inMemory())
        try fixture.write("flight.txt")
        await model.findSuggestions(in: id)
        let suggestion = try #require(model.suggestions(for: id).first)
        model.dismiss(suggestion.id, in: id)
        await model.findSuggestions(in: id)
        #expect(model.suggestions(for: id).isEmpty)
    }

    @Test("A rate-limited background run stops and retries when the app comes forward")
    func rateLimitedRetriedOnForeground() async throws {
        let state = ToggleThrottle()
        let suggester = ScriptedSuggester { _, _ in
            if state.isThrottled { throw FolderSuggesterError.rateLimited }
            return FolderProposal(folder: "Travel", confidence: .high, reason: "A trip.")
        }
        let (model, id) = try makeModel(suggester: suggester, index: try SuggestionIndex.inMemory())
        try fixture.write("flight.txt")

        await model.prepareSuggestions(in: id)
        #expect(model.rateLimitedFolders.contains(id))
        #expect(model.suggestions(for: id).isEmpty)
        #expect(model.suggestionProblems(for: id).isEmpty)

        state.isThrottled = false
        model.retryRateLimitedFolders()
        await model.waitForPreparation()
        #expect(!model.rateLimitedFolders.contains(id))
        #expect(model.suggestions(for: id).map(\.folderName) == ["Travel"])
    }
}

private final class ToggleThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var _throttled = true
    var isThrottled: Bool {
        get { lock.withLock { _throttled } }
        set { lock.withLock { _throttled = newValue } }
    }
}

/// Holds questions until the test opens it, so the test can look at the
/// app while a run is under way. With `only`, just that file is held.
final class GatedSuggester: FolderSuggester, @unchecked Sendable {
    private let gate = Gate()
    private let only: String?

    init(only: String? = nil) { self.only = only }

    func entered() async { await gate.waitUntilEntered() }
    func open() async { await gate.open() }

    func chooseExisting(for file: FileSample, among folders: [FolderProfile]) async throws -> FolderChoice {
        FolderChoice(folder: nil, fileIs: "", kind: nil)
    }

    func confirm(_ file: FileSample, belongsIn folder: FolderProfile) async throws -> Bool? { nil }

    func proposeNewFolder(for file: FileSample, existingFolders: [FolderProfile]) async throws -> FolderProposal {
        if only == nil || only == file.name { await gate.pass() }
        return FolderProposal(folder: "Notes", confidence: .low, reason: "")
    }
}

actor Gate {
    private var isOpen = false
    private var hasEntered = false
    private var waitingToPass: [CheckedContinuation<Void, Never>] = []
    private var waitingForEntry: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        hasEntered = true
        waitingForEntry.forEach { $0.resume() }
        waitingForEntry = []
        if !isOpen { await withCheckedContinuation { waitingToPass.append($0) } }
    }

    func waitUntilEntered() async {
        if !hasEntered { await withCheckedContinuation { waitingForEntry.append($0) } }
    }

    func open() {
        isOpen = true
        waitingToPass.forEach { $0.resume() }
        waitingToPass = []
    }
}
