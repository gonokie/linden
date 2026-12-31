// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("Turning an AI suggestion into a rule")
struct RuleFromSuggestionTests {
    func suggestion(_ name: String, to folder: String = "Invoices", in root: String = "/Users/me/Downloads") -> Suggestion {
        Suggestion(id: UUID(), source: URL(fileURLWithPath: "\(root)/\(name)"),
                   snapshot: FileSnapshot(device: 1, inode: 1, size: 1, modifiedNanoseconds: 0),
                   folderName: folder, isNewFolder: false,
                   destination: URL(fileURLWithPath: "\(root)/\(folder)/\(name)"), confidence: .high, reason: "")
    }

    func file(_ name: String, site: String? = nil) -> FileInfo {
        FileInfo(url: URL(fileURLWithPath: "/Users/me/Downloads/\(name)"), type: .regularFile, size: 1,
                 created: Date(), modified: Date(), isBusy: false, downloadSite: site)
    }

    @Test("A single file's extension alone would catch every file of that type, so a name condition is left to fill in")
    func singleFile() throws {
        var draft = RuleDraft(suggestion: suggestion("acme-march.pdf"))
        #expect(draft.name == "Move to Invoices")
        #expect(draft.actionKind == .moveToSubfolder)
        #expect(draft.template == "Invoices")
        #expect(draft.conditions.map(\.field) == [.extensionIs, .nameContains])
        #expect(draft.problems == ["Condition 2 needs some text."])

        draft.conditions[1].text = "acme"
        let rule = try draft.makeRule()
        #expect(rule.match == .all)
        #expect(rule.conditions == [.extensionIs(anyOf: ["pdf"]), .nameContains(text: "acme")])
        #expect(rule.action == .moveToSubfolder(template: "Invoices"))
    }

    @Test("The site the file was downloaded from becomes a condition")
    func site() throws {
        let rule = try RuleDraft(suggestion: suggestion("statement.pdf"), site: "aib.ie").makeRule()
        #expect(rule.conditions == [.downloadedFrom(site: "aib.ie"), .extensionIs(anyOf: ["pdf"])])
        #expect(rule.matches(file("statement.pdf", site: "aib.ie"), now: Date()))
        #expect(!rule.matches(file("statement.pdf", site: "other.com"), now: Date()))
    }

    @Test("Files going to the same folder share a name prefix and their extensions")
    func siblings() throws {
        let all = [suggestion("Invoice_2024_01.pdf"), suggestion("invoice_2024_02.PDF"),
                   suggestion("Invoice_2025_07.docx"), suggestion("holiday.jpg", to: "Photos")]
        let rule = try RuleDraft(suggestion: all[0], alongside: all).makeRule()
        #expect(rule.conditions == [.nameStartsWith(text: "Invoice"), .extensionIs(anyOf: ["docx", "pdf"])])
        #expect(rule.matches(file("INVOICE-99.docx"), now: Date()))
        #expect(!rule.matches(file("holiday.jpg"), now: Date()))
    }

    @Test("A prefix too short to mean anything is left out, and a name condition is left to fill in instead")
    func shortPrefix() {
        let all = [suggestion("ab1.pdf"), suggestion("ab2.pdf"), suggestion("zzz.pdf", to: "Other")]
        #expect(RuleDraft(suggestion: all[0], alongside: all).problems == ["Condition 2 needs some text."])
        let unrelated = [suggestion("cat.pdf"), suggestion("dog.pdf")]
        #expect(RuleDraft(suggestion: unrelated[0], alongside: unrelated).conditions.map(\.field)
                == [.extensionIs, .nameContains])
    }

    @Test("A file with nothing to go on gets an empty condition to fill in, so it can't match everything")
    func nothingToGoOn() {
        let draft = RuleDraft(suggestion: suggestion("README"))
        #expect(draft.conditions.count == 1)
        #expect(draft.problems == ["Condition 1 needs some text."])
    }

    @MainActor
    @Test("The app builds the draft from the suggestion's own file, reading where it came from")
    func fromModel() async throws {
        let fixture = try ExecutionFixture()
        let model = LindenModel(config: ConfigStore(url: fixture.tmp.url.appendingPathComponent("config.json")),
                                history: fixture.store, service: AutomationService(runner: fixture.runner))
        let pdf = try fixture.write("bill.pdf")
        try setWhereFroms(pdf, ["https://www.electricireland.ie/bills/1"])
        let rule = try model.ruleDraft(from: suggestion("bill.pdf", in: fixture.root.path)).makeRule()
        #expect(rule.conditions.first == .downloadedFrom(site: "electricireland.ie"))
    }
}
