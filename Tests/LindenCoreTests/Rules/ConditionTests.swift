// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("Conditions")
struct ConditionTests {
    func matches(_ condition: Condition, _ file: FileInfo) -> Bool {
        condition.matches(file, now: fixedNow)
    }

    @Test("Name conditions look at the name without its extension, ignoring case and accents")
    func nameMatching() {
        let file = fakeFile("Facture-Électricité March.PDF")
        #expect(matches(.nameContains(text: "electricite"), file))
        #expect(matches(.nameStartsWith(text: "facture"), file))
        #expect(matches(.nameEndsWith(text: "MARCH"), file))
        #expect(!matches(.nameEndsWith(text: "pdf"), file))       // extension is not part of the name
        #expect(!matches(.nameStartsWith(text: "march"), file))
        #expect(!matches(.nameContains(text: "invoice"), file))
    }

    @Test("Empty text never matches, so a half-written rule can't sweep a folder")
    func emptyTextMatchesNothing() {
        #expect(!matches(.nameContains(text: ""), fakeFile("anything.txt")))
        #expect(!matches(.nameStartsWith(text: "  "), fakeFile("anything.txt")))
    }

    @Test("Extension matching ignores case and a leading dot")
    func extensionMatching() {
        #expect(matches(.extensionIs(anyOf: ["pdf", ".JPG"]), fakeFile("a.jpg")))
        #expect(matches(.extensionIs(anyOf: ["pdf"]), fakeFile("a.PDF")))
        #expect(!matches(.extensionIs(anyOf: ["pdf"]), fakeFile("a.pdf.zip")))
        #expect(!matches(.extensionIs(anyOf: ["pdf"]), fakeFile("README")))
    }

    @Test("Kinds come from the system's file types", arguments: [
        ("photo.jpeg", FileKind.image), ("shot.PNG", .image), ("clip.mov", .video), ("song.mp3", .audio),
        ("doc.pdf", .pdf), ("notes.txt", .document), ("letter.docx", .document), ("sheet.xlsx", .spreadsheet),
        ("deck.key", .presentation), ("bundle.zip", .archive), ("installer.dmg", .diskImage), ("mystery.zzqx", .other),
    ])
    func kinds(name: String, kind: FileKind) {
        #expect(FileKind(for: fakeFile(name)) == kind)
        #expect(matches(.kindIs(kind: kind), fakeFile(name)))
    }

    @Test("Size bounds are inclusive")
    func sizes() {
        let file = fakeFile("a.bin", size: 5_000)
        #expect(matches(.sizeAtLeast(bytes: 5_000), file))
        #expect(!matches(.sizeAtLeast(bytes: 5_001), file))
        #expect(matches(.sizeAtMost(bytes: 5_000), file))
        #expect(!matches(.sizeAtMost(bytes: 4_999), file))
    }

    @Test("Modified-date conditions")
    func modifiedDates() {
        let old = fakeFile("old.txt", modified: daysAgo(40))
        let recent = fakeFile("new.txt", modified: daysAgo(2))
        #expect(matches(.modifiedBefore(daysAgo: 30), old))
        #expect(!matches(.modifiedBefore(daysAgo: 30), recent))
        #expect(matches(.modifiedWithin(days: 7), recent))
        #expect(!matches(.modifiedWithin(days: 7), old))
    }

    @Test("Download conditions match the site the file came from, however it is written")
    func downloadSite() {
        let file = fakeFile("a.pdf", downloadSite: "dcu.ie")
        #expect(matches(.downloadedFrom(site: "dcu.ie"), file))
        #expect(matches(.downloadedFrom(site: "DCU.IE"), file))
        #expect(matches(.downloadedFrom(site: "loop.dcu.ie"), file))          // a subdomain is the same site
        #expect(matches(.downloadedFrom(site: " https://loop.dcu.ie/x "), file))
        #expect(!matches(.downloadedFrom(site: "github.com"), file))
        #expect(!matches(.downloadedFrom(site: ""), file))                    // a half-written rule matches nothing
    }

    @Test("A file with no download record never matches a download condition")
    func noDownloadRecord() {
        #expect(!matches(.downloadedFrom(site: "dcu.ie"), fakeFile("a.pdf")))
        #expect(!matches(.downloadedFrom(site: "not a site"), fakeFile("a.pdf", downloadSite: "dcu.ie")))
    }

    @Test("Date-added conditions look at when the file arrived in the folder")
    func dateAdded() {
        let old = fakeFile("old.pdf", added: daysAgo(40))
        let recent = fakeFile("new.pdf", added: daysAgo(2))
        #expect(matches(.addedBefore(daysAgo: 30), old))
        #expect(!matches(.addedBefore(daysAgo: 30), recent))
        #expect(matches(.addedWithin(days: 7), recent))
        #expect(!matches(.addedWithin(days: 7), old))
    }

    @Test("Created-date conditions")
    func dateCreated() {
        let old = fakeFile("old.pdf", created: daysAgo(400))
        #expect(matches(.createdBefore(daysAgo: 365), old))
        #expect(!matches(.createdWithin(days: 365), old))
        #expect(matches(.createdWithin(days: 7), fakeFile("new.pdf", created: daysAgo(1))))
    }

