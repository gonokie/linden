// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("FolderShortlist: the few folders worth asking the model about")
struct FolderShortlistTests {
    let folders = [
        FolderProfile(name: "agvance-deploy", sampleNames: ["docker-compose.yml", "nginx.conf"]),
        FolderProfile(name: "Housing", sampleNames: ["lease-2025.pdf", "tenancy agreement.pdf"]),
        FolderProfile(name: "sql", sampleNames: ["Tutorial3_SQL.pdf", "joins.sql"]),
        FolderProfile(name: "Recipes", sampleNames: ["lasagne.txt", "banana bread.pdf"]),
        FolderProfile(name: "Travel", sampleNames: ["boarding-pass.pdf", "hotel booking.pdf"]),
        FolderProfile(name: "Photos", sampleNames: ["IMG_0001.jpg"]),
        FolderProfile(name: "DCU", sampleNames: ["1.png"], contentHints: ["Text in the picture: Dublin City University"]),
    ]

    func sample(_ name: String, _ excerpt: String? = nil) -> FileSample {
        FileSample(name: name, kind: .document, size: 1, created: fixedNow, excerpt: excerpt)
    }

    struct Case: Sendable {
        let name: String
        let excerpt: String?
        let expected: String
    }

    @Test("Folders that share words with the file come first", arguments: [
        Case(name: "Tutorial5_SQL_Solutions.pdf", excerpt: nil, expected: "sql"),
        Case(name: "rent.pdf", excerpt: "This tenancy agreement and lease is between the landlord and tenant", expected: "Housing"),
        Case(name: "form.pdf", excerpt: "Dublin City University staff leaver form", expected: "DCU"),
        Case(name: "flight.pdf", excerpt: "Boarding pass. Gate 12. Your hotel booking is confirmed", expected: "Travel"),
    ])
    func relevantFirst(_ test: Case) {
        let ranked = FolderShortlist.rank(sample(test.name, test.excerpt), among: folders, limit: 3)
        #expect(ranked.first?.name == test.expected)
    }

    @Test("At most the limit, and all folders when there are fewer")
    func limit() {
        #expect(FolderShortlist.rank(sample("x.pdf"), among: folders, limit: 3).count == 3)
        #expect(FolderShortlist.rank(sample("x.pdf"), among: folders, limit: 50).count == folders.count)
        #expect(FolderShortlist.rank(sample("x.pdf"), among: [], limit: 3).isEmpty)
    }

    @Test("Best picks the strongest match even when there are only a few folders")
    func bestSmallList() {
        let two = [FolderProfile(name: "Recipes", sampleNames: ["lasagne.txt"]),
                   FolderProfile(name: "Travel", sampleNames: ["boarding-pass.pdf"])]
        #expect(FolderShortlist.best(sample("flight.pdf", "Boarding pass to Lisbon"), among: two)?.name == "Travel")
        #expect(FolderShortlist.best(sample("anything.pdf"), among: [two[0]])?.name == "Recipes")
        #expect(FolderShortlist.best(sample("anything.pdf"), among: []) == nil)
    }

    @Test("With nothing to go on, the original order is kept")
    func stable() {
        let names = FolderShortlist.rank(sample("0000314873.pdf"), among: folders, limit: 50).map(\.name)
        #expect(Set(names) == Set(folders.map(\.name)))
        #expect(FolderShortlist.rank(sample("0000314873.pdf"), among: folders, limit: 50).map(\.name) == names)
    }

    @Test("The engine offers the model only the shortlist")
    func engineUsesShortlist() async throws {
        let fixture = try ExecutionFixture()
        for index in 1...20 {
            let folder = fixture.root.appendingPathComponent("Topic\(index)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        try fixture.write("notes.txt", "Some notes.")
        let offered = OfferedFolders()
        let suggester = ScriptedSuggester({ _, folders in
            offered.record(folders.count)
            return FolderProposal(folder: "Notes", confidence: .medium, reason: "")
        })
        _ = try await SuggestionEngine(suggester: suggester).suggest(root: fixture.root, rules: [])
        #expect(!offered.counts.isEmpty && offered.counts.allSatisfy { $0 <= SuggestionEngine.shortlistSize })
    }
}

final class OfferedFolders: @unchecked Sendable {
    private let lock = NSLock()
    private var _counts: [Int] = []
    var counts: [Int] { lock.withLock { _counts } }
    func record(_ count: Int) { lock.withLock { _counts.append(count) } }
}
