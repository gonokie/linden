// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@MainActor
@Suite("LindenModel: what the app window does")
struct LindenModelTests {
    let fixture: ExecutionFixture
    let configURL: URL

    init() throws {
        fixture = try ExecutionFixture()
        configURL = fixture.tmp.url.appendingPathComponent("config.json")
    }

    func makeModel() -> LindenModel {
        LindenModel(config: ConfigStore(url: configURL), history: fixture.store,
                    service: AutomationService(runner: fixture.runner))
    }

    func reloadedFolders() throws -> [WatchedFolder] { try ConfigStore(url: configURL).loadConfig().folders }

    @Test("Adding a folder saves it; adding it twice or adding a file is refused")
    func addFolder() throws {
        let model = makeModel()
        #expect(model.addFolder(fixture.root))
        #expect(!model.addFolder(fixture.root))
        #expect(!model.addFolder(try fixture.write("file.txt", in: fixture.outside)))
        #expect(model.folders.count == 1)
        #expect(try reloadedFolders().map(\.url.path) == [fixture.root.path])
        #expect(model.lastError != nil)
    }

    @Test("Dropping several items adds each new folder once and explains everything it skipped")
    func addDroppedFolders() throws {
        let model = makeModel()
        let second = fixture.outside.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let file = try fixture.write("notes.txt", in: fixture.outside)

        let added = model.addFolders([fixture.root, file, second, fixture.root])
        #expect(added == model.folders.map(\.id))
        #expect(model.folders.map(\.url.lastPathComponent) == [fixture.root.lastPathComponent, "Second"])
        #expect(model.lastError?.contains("notes.txt is not a folder.") == true)
        #expect(model.lastError?.contains("already watching") == true)
    }

    @Test("A folder counts as watched however its path is written")
    func watchedFolderMatching() throws {
        let model = makeModel()
        #expect(!model.isWatching(folderAt: fixture.root))
        model.addFolder(fixture.root)
        #expect(model.isWatching(folderAt: fixture.root))
        #expect(model.isWatching(folderAt: fixture.root.appendingPathComponent("../\(fixture.root.lastPathComponent)")))
        #expect(!model.isWatching(folderAt: fixture.outside))
    }

    @Test("A file to look at is found if it's still there, and explained if it isn't")
    func locateFile() throws {
        let model = makeModel()
        let file = try fixture.write("ticket.pdf")
        #expect(model.locate(file) == file)
        #expect(model.lastError == nil)

        try FileManager.default.removeItem(at: file)
        #expect(model.locate(file) == nil)
        #expect(model.lastError == "ticket.pdf is no longer where Linden found it. It may have been moved or deleted.")
    }

    @Test("Saved folders are loaded on start")
    func loadsSaved() throws {
        try ConfigStore(url: configURL).save(AppConfig(folders: [WatchedFolder(url: fixture.root, rules: fixture.rules)]))
        #expect(makeModel().folders.first?.rules == fixture.rules)
    }

    @Test("A damaged config is reported and never overwritten")
    func damagedConfigIsProtected() throws {
        try Data("{ broken".utf8).write(to: configURL)
        let model = makeModel()
        #expect(model.configError != nil)
        #expect(!model.addFolder(fixture.root))
        #expect(try String(contentsOf: configURL, encoding: .utf8) == "{ broken")
    }

    @Test("Rules can be added, edited, reordered, and deleted, and every change is saved")
    func editRules() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        let folderID = try #require(model.folders.first?.id)
        let first = fixture.rules[0]
        let second = fixture.rules[1]

        model.saveRule(first, in: folderID)
        model.saveRule(second, in: folderID)
        #expect(try reloadedFolders()[0].rules.map(\.id) == [first.id, second.id])

        var renamed = first
        renamed.name = "Renamed"
        model.saveRule(renamed, in: folderID)
        #expect(try reloadedFolders()[0].rules.map(\.name) == ["Renamed", second.name])

        model.moveRule(in: folderID, from: 1, to: 0)
        #expect(try reloadedFolders()[0].rules.map(\.id) == [second.id, first.id])

