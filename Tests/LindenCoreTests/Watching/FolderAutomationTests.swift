// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("SettleTracker: act only on files that have stopped changing")
struct SettleTrackerTests {
    let path = "/w/a.pdf"
    let first = FileSnapshot(device: 1, inode: 7, size: 10, modifiedNanoseconds: 100)
    let grown = FileSnapshot(device: 1, inode: 7, size: 20, modifiedNanoseconds: 200)
    let start = fixedNow

    /// `#expect` can't call mutating methods, so record the answer first.
    func check(_ tracker: inout SettleTracker, path: String, snapshot: FileSnapshot, now: Date) -> Bool {
        tracker.isSettled(path: path, snapshot: snapshot, now: now)
    }

    @Test("A file seen for the first time is not settled yet")
    func firstSighting() {
        var tracker = SettleTracker(delay: 2)
        #expect(check(&tracker, path: path, snapshot: first, now: start) == false)
    }

    @Test("Unchanged for the whole delay means settled")
    func settles() {
        var tracker = SettleTracker(delay: 2)
        _ = tracker.isSettled(path: path, snapshot: first, now: start)
        #expect(check(&tracker, path: path, snapshot: first, now: start.addingTimeInterval(1.9)) == false)
        #expect(check(&tracker, path: path, snapshot: first, now: start.addingTimeInterval(2)) == true)
    }

    @Test("Any change restarts the wait")
    func changeRestarts() {
        var tracker = SettleTracker(delay: 2)
        _ = tracker.isSettled(path: path, snapshot: first, now: start)
        #expect(check(&tracker, path: path, snapshot: grown, now: start.addingTimeInterval(3)) == false)
        #expect(check(&tracker, path: path, snapshot: grown, now: start.addingTimeInterval(4)) == false)
        #expect(check(&tracker, path: path, snapshot: grown, now: start.addingTimeInterval(5)) == true)
    }

    @Test("Forgetting paths that are gone keeps memory bounded")
    func prune() {
        var tracker = SettleTracker(delay: 2)
        _ = tracker.isSettled(path: path, snapshot: first, now: start)
        _ = tracker.isSettled(path: "/w/b.pdf", snapshot: first, now: start)
        tracker.forget(allExcept: ["/w/b.pdf"])
        #expect(tracker.trackedCount == 1)
    }
}

@Suite("FolderAutomation: deciding when to run rules on a watched folder")
struct FolderAutomationTests {
    /// Rules that can match just because time passed: nothing has to change
    /// in the folder for them to start matching.
    let oldFiles = [Rule(name: "Old PDFs", conditions: [.modifiedBefore(daysAgo: 30)],
                         action: .moveToSubfolder(template: "Old"))]

    func makeAutomation(_ fixture: ExecutionFixture, enabled: Bool = true) -> FolderAutomation {
        let automation = FolderAutomation(runner: fixture.runner, settleDelay: 2)
        automation.setFolders([WatchedFolder(url: fixture.root, rules: fixture.rules, isEnabled: enabled)])
        return automation
    }

    func makeAutomation(_ fixture: ExecutionFixture, rules: [Rule],
                        periodicInterval: TimeInterval? = nil) -> FolderAutomation {
        let automation = FolderAutomation(runner: fixture.runner, settleDelay: 2,
                                          periodicInterval: periodicInterval ?? 3_600)
        automation.setFolders([WatchedFolder(url: fixture.root, rules: rules)])
        return automation
    }

