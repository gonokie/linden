// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

/// The folder name the scripted model gives, changed between runs.
final class FolderAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var name: String
    init(_ name: String) { self.name = name }
    var value: String {
        get { lock.withLock { name } }
        set { lock.withLock { name = newValue } }
    }
}

@MainActor
@Suite("Dismissed suggestions can be seen and restored; remembered answers can be refreshed")
struct DismissedSuggestionTests {
    let fixture: ExecutionFixture
    let index: SuggestionIndex
    let suggester: ScriptedSuggester
    let folderName = FolderAnswer("Travel")

    init() throws {
        fixture = try ExecutionFixture()
        index = try SuggestionIndex.inMemory()
        let name = folderName
        suggester = ScriptedSuggester { _, _ in
            FolderProposal(folder: name.value, confidence: .high, reason: "")
        }
    }

    func makeModel() throws -> (LindenModel, WatchedFolder.ID) {
        let model = LindenModel(config: ConfigStore(url: fixture.tmp.url.appendingPathComponent("config.json")),
                                history: fixture.store, service: AutomationService(runner: fixture.runner),
                                suggester: suggester, suggestionIndex: index, preparationDelay: .zero)
        model.addFolder(fixture.root)
        return (model, try #require(model.folders.first?.id))
    }

    func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }

    @Test("Dismissed files are listed, and restoring one brings its suggestion back")
    func restore() async throws {
        let (model, id) = try makeModel()
        try ["flight.txt", "hotel.txt"].forEach { try fixture.write($0) }
        await model.findSuggestions(in: id)
        for suggestion in model.suggestions(for: id) { model.dismiss(suggestion.id, in: id) }
        #expect(names(model.dismissedFiles(in: id)) == ["flight.txt", "hotel.txt"])

        let hotel = try #require(model.dismissedFiles(in: id).last, "listed paths are the ones to restore")
        await model.restoreDismissed(hotel, in: id)
        #expect(names(model.dismissedFiles(in: id)) == ["flight.txt"])
        #expect(names(model.suggestions(for: id).map(\.source)) == ["hotel.txt"])
    }

    @Test("A dismissed file that has changed or gone isn't listed: it's no longer hidden")
    func staleDismissals() async throws {
        let (model, id) = try makeModel()
        let changed = try fixture.write("changed.txt")
        let gone = try fixture.write("gone.txt")
        await model.findSuggestions(in: id)
        for suggestion in model.suggestions(for: id) { model.dismiss(suggestion.id, in: id) }
        try Data("edited, so it's a new file to Linden".utf8).write(to: changed)
        try FileManager.default.removeItem(at: gone)
        #expect(model.dismissedFiles(in: id).isEmpty)
    }

    @Test("Refresh asks the model again about every file, but keeps dismissed files hidden")
    func refresh() async throws {
        let (model, id) = try makeModel()
        try ["flight.txt", "hotel.txt"].forEach { try fixture.write($0) }
        await model.findSuggestions(in: id)
        let hotel = try #require(model.suggestions(for: id).first { $0.source.lastPathComponent == "hotel.txt" })
        model.dismiss(hotel.id, in: id)

        folderName.value = "Trips"
        await model.findSuggestions(in: id)
        #expect(model.suggestions(for: id).map(\.folderName) == ["Travel"], "remembered until refreshed")

        await model.refreshSuggestions(in: id)
        #expect(model.suggestions(for: id).map(\.folderName) == ["Trips"])
        #expect(names(model.dismissedFiles(in: id)) == ["hotel.txt"])
    }

    @Test("Refreshing one folder leaves another folder's answers alone")
    func refreshIsPerFolder() throws {
        let other = fixture.outside.appendingPathComponent("a.txt")
        let mine = fixture.root.appendingPathComponent("b.txt")
        try fixture.write("a.txt", in: fixture.outside)
        try fixture.write("b.txt")
        let answer = CachedAnswer(folderName: "X", isNewFolder: true, confidence: .high, reason: "")
        for url in [other, mine] { try index.store(answer, for: url, snapshot: try #require(FileSnapshot.take(url))) }

        try index.forgetAnswers(in: fixture.root)
        #expect(try index.answer(for: mine, snapshot: try #require(FileSnapshot.take(mine))) == nil)
        #expect(try index.answer(for: other, snapshot: try #require(FileSnapshot.take(other))) != nil)
    }
}
