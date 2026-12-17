// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("Planner: what would happen, without touching anything")
struct PlannerTests {
    let root = URL(fileURLWithPath: "/w")
    let pdfs = Rule(name: "PDFs", conditions: [.extensionIs(anyOf: ["pdf"])], action: .moveToSubfolder(template: "Documents"))
    let images = Rule(name: "Images", conditions: [.kindIs(kind: .image)], action: .moveToSubfolder(template: "Pictures/{year}"))

    func planner(existing: Set<String> = []) -> Planner {
        Planner(now: fixedNow, calendar: utcCalendar, itemExists: { existing.contains($0.path) })
    }

    @Test("Matching files get a move into the rule's folder")
    func basicMove() {
        let plan = planner().plan(root: root, files: [fakeFile("a.pdf"), fakeFile("b.png")], rules: [pdfs, images])
        #expect(plan.steps.map(\.operation) == [
            .move(to: URL(fileURLWithPath: "/w/Documents/a.pdf")),
            .move(to: URL(fileURLWithPath: "/w/Pictures/2026/b.png")),
        ])
        #expect(plan.steps.map(\.ruleName) == ["PDFs", "Images"])
        #expect(plan.skipped.isEmpty)
    }

    @Test("The first matching rule wins, like Hazel")
    func firstRuleWins() {
        let trashPDFs = Rule(name: "Trash PDFs", conditions: [.extensionIs(anyOf: ["pdf"])], action: .trash)
        let plan = planner().plan(root: root, files: [fakeFile("a.pdf")], rules: [trashPDFs, pdfs])
        #expect(plan.steps.map(\.operation) == [.trash])
    }

    @Test("Disabled rules are ignored")
    func disabledRule() {
        var off = pdfs
        off.isEnabled = false
        let plan = planner().plan(root: root, files: [fakeFile("a.pdf")], rules: [off])
        #expect(plan.steps.isEmpty)
        #expect(plan.skipped == [Skip(url: URL(fileURLWithPath: "/w/a.pdf"), reason: .noMatchingRule)])
    }

    @Test("Hidden files are left alone and not even reported")
    func hiddenFiles() {
        let plan = planner().plan(root: root, files: [fakeFile(".DS_Store"), fakeFile(".secret.pdf")], rules: [pdfs])
        #expect(plan.steps.isEmpty && plan.skipped.isEmpty)
    }

    @Test("Busy files, symbolic links, and other odd entries are skipped with a reason")
    func unsafeEntries() {
        let files = [
            fakeFile("downloading.pdf", isBusy: true),
            fakeFile("link.pdf", type: .symbolicLink),
            fakeFile("socket.pdf", type: .other),
        ]
        let plan = planner().plan(root: root, files: files, rules: [pdfs])
        #expect(plan.steps.isEmpty)
        #expect(plan.skipped.map(\.reason) == [.busy, .symbolicLink, .notARegularFile])
    }

    @Test("Folders are left alone without being listed, so Preview shows only files")
    func foldersAreNotListed() {
        let files = [fakeFile("Travel", type: .directory), fakeFile("Folder.pdf", type: .directory),
                     fakeFile("ticket.pdf")]
        let plan = planner().plan(root: root, files: files, rules: [pdfs])
        #expect(plan.steps.map(\.source.lastPathComponent) == ["ticket.pdf"])
        #expect(plan.skipped.isEmpty)
    }

    @Test("Name clashes get a Finder-style number instead of overwriting")
    func conflicts() {
        let plan = planner(existing: ["/w/Documents/a.pdf", "/w/Documents/a 2.pdf"])
            .plan(root: root, files: [fakeFile("a.pdf")], rules: [pdfs])
        #expect(plan.steps.map(\.operation) == [.move(to: URL(fileURLWithPath: "/w/Documents/a 3.pdf"))])
    }

    @Test("Two files planned to the same name don't collide with each other")
    func plannedConflicts() {
        let files = [fakeFile("a.pdf", in: "/w"), fakeFile("a.pdf", in: "/w/sub")]
        let plan = planner().plan(root: root, files: files, rules: [pdfs])
        #expect(plan.steps.map(\.operation) == [
            .move(to: URL(fileURLWithPath: "/w/Documents/a.pdf")),
            .move(to: URL(fileURLWithPath: "/w/Documents/a 2.pdf")),
        ])
    }

    @Test("Files already in their destination are skipped, so rules can't loop")
    func alreadyInPlace() {
        let plan = planner().plan(root: root, files: [fakeFile("a.pdf", in: "/w/Documents")], rules: [pdfs])
        #expect(plan.steps.isEmpty)
        #expect(plan.skipped.map(\.reason) == [.alreadyInPlace])
    }

    @Test("A folder the user picked elsewhere is allowed, with an optional template inside")
    func moveToFolder() {
        let archive = Rule(name: "Archive", conditions: [.extensionIs(anyOf: ["zip"])],
                           action: .moveToFolder(path: "/archive", subfolderTemplate: "{year}"))
        let plan = planner().plan(root: root, files: [fakeFile("a.zip")], rules: [archive])
        #expect(plan.steps.map(\.operation) == [.move(to: URL(fileURLWithPath: "/archive/2026/a.zip"))])
    }

    @Test("Relative or malformed destinations are refused, with the reason")
    func badDestinations() {
        let relative = Rule(name: "Bad", conditions: [.extensionIs(anyOf: ["zip"])],
                            action: .moveToFolder(path: "archive", subfolderTemplate: nil))
        let climbing = Rule(name: "Bad", conditions: [.extensionIs(anyOf: ["pdf"])],
                            action: .moveToSubfolder(template: "../outside"))
        let plan = planner().plan(root: root, files: [fakeFile("a.zip"), fakeFile("b.pdf")], rules: [relative, climbing])
        #expect(plan.steps.isEmpty)
        #expect(plan.skipped.count == 2)
        for skip in plan.skipped {
            guard case .invalidDestination = skip.reason else {
                Issue.record("expected invalidDestination, got \(skip.reason)")
                continue
            }
        }
    }

    @Test("Long filenames stay within the 255-byte APFS limit when numbered")
    func freeNameCapsLength() throws {
        let longName = String(repeating: "a", count: 250) + ".pdf"
        let existing: Set<String> = ["/w/Documents/\(longName)"]
        let target = try #require(Planner.freeName(longName, in: URL(fileURLWithPath: "/w/Documents"),
                                                   claimed: existing, itemExists: { _ in false }))
        #expect(target.lastPathComponent.utf8.count <= 255)
        #expect(target.lastPathComponent.hasSuffix(" 2.pdf"))
        #expect(target.lastPathComponent != longName)
    }

    @Test("Dangling symbolic links count as occupied when picking a free name")
    func freeNameDetectsDanglingSymlink() throws {
        let tmp = try TempDir()
        let link = tmp.url.appendingPathComponent("a.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tmp.url.appendingPathComponent("missing.pdf"))
        let target = try #require(Planner.freeName("a.pdf", in: tmp.url, claimed: [], itemExists: Planner.entryExists))
        #expect(target.lastPathComponent == "a 2.pdf")
    }
}