    /// Writes a file and backdates it, so an age rule matches without waiting.
    func writeOld(_ fixture: ExecutionFixture, _ name: String, daysAgo days: Double) throws -> URL {
        let file = try fixture.write(name)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedNow.addingTimeInterval(-days * 86_400)], ofItemAtPath: file.path)
        return file
    }

    @Test("Nothing happens until a change is reported")
    func idleUntilChanged() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf")
        let automation = makeAutomation(fixture)
        #expect(automation.process(now: fixedNow.addingTimeInterval(60)).isEmpty)
        #expect(fixture.exists(fixture.root.appendingPathComponent("a.pdf")))
    }

    @Test("A new file is organized once it has settled, and the folder goes quiet")
    func organizesAfterSettling() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf")
        let automation = makeAutomation(fixture)
        automation.markChanged(fixture.root)

        #expect(automation.process(now: fixedNow).isEmpty)          // first sighting
        #expect(automation.hasPendingWork)
        let reports = automation.process(now: fixedNow.addingTimeInterval(2))
        #expect(reports.flatMap(\.applied).count == 1)
        #expect(!fixture.exists(fixture.root.appendingPathComponent("a.pdf")))
        #expect(!automation.hasPendingWork)
    }

    @Test("A file still growing is left alone until it stops")
    func waitsForGrowingFile() throws {
        let fixture = try ExecutionFixture()
        let file = try fixture.write("a.pdf", "part")
        let automation = makeAutomation(fixture)
        automation.markChanged(fixture.root)

        _ = automation.process(now: fixedNow)
        try Data("part plus more".utf8).write(to: file)
        #expect(automation.process(now: fixedNow.addingTimeInterval(2)).flatMap(\.applied).isEmpty)
        #expect(fixture.exists(file))
        #expect(automation.process(now: fixedNow.addingTimeInterval(4)).flatMap(\.applied).count == 1)
    }

    @Test("Files no rule matches don't keep the folder busy")
    func unmatchedFilesDontLinger() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("notes.txt")
        let automation = makeAutomation(fixture)
        automation.markChanged(fixture.root)
        #expect(automation.process(now: fixedNow).isEmpty)
        #expect(!automation.hasPendingWork)
    }

    @Test("Disabled folders and unknown folders are ignored")
    func ignoresDisabledAndUnknown() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf")
        let automation = makeAutomation(fixture, enabled: false)
        automation.markChanged(fixture.root)
        automation.markChanged(fixture.outside)
        _ = automation.process(now: fixedNow)
        #expect(automation.process(now: fixedNow.addingTimeInterval(5)).isEmpty)
        #expect(!automation.hasPendingWork)
        #expect(fixture.exists(fixture.root.appendingPathComponent("a.pdf")))
    }

    @Test("A change deep inside a watched folder counts as a change to that folder")
    func nestedChange() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("a.pdf")
        let automation = makeAutomation(fixture)
        automation.markChanged(fixture.root.appendingPathComponent("Docs/2026/x.pdf"))
        #expect(automation.hasPendingWork)
    }

    @Test("A file that only became old enough is organized at the next periodic check")
    func periodicCheckActsOnAge() throws {
        let fixture = try ExecutionFixture()
        let file = try writeOld(fixture, "old.pdf", daysAgo: 40)
        let automation = makeAutomation(fixture, rules: oldFiles)
        #expect(automation.process(now: fixedNow).isEmpty)          // quiet folder: nothing to do

        #expect(automation.markPeriodicCheck(now: fixedNow))
        #expect(automation.process(now: fixedNow).isEmpty)          // first sighting: let it settle
        let reports = automation.process(now: fixedNow.addingTimeInterval(2))
        #expect(reports.flatMap(\.applied).count == 1)
        #expect(!fixture.exists(file))
    }

    @Test("Folders whose rules can't match on time are not re-checked")
    func periodicSkipsUntimedFolders() throws {
        let fixture = try ExecutionFixture()
        try fixture.write("notes.txt")
        let automation = makeAutomation(fixture, rules: fixture.rules)
        #expect(!automation.markPeriodicCheck(now: fixedNow))
        #expect(!automation.hasPendingWork)
    }

    @Test("The periodic check waits a full interval, so a long gap like a sleep checks at once")
    func periodicInterval() throws {
        let fixture = try ExecutionFixture()
        _ = try writeOld(fixture, "old.pdf", daysAgo: 40)
        let automation = makeAutomation(fixture, rules: oldFiles)

        #expect(automation.markPeriodicCheck(now: fixedNow))
        _ = automation.process(now: fixedNow)
        #expect(!automation.markPeriodicCheck(now: fixedNow.addingTimeInterval(60)))
        #expect(automation.markPeriodicCheck(now: fixedNow.addingTimeInterval(8 * 3_600)))
    }
}

@Suite("AutomationService: real folder watching with FSEvents", .serialized)
struct AutomationServiceTests {
    @Test("A file dropped into a watched folder gets organized", .timeLimit(.minutes(1)))
    func endToEnd() async throws {
        let fixture = try ExecutionFixture()
        let service = AutomationService(runner: fixture.runner, settleDelay: 0.3)
        service.setFolders([WatchedFolder(url: fixture.root, rules: fixture.rules, isEnabled: true)])
        service.start()
        defer { service.stop() }

        try #require(service.watcherStarts == 1)   // waits until the stream is running
        try fixture.write("dropped.pdf", "hello")

        let moved = fixture.root.appendingPathComponent("Docs")
        for _ in 0..<150 where !FileManager.default.fileExists(atPath: moved.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!fixture.exists(fixture.root.appendingPathComponent("dropped.pdf")))
        #expect(try fixture.store.entries(limit: 5).count == 1)
    }

