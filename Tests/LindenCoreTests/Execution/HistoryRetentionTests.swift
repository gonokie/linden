// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("History retention: old history is forgotten after a set time")
struct HistoryRetentionTests {
    @Test("History is kept 90 days unless chosen otherwise, and Forever never prunes")
    func cutoffs() {
        #expect(HistoryRetention.standard == .days(90))
        #expect(HistoryRetention.days(30).cutoff(now: fixedNow) == daysAgo(30))
        #expect(HistoryRetention.forever.cutoff(now: fixedNow) == nil)
        #expect(HistoryRetention.choices.contains(.standard))
        #expect(HistoryRetention.choices.contains(.forever))
        #expect(HistoryRetention.choices.map(\.displayName) == ["30 days", "90 days", "1 year", "Forever"])
    }

    @Test("Pruning removes entries older than the cutoff, applied or undone, and keeps the rest")
    func prune() throws {
        let store = try HistoryStore.inMemory()
        let old = sampleEntry(date: daysAgo(100))
        let oldUndone = sampleEntry(date: daysAgo(95))
        let recent = sampleEntry(date: daysAgo(10))
        for entry in [old, oldUndone, recent] { try store.record(entry) }
        try store.markUndone(id: oldUndone.id)

        #expect(try store.deleteEntries(before: daysAgo(90)) == 2)
        #expect(try store.entries(limit: 10).map(\.id) == [recent.id])
    }

    @Test("Clearing removes every entry")
    func clear() throws {
        let store = try HistoryStore.inMemory()
        for days in [1.0, 200] { try store.record(sampleEntry(date: daysAgo(days))) }
        try store.deleteAll()
        #expect(try store.entries(limit: 10).isEmpty)
    }

    @Test("Removed entries are overwritten on disk, not left in free space")
    func secureDelete() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("history.sqlite")
        let store = try HistoryStore(url: url)
        let name = "very-private-file-name-\(UUID().uuidString)"
        try store.record(sampleEntry(original: "/w/\(name).pdf", date: daysAgo(200)))
        try store.record(sampleEntry(original: "/w/kept.pdf", date: daysAgo(1)))
        func onDisk() throws -> Bool {
            try ["", "-wal"].contains { suffix in
                let file = URL(fileURLWithPath: url.path + suffix)
                guard FileManager.default.fileExists(atPath: file.path) else { return false }
                return try Data(contentsOf: file).range(of: Data(name.utf8)) != nil
            }
        }
        #expect(try onDisk())

        #expect(try store.deleteEntries(before: daysAgo(90)) == 1)
        #expect(try !onDisk())
    }

    @Test("The retention choice is saved in the config file, and older files default to 90 days")
    func savedInConfig() throws {
        let tmp = try TempDir()
        let store = ConfigStore(url: tmp.url.appendingPathComponent("config.json"))
        #expect(try store.loadConfig().historyRetention == .standard)
        for retention in HistoryRetention.choices {
            try store.save(AppConfig(historyRetention: retention))
            #expect(try store.loadConfig().historyRetention == retention)
        }
    }
}

@MainActor
@Suite("LindenModel: pruning and clearing history")
struct LindenModelHistoryTests {
    let fixture: ExecutionFixture
    let configURL: URL

    init() throws {
        fixture = try ExecutionFixture()
        configURL = fixture.tmp.url.appendingPathComponent("config.json")
    }

    func makeModel(pruneInterval: Duration = .seconds(86_400)) -> LindenModel {
        LindenModel(config: ConfigStore(url: configURL), history: fixture.store,
                    service: AutomationService(runner: fixture.runner), pruneInterval: pruneInterval)
    }

    func entry(daysOld: Double) -> HistoryEntry {
        sampleEntry(date: Date().addingTimeInterval(-daysOld * 86_400))
    }

    @Test("Old history is pruned when Linden starts")
    func prunesAtLaunch() throws {
        let old = entry(daysOld: 120)
        let recent = entry(daysOld: 5)
        for item in [old, recent] { try fixture.store.record(item) }

        let model = makeModel()
        #expect(model.activity.map(\.id) == [recent.id])
        #expect(try fixture.store.entry(id: old.id) == nil)
    }

    @Test("Choosing a shorter time prunes right away and is saved; Forever keeps everything")
    func changeRetention() throws {
        let model = makeModel()
        model.setHistoryRetention(.forever)
        let ancient = entry(daysOld: 3_000)
        let monthOld = entry(daysOld: 40)
        for item in [ancient, monthOld] { try fixture.store.record(item) }
        model.pruneHistory()
        #expect(Set(model.activity.map(\.id)) == [ancient.id, monthOld.id])

        model.setHistoryRetention(.days(30))
        #expect(model.historyRetention == .days(30))
        #expect(model.activity.isEmpty)
        #expect(try ConfigStore(url: configURL).loadConfig().historyRetention == .days(30))
    }

    @Test("Changing retention keeps folders and model choice")
    func retentionKeepsOtherSettings() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        model.setHistoryRetention(.days(365))
        model.addFolder(fixture.outside)
        let saved = try ConfigStore(url: configURL).loadConfig()
        #expect(saved.folders.count == 2)
        #expect(saved.historyRetention == .days(365))
    }

    @Test("History keeps being pruned while Linden runs")
    func prunesPeriodically() async throws {
        let model = makeModel(pruneInterval: .milliseconds(20))
        let old = entry(daysOld: 120)
        try fixture.store.record(old)
        model.refreshActivity()
        #expect(model.activity.count == 1)

        let deadline = ContinuousClock.now + .seconds(5)
        while try fixture.store.entry(id: old.id) != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try fixture.store.entry(id: old.id) == nil)
        #expect(model.activity.isEmpty)
    }

    @Test("Clear History forgets every change but leaves the files where they are")
    func clearHistory() throws {
        let model = makeModel()
        let file = try fixture.write("a.pdf")
        model.addFolder(fixture.root)
        let report = fixture.runner.execute(try fixture.plan())
        let moved = try #require(report.applied.first)
        model.refreshActivity()
        #expect(model.activity.count == 1)

        model.clearHistory()
        #expect(model.activity.isEmpty)
        #expect(try fixture.store.entries(limit: 10).isEmpty)
        #expect(!fixture.exists(file))
        #expect(fixture.exists(URL(fileURLWithPath: moved.resultPath)))
    }
}