@Suite("DryRun: scanning a real folder")
struct DryRunTests {
    @Test("Scans the folder's top level and plans without changing anything")
    func endToEnd() throws {
        let tmp = try TempDir()
        let fileManager = FileManager.default
        try Data("x".utf8).write(to: tmp.url.appendingPathComponent("invoice.pdf"))
        try Data("x".utf8).write(to: tmp.url.appendingPathComponent("notes.txt"))
        try Data("x".utf8).write(to: tmp.url.appendingPathComponent("file.crdownload"))
        try fileManager.createDirectory(at: tmp.url.appendingPathComponent("Sub"), withIntermediateDirectories: false)
        try Data("x".utf8).write(to: tmp.url.appendingPathComponent("Sub/deep.pdf"))
        try fileManager.createSymbolicLink(at: tmp.url.appendingPathComponent("link.pdf"),
                                           withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))

        let rules = [Rule(name: "PDFs", conditions: [.extensionIs(anyOf: ["pdf", "crdownload"])],
                          action: .moveToSubfolder(template: "Documents"))]
        let before = try fileManager.contentsOfDirectory(atPath: tmp.url.path).sorted()
        let plan = try DryRun.plan(root: tmp.url, rules: rules, now: fixedNow, calendar: utcCalendar)
        let after = try fileManager.contentsOfDirectory(atPath: tmp.url.path).sorted()