    @Test("Files already in the folder are organized when watching starts", .timeLimit(.minutes(1)))
    func catchesUpAtStart() async throws {
        let fixture = try ExecutionFixture()
        try fixture.write("waiting.pdf", "arrived while Linden wasn't watching")
        try await Task.sleep(for: .seconds(1.5))   // long before watching starts, so FSEvents won't report it
        let service = AutomationService(runner: fixture.runner, settleDelay: 0.3)
        service.setFolders([WatchedFolder(url: fixture.root, rules: fixture.rules, isEnabled: true)])
        service.start()
        defer { service.stop() }

        // No file event at all: only the catch-up at start can move it.
        let moved = fixture.root.appendingPathComponent("Docs")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: moved.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!fixture.exists(fixture.root.appendingPathComponent("waiting.pdf")))
    }

    @Test("A folder turned on while watching is caught up too", .timeLimit(.minutes(1)))
    func catchesUpWhenEnabled() async throws {
        let fixture = try ExecutionFixture()
        try fixture.write("waiting.pdf", "arrived while the folder was off")
        let service = AutomationService(runner: fixture.runner, settleDelay: 0.3)
        service.setFolders([WatchedFolder(url: fixture.root, rules: fixture.rules, isEnabled: false)])
        service.start()
        defer { service.stop() }
        try await Task.sleep(for: .milliseconds(800))
        #expect(fixture.exists(fixture.root.appendingPathComponent("waiting.pdf")))   // off: left alone

        service.setFolders([WatchedFolder(url: fixture.root, rules: fixture.rules, isEnabled: true)])
        let moved = fixture.root.appendingPathComponent("Docs")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: moved.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!fixture.exists(fixture.root.appendingPathComponent("waiting.pdf")))
    }

    @Test("Editing rules doesn't restart FSEvents; changing which folders are watched does")
    func restartsOnlyWhenFoldersChange() throws {
        let fixture = try ExecutionFixture()
        let service = AutomationService(runner: fixture.runner, settleDelay: 0.3)
        let folder = WatchedFolder(url: fixture.root, rules: fixture.rules, isEnabled: true)
        service.setFolders([folder])
        service.start()
        defer { service.stop() }
        #expect(service.watcherStarts == 1)

        var edited = folder
        edited.rules.removeLast()
        service.setFolders([edited])
        #expect(service.watcherStarts == 1)

        service.setFolders([edited, WatchedFolder(url: fixture.outside, rules: [], isEnabled: true)])
        #expect(service.watcherStarts == 2)
        service.setFolders([edited])
        #expect(service.watcherStarts == 3)
    }

    @Test("A folder that was missing is watched once it's back, even though the list didn't change")
    func rewatchesFolderThatCameBack() throws {
        let fixture = try ExecutionFixture()
        let service = AutomationService(runner: fixture.runner, settleDelay: 0.3)
        let folders = [WatchedFolder(url: fixture.root, rules: fixture.rules, isEnabled: true),
                       WatchedFolder(url: fixture.outside, rules: [], isEnabled: true)]
        try FileManager.default.removeItem(at: fixture.root)
        service.setFolders(folders)
        service.start()
        defer { service.stop() }
        #expect(service.watcherStarts == 1)

        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        service.setFolders(folders)
        #expect(service.watcherStarts == 2)
    }

    @Test("Stopping while a check is pending doesn't stop later automatic runs", .timeLimit(.minutes(1)))
    func restartWhilePending() async throws {
        let fixture = try ExecutionFixture()
        let service = AutomationService(runner: fixture.runner, settleDelay: 0.6)   // a check every 0.3 s
        service.setFolders([WatchedFolder(url: fixture.root, rules: fixture.rules, isEnabled: true)])
        service.start()
        defer { service.stop() }
        try #require(service.watcherStarts == 1)   // waits until the stream is running

        try fixture.write("note.txt", "no rule matches this")   // schedules a check…
        try await Task.sleep(for: .milliseconds(250))
        service.stop()                                         // …that fires while stopped
        try await Task.sleep(for: .milliseconds(600))
        service.start()
        try await Task.sleep(for: .milliseconds(500))

        try fixture.write("dropped.pdf", "hello")
        let moved = fixture.root.appendingPathComponent("Docs")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: moved.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!fixture.exists(fixture.root.appendingPathComponent("dropped.pdf")))
    }
}
