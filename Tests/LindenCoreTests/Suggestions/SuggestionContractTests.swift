// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

/// A lease and an NDA are both contracts, but about different matters: they
/// must not end up in a new folder named after whichever came first (#53).
@Suite("SuggestionEngine: contracts")
struct SuggestionContractTests {
    let fixture: ExecutionFixture
    init() throws { fixture = try ExecutionFixture() }

    func write(_ name: String, secondsAgo: TimeInterval) throws {
        let url = try fixture.write(name)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -secondsAgo)], ofItemAtPath: url.path)
    }

    func suggest(_ suggester: ScriptedSuggester) async throws -> [String: Suggestion] {
        let result = try await SuggestionEngine(suggester: suggester).suggest(root: fixture.root, rules: [])
        return Dictionary(uniqueKeysWithValues: result.suggestions.map { ($0.source.lastPathComponent, $0) })
    }

    @Test("Contracts about different matters share a Contracts folder, not one named after the first")
    func contractsTogether() async throws {
        // Any folder, so the model is asked to choose and says what kind each file is.
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("sql"), withIntermediateDirectories: false)
        try write("nda.txt", secondsAgo: 10)
        try write("lease.txt", secondsAgo: 20)
        // The model reuses the NDA folder for the lease, and its check agrees.
        let suggester = ScriptedSuggester({ file, folders in
            if folders.contains(where: { $0.name == "NDA" }) { return FolderProposal(folder: "NDA", confidence: .high, reason: "") }
            return FolderProposal(folder: file.name == "nda.txt" ? "NDA" : "Housing", confidence: .medium, reason: "")
        }, confirm: { _, _ in true }, kind: { _ in .contract })

        let byName = try await suggest(suggester)
        #expect(byName["nda.txt"]?.folderName == "Contracts")
        #expect(byName["lease.txt"]?.folderName == "Contracts")
        #expect(byName.values.allSatisfy { $0.isNewFolder })
    }

    @Test("A contract filed in a folder for its topic doesn't pull other contracts in after it")
    func topicalFolderNotFollowed() async throws {
        let housing = fixture.root.appendingPathComponent("Housing", isDirectory: true)
        try FileManager.default.createDirectory(at: housing, withIntermediateDirectories: false)
        try fixture.write("lease 2025.txt", in: housing)
        try write("lease.txt", secondsAgo: 10)
        try write("nda.txt", secondsAgo: 20)
        let suggester = ScriptedSuggester({ file, _ in
            FolderProposal(folder: file.name == "lease.txt" ? "Housing" : "NDA", confidence: .medium, reason: "")
        }, confirm: { file, folder in file.name == "lease.txt" && folder.name == "Housing" }, kind: { _ in .contract })

        let byName = try await suggest(suggester)
        #expect(byName["lease.txt"]?.folderName == "Housing")
        #expect(byName["nda.txt"]?.folderName == "Contracts")
    }

    @Test("Only contracts are limited to their own folder; other kinds follow wherever the first went")
    func gathers() {
        #expect(DocumentKind.contract.gathers(in: "Contracts"))
        #expect(DocumentKind.contract.gathers(in: "contracts"))
        #expect(!DocumentKind.contract.gathers(in: "Housing"))
        #expect(DocumentKind.resume.gathers(in: "Career"))
        #expect(!DocumentKind.lectureMaterial.gathers(in: "Lectures"))
    }
}
