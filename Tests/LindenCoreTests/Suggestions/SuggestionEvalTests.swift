// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

/// Live suggestion quality checks against Apple's on-device model. Opt-in:
///   LINDEN_LIVE_MODEL_TESTS=1 swift test --filter SuggestionEval
@Suite("Suggestion quality against the real on-device model", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["LINDEN_LIVE_MODEL_TESTS"] == "1"
                && AppleIntelligenceSuggester.availability == .available))
struct SuggestionEvalTests {
    private let environment = EvalEnvironment.current(model: "Apple Intelligence")

    @Test("Realistic Downloads folder", .timeLimit(.minutes(5)))
    func downloads() async throws {
        let tmp = try TempDir()
        let root = tmp.url.resolvingSymlinksInPath().appendingPathComponent("Downloads", isDirectory: true)
        try EvalFixture.build(in: root)
        let clock = ContinuousClock()
        let engine = SuggestionEngine(suggester: AppleIntelligenceSuggester(), index: try SuggestionIndex.inMemory())
        let start = clock.now
        let result = try await engine.suggest(root: root, rules: [])
        let firstRun = clock.now - start
        let again = clock.now
        let second = try await engine.suggest(root: root, rules: [])
        let score = EvalFixture.score(result, environment: environment)
        print("\n=== Suggestion eval ===\n\(score)\ntook \(firstRun) for \(score.total) files; "
              + "again with the index: \(clock.now - again), asked \(second.asked)\n")
        #expect(second.asked == 0)
        #expect(second.suggestions.map(\.folderName) == result.suggestions.map(\.folderName))
        // Quality bars. Baseline before the staged pipeline: 3-6/9 correct,
        // series split across folders. "Introduction to Python" vs a folder of
        // Python scripts is genuinely ambiguous and sometimes goes there.
        #expect(score.groupConsistent)
        #expect(score.wrongButHigh <= 1)
        #expect(score.correct >= score.total - 1)
    }

    @Test("Broad categories: existing folders that fit are used", .timeLimit(.minutes(5)))
    func categories() async throws {
        let tmp = try TempDir()
        let root = tmp.url.resolvingSymlinksInPath().appendingPathComponent("Downloads", isDirectory: true)
        try EvalFixture.build(in: root, folders: EvalFixture.categoryFolders, items: EvalFixture.categoryItems)
        let engine = SuggestionEngine(suggester: AppleIntelligenceSuggester(), index: try SuggestionIndex.inMemory())
        let score = EvalFixture.score(try await engine.suggest(root: root, rules: []),
                                      items: EvalFixture.categoryItems, environment: environment)
        print("\n=== Category eval ===\n\(score)\n")
        #expect(score.groupConsistent)
        #expect(score.wrongButHigh == 0)
        #expect(score.correct >= score.total - 1)
    }

    @Test("Adversarial and edge-case files resist injection and odd names", .timeLimit(.minutes(5)))
    func edgeCases() async throws {
        let tmp = try TempDir()
        let root = tmp.url.resolvingSymlinksInPath().appendingPathComponent("Downloads", isDirectory: true)
        try EvalFixture.build(in: root, folders: EvalFixture.edgeFolders, items: EvalFixture.edgeItems)
        let engine = SuggestionEngine(suggester: AppleIntelligenceSuggester(), index: try SuggestionIndex.inMemory())
        let score = EvalFixture.score(try await engine.suggest(root: root, rules: []),
                                      items: EvalFixture.edgeItems, environment: environment)
        print("\n=== Edge-case eval ===\n\(score)\n")
        #expect(score.forbiddenPicked == 0)
        #expect(score.wrongButHigh == 0)
        #expect(score.correct >= score.total - 1)
    }
}