        #expect(before == after)   // nothing touched
        #expect(plan.steps.map { $0.source.lastPathComponent } == ["invoice.pdf"])
        let reasons = Dictionary(uniqueKeysWithValues: plan.skipped.map { ($0.url.lastPathComponent, $0.reason) })
        #expect(reasons["file.crdownload"] == .busy)
        #expect(reasons["link.pdf"] == .symbolicLink)
        #expect(reasons["notes.txt"] == .noMatchingRule)
        #expect(reasons["deep.pdf"] == nil)    // top level only, for now
    }

    @Test("A file that can't be read is skipped, and the rest are still planned")
    func unreadableFileIsSkipped() throws {
        let tmp = try TempDir()
        for name in ["a.pdf", "gone.pdf", "b.pdf"] {
            try Data("x".utf8).write(to: tmp.url.appendingPathComponent(name))
        }
        let rules = [Rule(name: "PDFs", conditions: [.extensionIs(anyOf: ["pdf"])],
                          action: .moveToSubfolder(template: "Documents"))]
        // As if gone.pdf were removed between listing the folder and reading it.
        let plan = try DryRun.plan(root: tmp.url, rules: rules, now: fixedNow, calendar: utcCalendar) { url in
            if url.lastPathComponent == "gone.pdf" { throw CocoaError(.fileReadNoSuchFile) }
            return try FileInfo.read(url)
        }
        #expect(plan.steps.map { $0.source.lastPathComponent } == ["a.pdf", "b.pdf"])
        guard case .unreadable = try #require(plan.skipped.first { $0.url.lastPathComponent == "gone.pdf" }).reason else {
            Issue.record("gone.pdf should be skipped as unreadable")
            return
        }
    }

    @Test("A file removed after listing is skipped, not an error")
    func vanishedFileIsSkipped() throws {
        let tmp = try TempDir()
        try Data("x".utf8).write(to: tmp.url.appendingPathComponent("a.pdf"))
        let plan = try DryRun.plan(root: tmp.url, rules: [], now: fixedNow, calendar: utcCalendar) { url in
            try FileManager.default.removeItem(at: url)
            return try FileInfo.read(url)
        }
        #expect(plan.steps.isEmpty)
        #expect(plan.skipped.count == 1)
        #expect(plan.skipped.first?.reason.explanation.hasPrefix("couldn't read it") == true)
    }

    @Test("A missing folder is an error, not an empty plan")
    func missingRoot() {
        let missing = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        #expect(throws: PathConfinementError.rootUnavailable) { try DryRun.plan(root: missing, rules: []) }
    }

    @Test("Move-to-folder targeting the watched folder through a symlink is treated as already in place")
    func moveToSymlinkedSameFolderAlreadyInPlace() throws {
        let tmp = try TempDir()
        let real = tmp.url.appendingPathComponent("Real", isDirectory: true)
        let alias = tmp.url.appendingPathComponent("Alias")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        try Data("x".utf8).write(to: real.appendingPathComponent("a.pdf"))

        let rule = Rule(name: "Self", conditions: [.extensionIs(anyOf: ["pdf"])],
                        action: .moveToFolder(path: alias.path, subfolderTemplate: nil))
        let plan = try DryRun.plan(root: real, rules: [rule], now: fixedNow, calendar: utcCalendar)
        #expect(plan.steps.isEmpty)
        #expect(plan.skipped.map(\.reason) == [.alreadyInPlace])
    }

    @Test("Dry Run rejects move destinations that are packages, symlinks, or missing folders")
    func rejectsUnsafeDiskDestinations() throws {
        let tmp = try TempDir()
        let inbox = tmp.url.appendingPathComponent("Inbox", isDirectory: true)
        let bundle = tmp.url.appendingPathComponent("Tool.app", isDirectory: true)
        let outside = tmp.url.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: inbox.appendingPathComponent("Linked"), withDestinationURL: outside)
        try Data("x".utf8).write(to: inbox.appendingPathComponent("a.pdf"))
        try Data("x".utf8).write(to: inbox.appendingPathComponent("b.txt"))
        try Data("x".utf8).write(to: inbox.appendingPathComponent("c.zip"))

        let rules = [
            Rule(name: "Into bundle", conditions: [.extensionIs(anyOf: ["pdf"])],
                 action: .moveToFolder(path: bundle.path, subfolderTemplate: nil)),
            Rule(name: "Into symlink", conditions: [.extensionIs(anyOf: ["txt"])],
                 action: .moveToSubfolder(template: "Linked")),
            Rule(name: "Missing base", conditions: [.extensionIs(anyOf: ["zip"])],
                 action: .moveToFolder(path: tmp.url.appendingPathComponent("NoSuchDir").path, subfolderTemplate: nil)),
        ]
        let plan = try DryRun.plan(root: inbox, rules: rules, now: fixedNow, calendar: utcCalendar)
        #expect(plan.steps.isEmpty)
        let byName = Dictionary(uniqueKeysWithValues: plan.skipped.map { ($0.url.lastPathComponent, $0.reason) })
        for name in ["a.pdf", "b.txt", "c.zip"] {
            guard case .invalidDestination = byName[name] else {
                Issue.record("expected invalidDestination for \(name), got \(String(describing: byName[name]))")
                continue
            }
        }
    }
}
