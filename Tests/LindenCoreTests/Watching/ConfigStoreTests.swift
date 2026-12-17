// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("ConfigStore: watched folders and rules, saved as readable JSON")
struct ConfigStoreTests {
    let folder = WatchedFolder(
        url: URL(fileURLWithPath: "/Users/me/Downloads", isDirectory: true),
        rules: [Rule(name: "PDFs", conditions: [.extensionIs(anyOf: ["pdf"])], action: .moveToSubfolder(template: "Docs/{year}")),
                Rule(name: "Junk", isEnabled: false, match: .any, conditions: [.kindIs(kind: .diskImage)], action: .trash)])

    @Test("No file yet means no folders and default Apple Intelligence choice")
    func emptyWhenMissing() throws {
        let tmp = try TempDir()
        let config = try ConfigStore(url: tmp.url.appendingPathComponent("config.json")).loadConfig()
        #expect(config.folders == [])
        #expect(config.modelChoice == .appleIntelligence)
    }

    @Test("Folders, rules, and model choice round-trip exactly")
    func roundTrip() throws {
        let tmp = try TempDir()
        let store = ConfigStore(url: tmp.url.appendingPathComponent("Linden/config.json"))
        let local = ModelChoice.localModel(LocalModelConfig(serverKind: .ollama, baseURL: "http://127.0.0.1:11434", modelName: "llama3.2"))
        let saved = AppConfig(folders: [folder], modelChoice: local)
        try store.save(saved)
        #expect(try store.loadConfig() == saved)
    }

    @Test("The file is private to its owner and has a version number")
    func permissionsAndVersion() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("config.json")
        try ConfigStore(url: url).save(AppConfig(folders: [folder]))
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        #expect(json?["version"] as? Int == ConfigStore.currentVersion)
    }

    @Test("A damaged file is an error, never silently replaced with nothing")
    func corruptFile() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("config.json")
        try Data("{ not json".utf8).write(to: url)
        #expect(throws: (any Error).self) { try ConfigStore(url: url).loadConfig() }
        #expect(try String(contentsOf: url, encoding: .utf8) == "{ not json")
    }

    @Test("A file from a newer Linden is refused rather than misread")
    func newerVersion() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("config.json")
        try Data(#"{"version": 999, "folders": []}"#.utf8).write(to: url)
        #expect(throws: ConfigStoreError.newerVersion(999)) { try ConfigStore(url: url).loadConfig() }
    }
}
