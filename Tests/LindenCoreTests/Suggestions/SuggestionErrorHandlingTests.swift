// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("SuggestionEngine: rate-limiting and content refusals")
struct SuggestionErrorHandlingTests {
    let fixture: ExecutionFixture
    let index: SuggestionIndex
    let dcu: URL
    let housing = ScriptedSuggester({ _, _ in FolderProposal(folder: "Housing", confidence: .medium, reason: "A lease.") },
                                    confirm: { _, _ in true })

    init() throws {
        fixture = try ExecutionFixture()
        index = try SuggestionIndex.inMemory()
        dcu = fixture.root.appendingPathComponent("DCU")
        try FileManager.default.createDirectory(at: dcu, withIntermediateDirectories: false)
        for name in ["lecture1.txt", "lecture2.txt"] {
            try setWhereFroms(try fixture.write(name, in: dcu), ["https://loop.dcu.ie/\(name)"])
        }
    }

    func engine(_ suggester: ScriptedSuggester, limit: Int = 25) -> SuggestionEngine {
        SuggestionEngine(suggester: suggester, limit: limit, index: index)
    }

    @Test("A refused file is remembered until it changes, not retried after an hour")
    func indexRemembersRefusal() throws {
        let file = fixture.root.appendingPathComponent("private.pdf")
        let snapshot = FileSnapshot(device: 1, inode: 2, size: 3, modifiedNanoseconds: 4)
        let answer = CachedAnswer(folderName: "Travel", isNewFolder: false, confidence: .high, reason: "A trip.")
        try index.storeRefusal(for: file, snapshot: snapshot, now: fixedNow)
        #expect(try index.wasRefused(file, snapshot: snapshot))
        #expect(try !index.failedRecently(file, snapshot: snapshot, now: fixedNow))
        #expect(try !index.wasRefused(file, snapshot: FileSnapshot(device: 1, inode: 2, size: 99, modifiedNanoseconds: 4)))
        try index.store(answer, for: file, snapshot: snapshot, now: fixedNow)
        #expect(try !index.wasRefused(file, snapshot: snapshot))
    }

    @Test("Rate-limiting stops the batch immediately without parking files for an hour")
    func rateLimitStopsWithoutParking() async throws {
        let first = try fixture.write("first.txt")
        let second = try fixture.write("second.txt")
        let third = try fixture.write("third.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -10)], ofItemAtPath: first.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -20)], ofItemAtPath: second.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30)], ofItemAtPath: third.path)

        let throttled = ScriptedSuggester { file, _ in
            if file.name == "second.txt" { throw FolderSuggesterError.rateLimited }
            return FolderProposal(folder: "Housing", confidence: .medium, reason: "A lease.")
        }
        let result = try await engine(throttled).suggest(root: fixture.root, rules: [])
        #expect(result.wasRateLimited)
        #expect(result.suggestions.map(\.source.lastPathComponent) == ["first.txt"])
        #expect(result.problems.isEmpty)
        #expect(result.filesWaiting == 2)
        #expect(throttled.asked.map(\.name) == ["first.txt", "second.txt"])
        #expect(result.stopNote == "Stopped early: the model is limiting requests, so 2 files weren't "
                + "looked at. Try again in a few minutes.")

        // Neither throttled file was parked; the next run asks for them straight away.
        let dir = try #require(result.suggestions.first?.source.deletingLastPathComponent())
        let secondURL = dir.appendingPathComponent("second.txt")
        let secondSnap = try #require(FileInfo.read(secondURL).snapshot)
        #expect(try !index.failedRecently(secondURL, snapshot: secondSnap))
        let retried = try await engine(housing).suggest(root: fixture.root, rules: [])
        #expect(!retried.wasRateLimited)
        #expect(retried.stopNote == nil)
        #expect(retried.suggestions.count == 3)
        #expect(housing.asked.map(\.name) == ["second.txt", "third.txt"])
    }

    @Test("Rate-limiting during the yes/no check stops the batch without parking")
    func rateLimitDuringConfirm() async throws {
        try setWhereFroms(try fixture.write("assignment.txt"), ["https://www.dcu.ie/a.txt"])
        let throttled = ScriptedSuggester({ _, _ in FolderProposal(folder: "Housing", confidence: .medium, reason: "") },
                                          confirm: { _, _ in throw FolderSuggesterError.rateLimited })
        let result = try await engine(throttled).suggest(root: fixture.root, rules: [])
        #expect(result.wasRateLimited)
        #expect(result.suggestions.isEmpty)
        #expect(result.problems.isEmpty)
        #expect(result.filesWaiting == 1)
    }

