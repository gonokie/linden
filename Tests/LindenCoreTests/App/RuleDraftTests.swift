// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("RuleDraft: the editable form behind the rule editor")
struct RuleDraftTests {
    @Test("Every kind of rule survives a round trip through the editor", arguments: [
        Rule(name: "Invoices", conditions: [.nameContains(text: "invoice"), .extensionIs(anyOf: ["pdf", "png"])],
             action: .moveToSubfolder(template: "Invoices/{year}")),
        Rule(name: "Old", isEnabled: false, match: .any,
             conditions: [.modifiedBefore(daysAgo: 30), .modifiedWithin(days: 7), .kindIs(kind: .diskImage)],
             action: .trash),
        Rule(name: "Big", conditions: [.sizeAtLeast(bytes: 50_000_000), .sizeAtMost(bytes: 2_000_000_000),
                                       .nameStartsWith(text: "IMG"), .nameEndsWith(text: "final")],
             action: .moveToFolder(path: "~/Archive", subfolderTemplate: "{year}")),
        Rule(name: "No subfolder", conditions: [.extensionIs(anyOf: ["zip"])],
             action: .moveToFolder(path: "/Volumes/Backup", subfolderTemplate: nil)),
        Rule(name: "Downloads", conditions: [.downloadedFrom(site: "dcu.ie")],
             action: .moveToSubfolder(template: "DCU")),
        Rule(name: "Older than a month", conditions: [.addedBefore(daysAgo: 30), .modifiedWithin(days: 7)],
             action: .trash),
        Rule(name: "Never opened", match: .any,
             conditions: [.openedBefore(daysAgo: 180), .createdBefore(daysAgo: 365), .openedWithin(days: 1)],
             action: .moveToSubfolder(template: "Old")),
    ])
    func roundTrip(rule: Rule) throws {
        #expect(try RuleDraft(rule).makeRule() == rule)
    }

    @Test("A new draft starts with one empty condition and is not valid yet")
    func newDraft() {
        let draft = RuleDraft()
        #expect(draft.conditions.count == 1)
        #expect(!draft.problems.isEmpty)
    }

    @Test("Extensions are typed as a comma-separated list")
    func extensionList() throws {
        var draft = RuleDraft()
        draft.name = "Images"
        draft.conditions[0].field = .extensionIs
        draft.conditions[0].text = " .JPG, png,, heic "
        draft.actionKind = .trash
        #expect(try draft.makeRule().conditions == [.extensionIs(anyOf: ["jpg", "png", "heic"])])
    }

    @Test("A download condition is typed as a site and saved as its registrable domain")
    func downloadCondition() throws {
        #expect(ConditionDraft.Field.downloadedFrom.title == "Downloaded from (site)")
        var draft = RuleDraft()
        draft.name = "DCU"
        draft.conditions[0].field = .downloadedFrom
        draft.conditions[0].text = " HTTPS://loop.dcu.ie/pluginfile.php "
        draft.actionKind = .trash
        #expect(try draft.makeRule().conditions == [.downloadedFrom(site: "dcu.ie")])

        draft.conditions[0].text = "not a site"
        #expect(draft.problems.contains("Condition 1 needs a site like dcu.ie."))
        #expect(throws: RuleDraftError.self) { try draft.makeRule() }
    }

    @Test("Date rows are named for the date they look at")
    func dateTitles() {
        #expect(ConditionDraft.Field.addedBefore.title == "Added more than (days ago)")
        #expect(ConditionDraft.Field.addedWithin.title == "Added within (days)")
        #expect(ConditionDraft.Field.openedBefore.title == "Last opened more than (days ago)")
        #expect(ConditionDraft.Field.openedWithin.title == "Last opened within (days)")
        #expect(ConditionDraft.Field.createdBefore.input == .number)
    }

    @Test("A date row needs a number of days")
    func dateProblem() {
        var draft = RuleDraft()
        draft.name = "Old"
        draft.conditions[0].field = .addedBefore
        draft.conditions[0].number = -1
        draft.actionKind = .trash
        #expect(draft.problems.contains("Condition 1 needs a number of 0 or more."))
    }

    @Test("Problems are explained in plain words")
    func problems() {
        var draft = RuleDraft()
        draft.name = "  "
        draft.conditions[0].field = .nameContains
        draft.conditions[0].text = ""
        draft.actionKind = .moveToSubfolder
        draft.template = "../outside"
        let problems = draft.problems
        #expect(problems.contains("Give the rule a name."))
        #expect(problems.contains("Condition 1 needs some text."))
        #expect(problems.contains { $0.hasPrefix("The folder template is not valid") })
        #expect(throws: RuleDraftError.self) { try draft.makeRule() }
    }

    @Test("A rule needs at least one condition")
    func needsConditions() {
        var draft = RuleDraft()
        draft.name = "Empty"
        draft.conditions = []
        draft.actionKind = .trash
        #expect(draft.problems == ["Add at least one condition."])
    }

    @Test("Moving to a folder needs a full path")
    func folderPath() {
        var draft = RuleDraft(Rule(name: "x", conditions: [.extensionIs(anyOf: ["zip"])], action: .trash))
        draft.actionKind = .moveToFolder
        draft.folderPath = "relative/path"
        #expect(draft.problems == ["Choose the folder to move files to."])
        draft.folderPath = "~/Archive"
        #expect(draft.problems.isEmpty)
    }

    @Test("Sizes are edited in megabytes and negative numbers are refused")
    func sizes() throws {
        var draft = RuleDraft()
        draft.name = "Big"
        draft.conditions[0].field = .sizeAtLeast
        draft.conditions[0].number = 1.5
        draft.actionKind = .trash
        #expect(try draft.makeRule().conditions == [.sizeAtLeast(bytes: 1_500_000)])
        draft.conditions[0].number = -1
        #expect(draft.problems == ["Condition 1 needs a number of 0 or more."])
    }

    @Test("Very large size or day numbers are rejected instead of overflowing")
    func oversizedNumbersRejected() {
        var sizeDraft = RuleDraft()
        sizeDraft.name = "Huge"
        sizeDraft.conditions[0].field = .sizeAtLeast
        sizeDraft.conditions[0].number = 1e13
        sizeDraft.actionKind = .trash
        #expect(!sizeDraft.problems.isEmpty)
        #expect(throws: RuleDraftError.self) { try sizeDraft.makeRule() }

        var dateDraft = RuleDraft()
        dateDraft.name = "Ancient"
        dateDraft.conditions[0].field = .modifiedBefore
        dateDraft.conditions[0].number = 1e20
        dateDraft.actionKind = .trash
        #expect(!dateDraft.problems.isEmpty)
        #expect(throws: RuleDraftError.self) { try dateDraft.makeRule() }
    }

    @Test("Editing keeps the rule's identity")
    func keepsID() throws {
        let rule = Rule(name: "x", conditions: [.extensionIs(anyOf: ["zip"])], action: .trash)
        var draft = RuleDraft(rule)
        draft.name = "renamed"
        #expect(try draft.makeRule().id == rule.id)
    }
}
