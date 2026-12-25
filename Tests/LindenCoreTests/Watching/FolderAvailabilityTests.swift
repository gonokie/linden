// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

/// Same folder however its path is written (/var vs /private/var).
func samePlace(_ first: URL?, _ second: URL) -> Bool {
    first.map { FolderAutomation.canonicalPath($0) == FolderAutomation.canonicalPath(second) } ?? false
}

@Suite("Folder availability: a watched folder that's gone is noticed, not silently ignored")
struct FolderAvailabilityTests {
    let tmp: TempDir
    init() throws { tmp = try TempDir() }

    func makeFolder(_ name: String) throws -> URL {
        let url = tmp.url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("A folder that exists is available")
    func available() throws {
        let folder = try makeFolder("Inbox")
        #expect(FolderAvailability.check(folder, bookmark: FolderAvailability.bookmark(for: folder)) == .available)
    }

    @Test("A deleted folder, or a file where the folder was, is missing")
    func missing() throws {
        let folder = try makeFolder("Inbox")
        let bookmark = FolderAvailability.bookmark(for: folder)
        try FileManager.default.removeItem(at: folder)
        #expect(FolderAvailability.check(folder, bookmark: bookmark) == .missing)
        try Data().write(to: folder)
        #expect(FolderAvailability.check(folder, bookmark: nil) == .missing)
    }

    @Test("A folder on a drive that isn't connected says so")
    func driveNotConnected() {
        let name = "Linden test drive \(UUID().uuidString)"
        let folder = URL(fileURLWithPath: "/Volumes/\(name)/Inbox", isDirectory: true)
        #expect(FolderAvailability.check(folder, bookmark: nil) == .driveNotConnected(name))
    }

    @Test("A renamed folder is found again through its bookmark")
    func renamed() throws {
        let folder = try makeFolder("Inbox")
        let bookmark = FolderAvailability.bookmark(for: folder)
        let renamed = tmp.url.appendingPathComponent("Inbox 2026", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: renamed)

        guard case .moved(let found) = FolderAvailability.check(folder, bookmark: bookmark) else {
            Issue.record("expected the folder to be found at its new name")
            return
        }
        #expect(samePlace(found, renamed))
    }

    @Test("A folder moved to the Trash counts as missing, not moved")
    func trashedIsMissing() throws {
        let folder = try makeFolder("Inbox")
        let bookmark = FolderAvailability.bookmark(for: folder)
        let trash = try makeFolder(".Trash")
        try FileManager.default.moveItem(at: folder, to: trash.appendingPathComponent("Inbox", isDirectory: true))
        #expect(FolderAvailability.check(folder, bookmark: bookmark) == .missing)
    }

    @Test("Each state reads as a short phrase for the sidebar")
    func descriptions() {
        #expect(FolderAvailability.available.problem == nil)
        #expect(FolderAvailability.missing.problem == "Not found")
        #expect(FolderAvailability.driveNotConnected("Backup").problem == "Drive \"Backup\" not connected")
        let moved = FolderAvailability.moved(URL(fileURLWithPath: "/Users/me/Inbox 2026", isDirectory: true))
        #expect(moved.problem == "Moved to Inbox 2026")
    }
}

@MainActor
@Suite("LindenModel: noticing and fixing missing watched folders")
struct LindenModelAvailabilityTests {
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

    func saved() throws -> [WatchedFolder] { try ConfigStore(url: configURL).loadConfig().folders }

    @Test("Adding a folder keeps a bookmark to it, saved with the folder")
    func bookmarkSaved() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        #expect(model.folders.first?.bookmark != nil)
        #expect(try saved().first?.bookmark == model.folders.first?.bookmark)
    }

    @Test("A folder deleted since launch is marked missing, and available again once it's back")
    func missingAndBack() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        let id = try #require(model.folders.first?.id)
        #expect(model.availability(of: id) == .available)

        try FileManager.default.removeItem(at: fixture.root)
        model.checkFolders()
        #expect(model.availability(of: id) == .missing)

        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        model.checkFolders()
        #expect(model.availability(of: id) == .available)
    }

    @Test("A watched folder deleted while Linden runs is noticed when FSEvents reports the change")
    func deletedWhileRunning() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        try FileManager.default.removeItem(at: fixture.root)
        model.folderChanged(fixture.root)
        #expect(model.availability(of: try #require(model.folders.first?.id)) == .missing)
    }

    @Test("A folder missing at launch is marked right away")
    func missingAtLaunch() throws {
        makeModel().addFolder(fixture.root)
        try FileManager.default.removeItem(at: fixture.root)
        let model = makeModel()
        #expect(model.availability(of: try #require(model.folders.first?.id)) == .missing)
    }

    @Test("A renamed folder can be pointed at its new place, keeping its rules")
    func relocate() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        let id = try #require(model.folders.first?.id)
        let rule = Rule(name: "PDFs", conditions: [.extensionIs(anyOf: ["pdf"])], action: .trash)
        model.saveRule(rule, in: id)
        let renamed = fixture.root.deletingLastPathComponent().appendingPathComponent("Renamed", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.root, to: renamed)
        model.checkFolders()
        guard case .moved(let found) = model.availability(of: id) else {
            Issue.record("expected the renamed folder to be found")
            return
        }

        #expect(model.relocateFolder(id, to: found))
        #expect(model.availability(of: id) == .available)
        let folder = try #require(try saved().first)
        #expect(folder.id == id)
        #expect(samePlace(folder.url, renamed))
        #expect(folder.rules == [rule])
    }

    @Test("Locating a folder refuses a file, or a folder that's already watched")
    func relocateRefuses() throws {
        let model = makeModel()
        model.addFolder(fixture.root)
        model.addFolder(fixture.outside)
        let id = try #require(model.folders.first?.id)

        #expect(!model.relocateFolder(id, to: try fixture.write("file.txt", in: fixture.outside)))
        #expect(!model.relocateFolder(id, to: fixture.outside))
        #expect(model.lastError != nil)
        #expect(samePlace(model.folders.first?.url, fixture.root))
    }
}
