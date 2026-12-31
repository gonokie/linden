// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("Suggestions grouped by the folder they'd go to")
struct SuggestionGroupTests {
    func suggestion(_ name: String, to folder: String, isNew: Bool = false,
                    confidence: SuggestionConfidence = .high) -> Suggestion {
        Suggestion(id: UUID(), source: URL(fileURLWithPath: "/d/\(name)"),
                   snapshot: FileSnapshot(device: 1, inode: 1, size: 1, modifiedNanoseconds: 0),
                   folderName: folder, isNewFolder: isNew, destination: URL(fileURLWithPath: "/d/\(folder)/\(name)"),
                   confidence: confidence, reason: "")
    }

    @Test("Biggest groups first, then by name; files keep their order inside a group")
    func grouping() {
        let list = [suggestion("a.pdf", to: "Travel"), suggestion("b.pdf", to: "Recipes"),
                    suggestion("c.pdf", to: "Travel"), suggestion("d.pdf", to: "Home"), suggestion("e.pdf", to: "Recipes"),
                    suggestion("f.pdf", to: "Travel")]
        let groups = list.groupedByFolder()
        #expect(groups.map(\.folderName) == ["Travel", "Recipes", "Home"])
        #expect(groups[0].suggestions.map(\.source.lastPathComponent) == ["a.pdf", "c.pdf", "f.pdf"])
        #expect(groups.map(\.id) == groups.map(\.folderName), "a folder name identifies its group")
    }

    @Test("A group is a new folder only if the model proposed it new, and shows its least sure answer")
    func summary() {
        let groups = [suggestion("a.pdf", to: "Taxes", isNew: true), suggestion("b.pdf", to: "Taxes", isNew: true, confidence: .medium),
                      suggestion("c.pdf", to: "Travel")].groupedByFolder()
        #expect(groups[0].isNewFolder)
        #expect(groups[0].lowestConfidence == .medium)
        #expect(!groups[1].isNewFolder)
        #expect(groups[1].lowestConfidence == .high)
    }
}
