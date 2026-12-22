// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

/// Runs that overlap, are replaced, or outlive their folder.
extension LindenModelSuggestionTests {
    @discardableResult
    func write(_ name: String, minutesAgo: Double) throws -> URL {
        let url = try fixture.write(name)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -minutesAgo * 60)],
                                              ofItemAtPath: url.path)
        return url
    }

    @Test("A suggestion dismissed while the run goes on doesn't come back when it ends")
    func dismissDuringRun() async throws {
        let gated = GatedSuggester(only: "late.txt")
        let (model, id) = try makeModel(suggester: gated)
        try write("early.txt", minutesAgo: 1)
        try write("late.txt", minutesAgo: 10)

        let finding = Task { await model.findSuggestions(in: id) }
        await gated.entered()
        let early = try #require(model.suggestions(for: id).first { $0.source.lastPathComponent == "early.txt" })
        model.dismiss(early.id, in: id)
        await gated.open()
        await finding.value
        #expect(model.suggestions(for: id).map(\.source.lastPathComponent) == ["late.txt"])
    }

    @Test("Find replaces a background run, which then writes nothing stale")
    func findReplacesPreparation() async throws {
        let gated = GatedSuggester()
        let (model, id) = try makeModel(suggester: gated, index: try SuggestionIndex.inMemory())
        let file = try fixture.write("old.txt")

        let preparing = Task { await model.prepareSuggestions(in: id) }
        await gated.entered()
        try FileManager.default.removeItem(at: file)
        let finding = Task { await model.findSuggestions(in: id) }
        await Task.yield()
        await gated.open()
        await finding.value
        await preparing.value
        #expect(model.suggestions(for: id).isEmpty)
    }

    @Test("Finding in one folder shows as finding there only")
    func findingIsPerFolder() async throws {
        let gated = GatedSuggester()
        let (model, id) = try makeModel(suggester: gated)
        model.addFolder(fixture.outside)
        let other = try #require(model.folders.first { $0.id != id }?.id)
        try fixture.write("notes.txt")

        let finding = Task { await model.findSuggestions(in: id) }
        await gated.entered()
        #expect(model.isFinding(in: id))
        #expect(!model.isFinding(in: other))
        #expect(model.suggestionStatus(for: other) == nil)
        await gated.open()
        await finding.value
        #expect(!model.isFinding(in: id))
    }

    @Test("Without the index, Find asks about one batch and stops instead of asking it again forever")
    func noIndexStopsAfterOneBatch() async throws {
        let (model, id) = try makeModel(suggester: travel)
        for number in 0..<30 { try fixture.write("\(1000 + number).txt") }

        let finding = Task { await model.findSuggestions(in: id) }
        #expect(await finishes(finding, within: .seconds(5)))
        #expect(model.suggestions(for: id).count == 25)
    }

    @Test("Pausing a folder stops its background run; removing it forgets its suggestions")
    func pauseAndRemove() async throws {
        let gated = GatedSuggester()
        let (model, id) = try makeModel(suggester: gated, index: try SuggestionIndex.inMemory())
        try fixture.write("notes.txt")

        model.folderChanged(fixture.root)
        await gated.entered()
        model.setEnabled(false, for: id)
        await gated.open()
        await model.waitForPreparation()
        #expect(model.suggestions(for: id).isEmpty)

        model.setEnabled(true, for: id)
        await model.findSuggestions(in: id)
        #expect(model.suggestions(for: id).count == 1)
        model.removeFolder(id)
        #expect(model.suggestions(for: id).isEmpty)
        #expect(model.waitingSuggestionCount == 0)
    }

    /// False if the task needed cancelling to end within `limit`.
    private func finishes(_ task: Task<Void, Never>, within limit: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await task.value; return true }
            group.addTask {
                try? await Task.sleep(for: limit)
                task.cancel()
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }
}
