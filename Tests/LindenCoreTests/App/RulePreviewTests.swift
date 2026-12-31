// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("Rule editor: live preview of matching files, and starter presets")
struct RulePreviewTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func file(_ name: String, type: FileInfo.EntryType = .regularFile, addedDaysAgo days: Double = 0) -> FileInfo {
        FileInfo(url: URL(fileURLWithPath: "/Users/me/Downloads/\(name)"), type: type, size: 1, created: now,
                 modified: now, isBusy: false, added: now.addingTimeInterval(-days * 86_400))
    }

    var files: [FileInfo] {
        [file("invoice-march.pdf"), file("Invoice-april.PDF"), file("notes.txt"), file(".invoice-hidden.pdf"),
         file("invoices", type: .directory), file("invoice-link.pdf", type: .symbolicLink)]
    }

    func draft(_ conditions: [ConditionDraft], match: MatchMode = .all) -> RuleDraft {
        var draft = RuleDraft()
        draft.conditions = conditions
        draft.match = match
        return draft
    }

    @Test("Shows the visible files the conditions match, as they're typed, ignoring folders and links")
    func matches() throws {
        let preview = try #require(draft([ConditionDraft(field: .nameContains, text: "invoice")])
            .preview(of: files, after: [], now: now))
        #expect(preview.matching == ["invoice-march.pdf", "Invoice-april.PDF"])
        #expect(preview.takenEarlier.isEmpty)
        #expect(preview.summary(folder: "Downloads") == "Matches 2 files in Downloads")
    }

    @Test("Any-of matching, and nothing matching, read naturally")
    func anyAndNone() throws {
        let any = draft([ConditionDraft(field: .extensionIs, text: "txt"), ConditionDraft(field: .nameStartsWith, text: "Invoice-a")],
                        match: .any)
        let preview = try #require(any.preview(of: files, after: [], now: now))
        #expect(preview.matching == ["Invoice-april.PDF", "notes.txt"])
        let none = try #require(draft([ConditionDraft(field: .nameContains, text: "zzz")]).preview(of: files, after: [], now: now))
        #expect(none.summary(folder: "Downloads") == "Matches no files in Downloads right now")
        let one = try #require(draft([ConditionDraft(field: .extensionIs, text: "txt")]).preview(of: files, after: [], now: now))
        #expect(one.summary(folder: "Downloads") == "Matches 1 file in Downloads")
    }

    @Test("A condition that isn't filled in yet gives no preview rather than a misleading one")
    func unfinished() {
        #expect(draft([ConditionDraft(field: .nameContains, text: "")]).preview(of: files, after: [], now: now) == nil)
        #expect(draft([]).preview(of: files, after: [], now: now) == nil)
    }

    @Test("Files an earlier rule takes first are counted apart, since the first matching rule wins")
    func earlierRules() throws {
        let earlier = Rule(name: "April", conditions: [.nameContains(text: "april")], action: .trash)
        let off = Rule(name: "Off", isEnabled: false, conditions: [.nameContains(text: "march")], action: .trash)
        let preview = try #require(draft([ConditionDraft(field: .nameContains, text: "invoice")])
            .preview(of: files, after: [earlier, off], now: now))
        #expect(preview.matching == ["invoice-march.pdf"])
        #expect(preview.takenEarlier == ["Invoice-april.PDF"])
        #expect(preview.summary(folder: "Downloads") == "Matches 1 file in Downloads (1 more is taken by an earlier rule)")
    }

    @Test("Every preset opens as a valid rule that does what its title says")
    func presets() throws {
        #expect(RulePreset.allCases.count == 3)
        for preset in RulePreset.allCases {
            #expect(preset.draft.problems.isEmpty, "\(preset.title)")
            #expect(preset.draft.name == preset.title)
        }
        let screenshots = try RulePreset.screenshots.draft.makeRule()
        #expect(screenshots.matches(file("Screenshot 2026-12-01 at 10.00.00.png"), now: now))
        #expect(!screenshots.matches(file("Screenshot notes.txt"), now: now))
        #expect(screenshots.action == .moveToSubfolder(template: "Screenshots/{year}-{month}"))

        let invoices = try RulePreset.invoices.draft.makeRule()
        #expect(invoices.matches(file("ACME Invoice 42.pdf"), now: now))
        #expect(!invoices.matches(file("invoice.docx"), now: now))

        let installers = try RulePreset.oldInstallers.draft.makeRule()
        #expect(installers.action == .trash)
        #expect(installers.matches(file("Tool.dmg", addedDaysAgo: 40), now: now))
        #expect(!installers.matches(file("Tool.dmg", addedDaysAgo: 2), now: now))
        #expect(!installers.matches(file("Tool.zip", addedDaysAgo: 40), now: now))
    }

    @Test("Each preset is a fresh rule, so adding one twice gives two rules")
    func presetsAreFresh() {
        #expect(RulePreset.invoices.draft.id != RulePreset.invoices.draft.id)
    }

    @MainActor
    @Test("The app reads the folder's files for the preview and knows which rules come first")
    func fromModel() throws {
        let fixture = try ExecutionFixture()
        let model = LindenModel(config: ConfigStore(url: fixture.tmp.url.appendingPathComponent("config.json")),
                                history: fixture.store, service: AutomationService(runner: fixture.runner))
        model.addFolder(fixture.root)
        let id = try #require(model.folders.first?.id)
        fixture.rules.forEach { model.saveRule($0, in: id) }
        try fixture.write("a.pdf")
        try fixture.write("b.txt")

        #expect(model.filesForPreview(in: id).map(\.name).sorted() == ["a.pdf", "b.txt"])
        #expect(model.rules(before: fixture.rules[1].id, in: id).map(\.name) == ["PDFs"])
        #expect(model.rules(before: UUID(), in: id).map(\.name) == ["PDFs", "Junk"], "a new rule goes last")
        #expect(model.filesForPreview(in: UUID()).isEmpty)
    }
}