    @Test("Last-opened conditions")
    func lastOpened() {
        let stale = fakeFile("stale.pdf", lastOpened: daysAgo(200))
        #expect(matches(.openedBefore(daysAgo: 180), stale))
        #expect(!matches(.openedWithin(days: 180), stale))
        #expect(matches(.openedWithin(days: 3), fakeFile("fresh.pdf", lastOpened: daysAgo(1))))
    }

    @Test("A file with no recorded date never matches that condition")
    func missingDates() {
        let bare = fakeFile("bare.pdf")
        #expect(!matches(.addedBefore(daysAgo: 30), bare))
        #expect(!matches(.addedWithin(days: 30), bare))
        #expect(!matches(.openedBefore(daysAgo: 30), bare))
        #expect(!matches(.openedWithin(days: 30), bare))
    }

    @Test("Only conditions whose answer can change with time are time-based")
    func timeBased() {
        #expect(Condition.modifiedBefore(daysAgo: 30).isTimeBased)
        #expect(Condition.modifiedWithin(days: 7).isTimeBased)
        #expect(Condition.addedBefore(daysAgo: 30).isTimeBased)
        #expect(Condition.addedWithin(days: 7).isTimeBased)
        #expect(Condition.createdBefore(daysAgo: 365).isTimeBased)
        #expect(Condition.createdWithin(days: 30).isTimeBased)
        #expect(Condition.openedBefore(daysAgo: 180).isTimeBased)
        #expect(Condition.openedWithin(days: 3).isTimeBased)
        #expect(!Condition.nameContains(text: "invoice").isTimeBased)
        #expect(!Condition.extensionIs(anyOf: ["pdf"]).isTimeBased)
        #expect(!Condition.kindIs(kind: .pdf).isTimeBased)
        #expect(!Condition.sizeAtLeast(bytes: 1).isTimeBased)
    }
}

@Suite("Rules")
struct RuleMatchingTests {
    let pdf = Condition.extensionIs(anyOf: ["pdf"])
    let invoice = Condition.nameContains(text: "invoice")

    @Test("All mode needs every condition")
    func allMode() {
        let rule = Rule(name: "r", match: .all, conditions: [pdf, invoice], action: .trash)
        #expect(rule.matches(fakeFile("invoice-12.pdf"), now: fixedNow))
        #expect(!rule.matches(fakeFile("receipt.pdf"), now: fixedNow))
    }

    @Test("Any mode needs one condition")
    func anyMode() {
        let rule = Rule(name: "r", match: .any, conditions: [pdf, invoice], action: .trash)
        #expect(rule.matches(fakeFile("receipt.pdf"), now: fixedNow))
        #expect(rule.matches(fakeFile("invoice.txt"), now: fixedNow))
        #expect(!rule.matches(fakeFile("photo.jpg"), now: fixedNow))
    }

    @Test("A rule with no conditions matches nothing")
    func emptyRule() {
        let rule = Rule(name: "r", match: .any, conditions: [], action: .trash)
        #expect(!rule.matches(fakeFile("a.pdf"), now: fixedNow))
        let allRule = Rule(name: "r", match: .all, conditions: [], action: .trash)
        #expect(!allRule.matches(fakeFile("a.pdf"), now: fixedNow))
    }

    @Test("Rules decode from readable JSON, with sensible defaults")
    func decoding() throws {
        let json = """
        [
          { "name": "Invoices",
            "conditions": [ { "extensionIs": { "anyOf": ["pdf"] } }, { "nameContains": { "text": "invoice" } } ],
            "action": { "moveToSubfolder": { "template": "Invoices/{year}" } } },
          { "name": "Old installers", "enabled": false, "match": "any",
            "conditions": [ { "kindIs": { "kind": "diskImage" } } ],
            "action": { "trash": {} } }
        ]
        """
        let rules = try JSONDecoder().decode([Rule].self, from: Data(json.utf8))
        #expect(rules.count == 2)
        #expect(rules[0].isEnabled && rules[0].match == .all)
        #expect(rules[0].action == .moveToSubfolder(template: "Invoices/{year}"))
        #expect(!rules[1].isEnabled && rules[1].match == .any)
        #expect(rules[1].conditions == [.kindIs(kind: .diskImage)])
        #expect(rules[0].id != rules[1].id)
    }

    @Test("Date conditions are written the same way the existing ones are")
    func decodingDates() throws {
        let json = """
        [
          { "name": "Old downloads",
            "conditions": [ { "addedBefore": { "daysAgo": 30 } }, { "openedWithin": { "days": 180 } },
                            { "createdBefore": { "daysAgo": 365 } } ],
            "action": { "trash": {} } }
        ]
        """
        let rules = try JSONDecoder().decode([Rule].self, from: Data(json.utf8))
        #expect(rules[0].conditions == [.addedBefore(daysAgo: 30), .openedWithin(days: 180), .createdBefore(daysAgo: 365)])
    }
}