        model.deleteRule(second.id, in: folderID)
        #expect(try reloadedFolders()[0].rules.map(\.id) == [first.id])
    }

    @Test("A rule can be switched off and on from the list, and the change is saved")
    func toggleRule() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        let folderID = try #require(model.folders.first?.id)
        let rule = fixture.rules[0]
        model.saveRule(rule, in: folderID)

        model.setRuleEnabled(false, rule.id, in: folderID)
        #expect(try reloadedFolders()[0].rules.first?.isEnabled == false)
        #expect(try reloadedFolders()[0].rules.first?.name == rule.name)
        model.setRuleEnabled(true, rule.id, in: folderID)
        #expect(try reloadedFolders()[0].rules.first?.isEnabled == true)
    }

    @Test("Dropping a rule onto another puts it in that rule's place, up or down")
    func dragRule() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        let folderID = try #require(model.folders.first?.id)
        let rules = ["A", "B", "C"].map { Rule(name: $0, conditions: [.nameContains(text: $0)], action: .trash) }
        rules.forEach { model.saveRule($0, in: folderID) }
        func names() throws -> [String] { try reloadedFolders()[0].rules.map(\.name) }

        model.moveRule(rules[0].id, onto: rules[2].id, in: folderID)
        #expect(try names() == ["B", "C", "A"])
        model.moveRule(rules[0].id, onto: rules[1].id, in: folderID)
        #expect(try names() == ["A", "B", "C"])
        model.moveRule(rules[1].id, onto: rules[1].id, in: folderID)
        model.moveRule(UUID(), onto: rules[0].id, in: folderID)
        #expect(try names() == ["A", "B", "C"])
    }

    @Test("Folders can be paused and removed")
    func pauseAndRemove() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        let folderID = try #require(model.folders.first?.id)
        model.setEnabled(false, for: folderID)
        #expect(try reloadedFolders()[0].isEnabled == false)
        model.removeFolder(folderID)
        #expect(try reloadedFolders().isEmpty)
    }

    @Test("Preview shows the plan without changing anything")
    func preview() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        let folderID = try #require(model.folders.first?.id)
        fixture.rules.forEach { model.saveRule($0, in: folderID) }
        try fixture.write("a.pdf")

        let plan = try model.preview(folderID)
        #expect(plan.steps.count == 1)
        #expect(fixture.exists(fixture.root.appendingPathComponent("a.pdf")))
    }

    @Test("Executing a previewed plan moves only confirmed files and updates Activity; Undo reverses it")
    func executeAndUndo() async throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        let folderID = try #require(model.folders.first?.id)
        fixture.rules.forEach { model.saveRule($0, in: folderID) }
        let file = try fixture.write("a.pdf")

        let plan = try model.preview(folderID)
        // A file arriving after Preview must not be moved when the confirmed plan runs.
        let newcomer = try fixture.write("late.pdf")

        let report = await model.execute(plan)
        #expect(report.applied.count == 1)
        #expect(!fixture.exists(file))
        #expect(fixture.exists(newcomer))
        let entry = try #require(model.activity.first)
        #expect(entry.status == .applied)

        #expect(await model.undo(entry.id) == nil)
        #expect(fixture.exists(file))
        #expect(model.activity.first?.status == .undone)

        #expect(await model.undo(entry.id) == .notApplied)
    }

    @Test("Clicking Undo again while it's still running is ignored, not reported as an error")
    func doubleClickUndo() async throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        let folderID = try #require(model.folders.first?.id)
        fixture.rules.forEach { model.saveRule($0, in: folderID) }
        let file = try fixture.write("a.pdf")
        _ = await model.execute(try model.preview(folderID))
        let entry = try #require(model.activity.first)

        // The main actor runs these in order: the second click comes while
        // the first waits for the file to move.
        let first = Task { await model.undo(entry.id) }
        let second = Task { (model.isInProgress(entry.id), await model.undo(entry.id)) }
        let (wasRunning, secondResult) = await second.value
        #expect(wasRunning)
        #expect(secondResult == nil)
        #expect(await first.value == nil)
        #expect(!model.isInProgress(entry.id))
        #expect(fixture.exists(file))
        #expect(model.activity.first?.status == .undone)
    }
}
