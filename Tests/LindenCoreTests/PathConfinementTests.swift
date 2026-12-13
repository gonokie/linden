// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

/// A fresh, empty directory per test, removed afterwards.
final class TempDir {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("linden-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

@Suite("PathConfinement: destinations must stay inside the chosen root")
struct PathConfinementTests {
    @Test("A valid folder name resolves to a direct child of the root")
    func resolvesChild() throws {
        let tmp = try TempDir()
        let dest = try PathConfinement.destination(root: tmp.url, folderName: "Invoices")
        #expect(dest.lastPathComponent == "Invoices")
        #expect(dest.deletingLastPathComponent().path == tmp.url.resolvingSymlinksInPath().path)
    }

    @Test("Invalid names are rejected before touching the file system")
    func rejectsInvalidName() throws {
        let tmp = try TempDir()
        #expect(throws: FolderNameError.traversal) {
            try PathConfinement.destination(root: tmp.url, folderName: "..")
        }
    }

    @Test("An existing real folder with that name is fine")
    func acceptsExistingFolder() throws {
        let tmp = try TempDir()
        try FileManager.default.createDirectory(at: tmp.url.appendingPathComponent("Docs"), withIntermediateDirectories: false)
        let dest = try PathConfinement.destination(root: tmp.url, folderName: "Docs")
        #expect(dest.lastPathComponent == "Docs")
    }

    @Test("A symbolic link with that name is refused, even if it points inside the root")
    func refusesSymlinkDestination() throws {
        let tmp = try TempDir()
        let outside = try TempDir()
        try FileManager.default.createSymbolicLink(at: tmp.url.appendingPathComponent("Docs"),
                                                   withDestinationURL: outside.url)
        #expect(throws: PathConfinementError.symbolicLink) {
            try PathConfinement.destination(root: tmp.url, folderName: "Docs")
        }
    }

    @Test("A regular file with that name is refused (can't move into a file)")
    func refusesFileDestination() throws {
        let tmp = try TempDir()
        try Data("x".utf8).write(to: tmp.url.appendingPathComponent("Docs"))
        #expect(throws: PathConfinementError.notADirectory) {
            try PathConfinement.destination(root: tmp.url, folderName: "Docs")
        }
    }

    @Test("An app bundle or other package is refused, though it is a folder on disk")
    func refusesPackage() throws {
        let tmp = try TempDir()
        try FileManager.default.createDirectory(at: tmp.url.appendingPathComponent("Tool.app/Contents"),
                                                withIntermediateDirectories: true)
        #expect(throws: PathConfinementError.package) {
            try PathConfinement.destination(root: tmp.url, folderName: "Tool.app")
        }
    }

    @Test("A root that doesn't exist is refused")
    func refusesMissingRoot() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("linden-missing-\(UUID().uuidString)")
        #expect(throws: PathConfinementError.rootUnavailable) {
            try PathConfinement.destination(root: missing, folderName: "Docs")
        }
    }

    @Test("isInside compares whole path components, not string prefixes")
    func isInsideUsesComponents() {
        let root = URL(fileURLWithPath: "/Users/a/Downloads")
        #expect(PathConfinement.isInside(URL(fileURLWithPath: "/Users/a/Downloads/x"), root: root))
        #expect(!PathConfinement.isInside(URL(fileURLWithPath: "/Users/a/Downloads2/x"), root: root))
        #expect(!PathConfinement.isInside(URL(fileURLWithPath: "/Users/a/Downloads/../x"), root: root))
        #expect(!PathConfinement.isInside(root, root: root))
    }
}