    @Test("A refused file is retried without its excerpt before giving up")
    func refusedRetriesWithoutExcerpt() async throws {
        try fixture.write("lease.txt", "Sensitive personal details in lease agreement")
        let seenExcerpts = TextLog()
        let suggester = ScriptedSuggester { file, _ in
            seenExcerpts.append(file.excerpt ?? "<nil>")
            if file.excerpt != nil { throw FolderSuggesterError.refused }
            return FolderProposal(folder: "Housing", confidence: .medium, reason: "A lease.")
        }
        let result = try await engine(suggester).suggest(root: fixture.root, rules: [])
        #expect(result.problems.isEmpty)
        #expect(result.suggestions.map(\.folderName) == ["Housing"])
        #expect(seenExcerpts.values.first != "<nil>")
        #expect(seenExcerpts.values.last == "<nil>")
    }

    @Test("A file refused with and without its excerpt falls back to the best shortlist folder at low confidence")
    func refusedTwiceFallsBackToShortlist() async throws {
        let travel = fixture.root.appendingPathComponent("Travel")
        try FileManager.default.createDirectory(at: travel, withIntermediateDirectories: false)
        try fixture.write("boarding-pass.txt", in: travel)
        try fixture.write("flight-booking.txt", "Boarding pass and flight details")
        let refusing = ScriptedSuggester { _, _ in throw FolderSuggesterError.refused }

        let first = try await engine(refusing).suggest(root: fixture.root, rules: [])
        let suggestion = try #require(first.suggestions.first)
        #expect(suggestion.folderName == "Travel")
        #expect(suggestion.confidence == .low)
        #expect(suggestion.reason.localizedCaseInsensitiveContains("couldn't read"))
        #expect(first.problems.isEmpty)

        // Remembered: a second run doesn't ask the model again.
        let second = try await engine(refusing).suggest(root: fixture.root, rules: [])
        #expect(second.asked == 0)
        #expect(second.suggestions.map(\.folderName) == ["Travel"])
    }

    @Test("A refusal with no existing folders is remembered until the file changes")
    func refusedWithNoFoldersRemembered() async throws {
        try FileManager.default.removeItem(at: dcu)
        let file = try fixture.write("private.txt", "Sensitive content")
        let refusing = ScriptedSuggester { _, _ in throw FolderSuggesterError.refused }

        let first = try await engine(refusing).suggest(root: fixture.root, rules: [])
        #expect(first.suggestions.isEmpty)
        let problem = try #require(first.problems.first)
        #expect(problem.message == SuggestionEngine.refusedEarlier)
        let snap = try #require(FileInfo.read(problem.url).snapshot)
        #expect(try index.wasRefused(problem.url, snapshot: snap))
        #expect(try !index.failedRecently(problem.url, snapshot: snap))

        // Next run skips the model altogether.
        let second = try await engine(refusing).suggest(root: fixture.root, rules: [])
        #expect(second.asked == 0)
        #expect(second.problems.map(\.message) == [SuggestionEngine.refusedEarlier])

        // Changing the file lets it be tried again.
        try Data("Updated safe text".utf8).write(to: file)
        let third = try await engine(housing).suggest(root: fixture.root, rules: [])
        #expect(third.asked == 1)
        #expect(third.suggestions.map(\.folderName) == ["Housing"])
    }

    @Test("A refusal during the yes/no check retries without the excerpt")
    func refusedInConfirmRetriesWithoutExcerpt() async throws {
        try setWhereFroms(try fixture.write("assignment.txt", "Sensitive excerpt"), ["https://www.dcu.ie/a.txt"])
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "Housing", confidence: .medium, reason: "") },
                                          confirm: { file, _ in
            if file.excerpt != nil { throw FolderSuggesterError.refused }
            return true
        })
        let result = try await engine(suggester).suggest(root: fixture.root, rules: [])
        let suggestion = try #require(result.suggestions.first)
        #expect(suggestion.folderName == "DCU" && suggestion.confidence == .high)
    }
}

private final class TextLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [String] = []
    var values: [String] { lock.withLock { _values } }
    func append(_ value: String) { lock.withLock { _values.append(value) } }
}
