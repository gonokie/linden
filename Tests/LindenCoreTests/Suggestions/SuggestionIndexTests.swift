// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import Testing
@testable import LindenCore

/// Marks a file as downloaded from `urls`, the way browsers do.
func setWhereFroms(_ file: URL, _ urls: [String]) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: urls, format: .binary, options: 0)
    try setRawWhereFroms(file, data)
}

func setRawWhereFroms(_ file: URL, _ data: Data) throws {
    let status = data.withUnsafeBytes { bytes in
        setxattr(file.path, DownloadSource.attributeName, bytes.baseAddress, data.count, 0, XATTR_NOFOLLOW)
    }
    if status != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

@Suite("DownloadSource: where a file was downloaded from")
struct DownloadSourceTests {
    let tmp: TempDir
    let file: URL

    init() throws {
        tmp = try TempDir()
        file = tmp.url.appendingPathComponent("a.pdf")
        try Data("x".utf8).write(to: file)
    }

    @Test("Reads the site from the browser's download record")
    func readsSite() throws {
        try setWhereFroms(file, ["https://loop.dcu.ie/pluginfile.php/123/a.pdf", "https://loop.dcu.ie/course/view.php"])
        #expect(DownloadSource.site(of: file) == "dcu.ie")
    }

    @Test("Sites are the registrable domain", arguments: [
        ("loop.dcu.ie", "dcu.ie"), ("www.example.co.uk", "example.co.uk"), ("github.com", "github.com"),
        ("objects.githubusercontent.com", "githubusercontent.com"), ("LOOP.DCU.IE", "dcu.ie"), ("x.ac.uk", "x.ac.uk"),
    ])
    func registrable(host: String, site: String) {
        #expect(DownloadSource.site(forHost: host) == site)
    }

    @Test("Hosts that aren't plain domain names are ignored",
          arguments: ["localhost", "192.168.1.10", "", "exa_mple.com", String(repeating: "a", count: 300) + ".com", "xn--.com."])
    func rejectsOddHosts(host: String) {
        #expect(DownloadSource.site(forHost: host) == nil)
    }

    @Test("No record, a damaged record, or non-web addresses give no site")
    func nothingUseful() throws {
        #expect(DownloadSource.site(of: file) == nil)
        try setRawWhereFroms(file, Data("not a plist".utf8))
        #expect(DownloadSource.site(of: file) == nil)
        try setWhereFroms(file, ["file:///Users/me/a.pdf", "javascript:alert(1)", "mailto:x@y.com"])
        #expect(DownloadSource.site(of: file) == nil)
    }

    @Test("An oversized record is not read")
    func oversized() throws {
        try setWhereFroms(file, ["https://dcu.ie/" + String(repeating: "a", count: 100_000)])
        #expect(DownloadSource.site(of: file) == nil)
    }

    @Test("A link's target is never read")
    func noFollow() throws {
        try setWhereFroms(file, ["https://dcu.ie/a.pdf"])
        let link = tmp.url.appendingPathComponent("link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(DownloadSource.site(of: link) == nil)
    }

    @Test("A site typed in a rule may be a host, a subdomain, or a full URL", arguments: [
        ("dcu.ie", "dcu.ie"), ("DCU.IE", "dcu.ie"), ("loop.dcu.ie", "dcu.ie"),
        ("https://loop.dcu.ie/pluginfile.php", "dcu.ie"), ("  www.example.co.uk  ", "example.co.uk"),
    ])
    func typedSite(text: String, site: String) {
        #expect(DownloadSource.site(forTyped: text) == site)
    }

    @Test("Typed text that isn't a site is rejected", arguments: ["", "   ", "not a site", "localhost"])
    func typedRejects(text: String) {
        #expect(DownloadSource.site(forTyped: text) == nil)
    }

    @Test("A scanned file carries the site it was downloaded from")
    func fileInfoCarriesSite() throws {
        try setWhereFroms(file, ["https://loop.dcu.ie/a.pdf"])
        #expect(try FileInfo.read(file).downloadSite == "dcu.ie")
        let plain = tmp.url.appendingPathComponent("b.pdf")
        try Data("x".utf8).write(to: plain)
        #expect(try FileInfo.read(plain).downloadSite == nil)
    }
}

@Suite("SuggestionIndex: remembered answers, so suggestions are quick and stable")
struct SuggestionIndexTests {
    let tmp: TempDir
    let index: SuggestionIndex
    let root: URL
    let snapshot = FileSnapshot(device: 1, inode: 2, size: 3, modifiedNanoseconds: 4)
    let answer = CachedAnswer(folderName: "Travel", isNewFolder: false, confidence: .high, reason: "A trip.")

    init() throws {
        tmp = try TempDir()
        index = try SuggestionIndex(url: tmp.url.appendingPathComponent("Linden/suggestions.sqlite"))
        root = tmp.url.appendingPathComponent("Downloads")
    }

    var file: URL { root.appendingPathComponent("flight.pdf") }

    @Test("An answer is returned for the same, unchanged file")
    func roundTrip() throws {
        try index.store(answer, for: file, snapshot: snapshot, now: fixedNow)
        #expect(try index.answer(for: file, snapshot: snapshot, now: fixedNow) == answer)
    }

    @Test("A changed file, or an answer older than a week, is asked again")
    func invalidation() throws {
        try index.store(answer, for: file, snapshot: snapshot, now: fixedNow)
        let changed = FileSnapshot(device: 1, inode: 2, size: 99, modifiedNanoseconds: 4)
        #expect(try index.answer(for: file, snapshot: changed, now: fixedNow) == nil)
        #expect(try index.answer(for: file, snapshot: snapshot, now: fixedNow.addingTimeInterval(8 * 86_400)) == nil)
    }

    @Test("A file the model failed on is tried again after an hour, or when it changes")
    func failure() throws {
        try index.storeFailure(for: file, snapshot: snapshot, now: fixedNow)
        #expect(try index.failedRecently(file, snapshot: snapshot, now: fixedNow.addingTimeInterval(59 * 60)))
        #expect(try !index.failedRecently(file, snapshot: snapshot, now: fixedNow.addingTimeInterval(61 * 60)))
        #expect(try !index.failedRecently(file, snapshot: FileSnapshot(device: 1, inode: 2, size: 99, modifiedNanoseconds: 4),
                                          now: fixedNow))
        #expect(try index.answer(for: file, snapshot: snapshot, now: fixedNow) == nil)
        try index.store(answer, for: file, snapshot: snapshot, now: fixedNow)
        #expect(try !index.failedRecently(file, snapshot: snapshot, now: fixedNow))
    }

    @Test("The kind of each answered file is remembered, and each kind's usual folder is known")
    func kindFolders() throws {
        func cv(_ name: String, to folder: String, new: Bool = true) throws {
            try index.store(CachedAnswer(folderName: folder, isNewFolder: new, confidence: .medium, reason: "", kind: .resume),
                            for: root.appendingPathComponent(name), snapshot: snapshot, now: fixedNow)
        }
        try cv("a-cv.pdf", to: "CVs")
        try cv("b-cv.pdf", to: "CVs")
        try cv("c-cv.pdf", to: "Interview Records")
        try index.store(CachedAnswer(folderName: "Travel", isNewFolder: false, confidence: .high, reason: "", kind: .ticket),
                        for: root.appendingPathComponent("flight.pdf"), snapshot: snapshot, now: fixedNow)
        try index.store(answer, for: root.appendingPathComponent("notes.pdf"), snapshot: snapshot, now: fixedNow)   // no kind
        #expect(try index.kindFolders(in: root) == [.resume: "CVs", .ticket: "Travel"])
        #expect(try index.answer(for: root.appendingPathComponent("a-cv.pdf"), snapshot: snapshot, now: fixedNow)?.kind == .resume)
        #expect(try index.kindFolders(in: tmp.url.appendingPathComponent("Desktop")).isEmpty)
    }

    @Test("An index from an earlier version keeps its answers and gains kinds")
    func migratesFromVersionOne() throws {
        let url = tmp.url.appendingPathComponent("Old/suggestions.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = try SQLiteDatabase(path: url.path)
        try old.executeScript("""
            CREATE TABLE answers (
                path TEXT PRIMARY KEY, parent TEXT NOT NULL, device INTEGER NOT NULL, inode INTEGER NOT NULL,
                size INTEGER NOT NULL, modified_ns INTEGER NOT NULL, folder TEXT, is_new INTEGER NOT NULL DEFAULT 0,
                confidence TEXT, reason TEXT, stored REAL NOT NULL, dismissed INTEGER NOT NULL DEFAULT 0);
            CREATE INDEX answers_parent ON answers(parent);
            PRAGMA user_version = 1;
            """)
        try old.execute("""
            INSERT INTO answers (path, parent, device, inode, size, modified_ns, folder, is_new, confidence, reason, stored)
            VALUES (?, ?, 1, 2, 3, 4, 'Travel', 0, 'high', 'A trip.', ?)
            """, [.text(file.path), .text(root.path), .real(fixedNow.timeIntervalSinceReferenceDate)])
        let upgraded = try SuggestionIndex(url: url)
        #expect(try upgraded.answer(for: file, snapshot: snapshot, now: fixedNow) == answer)
        try upgraded.store(CachedAnswer(folderName: "CVs", isNewFolder: true, confidence: .medium, reason: "", kind: .resume),
                           for: root.appendingPathComponent("cv.pdf"), snapshot: snapshot, now: fixedNow)
        #expect(try upgraded.kindFolders(in: root) == [.resume: "CVs"])
        try upgraded.storeRefusal(for: root.appendingPathComponent("private.pdf"), snapshot: snapshot, now: fixedNow)
        #expect(try upgraded.wasRefused(root.appendingPathComponent("private.pdf"), snapshot: snapshot))
    }

    @Test("Dismissed files stay dismissed until they change")
    func dismissal() throws {
        try index.dismiss(file, snapshot: snapshot)
        #expect(try index.isDismissed(file, snapshot: snapshot))
        #expect(try !index.isDismissed(file, snapshot: FileSnapshot(device: 1, inode: 2, size: 99, modifiedNanoseconds: 4)))
    }

    @Test("New folders already suggested in a folder are remembered with their files")
    func newFolders() throws {
        try index.store(CachedAnswer(folderName: "Resumes", isNewFolder: true, confidence: .medium, reason: ""),
                        for: root.appendingPathComponent("cv.pdf"), snapshot: snapshot, now: fixedNow)
        try index.store(answer, for: file, snapshot: snapshot, now: fixedNow)
        try index.store(CachedAnswer(folderName: "Other", isNewFolder: true, confidence: .medium, reason: ""),
                        for: tmp.url.appendingPathComponent("Desktop/x.pdf"), snapshot: snapshot, now: fixedNow)
        #expect(try index.newFolders(in: root) == [FolderProfile(name: "Resumes", sampleNames: ["cv.pdf"])])
    }

    @Test("Answers for files that are gone are pruned")
    func prune() throws {
        let kept = root.appendingPathComponent("kept.pdf")
        try index.store(answer, for: file, snapshot: snapshot, now: fixedNow)
        try index.store(answer, for: kept, snapshot: snapshot, now: fixedNow)
        try index.prune(in: root, keeping: [kept.path])
        #expect(try index.answer(for: file, snapshot: snapshot, now: fixedNow) == nil)
        #expect(try index.answer(for: kept, snapshot: snapshot, now: fixedNow) == answer)
    }

    @Test("The index file is readable by the owner only")
    func permissions() throws {
        try index.store(answer, for: file, snapshot: snapshot, now: fixedNow)
        let path = tmp.url.appendingPathComponent("Linden/suggestions.sqlite").path
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        #expect(mode & 0o077 == 0)
    }
}

@Suite("SuggestionEngine with the index and download sources")
struct IndexedSuggestionTests {
    let fixture: ExecutionFixture
    let index: SuggestionIndex
    let dcu: URL

    init() throws {
        fixture = try ExecutionFixture()
        index = try SuggestionIndex.inMemory()
        dcu = fixture.root.appendingPathComponent("DCU")
        try FileManager.default.createDirectory(at: dcu, withIntermediateDirectories: false)
        for name in ["lecture1.txt", "lecture2.txt"] {
            try setWhereFroms(try fixture.write(name, in: dcu), ["https://loop.dcu.ie/\(name)"])
        }
    }

    func engine(_ suggester: ScriptedSuggester, limit: Int = 25) -> SuggestionEngine {
        SuggestionEngine(suggester: suggester, limit: limit, index: index)
    }

    let housing = ScriptedSuggester({ _, _ in FolderProposal(folder: "Housing", confidence: .medium, reason: "A lease.") },
                                    confirm: { _, _ in true })

    @Test("A file from the same site as a folder's files goes there, confirmed, without the forced choice")
    func siteVote() async throws {
        try setWhereFroms(try fixture.write("assignment.txt"), ["https://www.dcu.ie/a.txt"])
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "Housing", confidence: .high, reason: "") },
                                          confirm: { _, folder in folder.name == "DCU" })
        let suggestion = try #require(try await engine(suggester).suggest(root: fixture.root, rules: []).suggestions.first)
        #expect(suggestion.folderName == "DCU" && suggestion.confidence == .high)
        #expect(suggestion.reason.contains("dcu.ie"))
        #expect(suggester.asked.isEmpty)
    }

    @Test("If the check rejects the site's folder, the model decides as usual")
    func siteVoteRejected() async throws {
        try setWhereFroms(try fixture.write("lease.txt"), ["https://dcu.ie/lease.txt"])
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "Housing", confidence: .medium, reason: "") },
                                          confirm: { _, folder in folder.name != "DCU" })
        let result = try await engine(suggester).suggest(root: fixture.root, rules: [])
        #expect(result.suggestions.first?.folderName == "Housing")
        #expect(suggester.asked.count == 1)
    }

    @Test("A site spread across folders, or seen only once, isn't a signal")
    func weakSite() async throws {
        let other = fixture.root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try setWhereFroms(try fixture.write("o1.txt", in: other), ["https://loop.dcu.ie/o1"])
        try setWhereFroms(try fixture.write("o2.txt", in: other), ["https://loop.dcu.ie/o2"])
        try setWhereFroms(try fixture.write("lease.txt"), ["https://dcu.ie/lease.txt"])
        _ = try await engine(housing).suggest(root: fixture.root, rules: [])
        #expect(housing.asked.count == 1)
    }

    @Test("The model is told the site")
    func siteInSample() async throws {
        try setWhereFroms(try fixture.write("lease.txt"), ["https://rent.example.com/lease"])
        _ = try await engine(housing).suggest(root: fixture.root, rules: [])
        #expect(housing.asked.first?.source == "example.com")
    }

    @Test("A second run reuses remembered answers and asks the model nothing")
    func cached() async throws {
        try fixture.write("lease.txt")
        let first = try await engine(housing).suggest(root: fixture.root, rules: [])
        let second = try await engine(housing).suggest(root: fixture.root, rules: [])
        #expect(housing.asked.count == 1)
        #expect(second.suggestions.map(\.folderName) == first.suggestions.map(\.folderName))
        #expect(second.suggestions.map(\.confidence) == first.suggestions.map(\.confidence))
        #expect(second.asked == 0 && first.asked == 1)
    }

    @Test("A file that changed is asked again")
    func changedFile() async throws {
        let file = try fixture.write("lease.txt")
        let first = try await engine(housing).suggest(root: fixture.root, rules: [])
        try Data("a different lease, longer".utf8).write(to: file)
        let second = try await engine(housing).suggest(root: fixture.root, rules: [])
        #expect(first.asked == 1 && second.asked == 1)
    }

    @Test("Files the model fails on aren't asked again in the same run, so repeated runs end")
    func failuresEndTheRun() async throws {
        for name in ["alpha", "bravo", "charlie"] { try fixture.write("\(name).txt") }
        let failing = ScriptedSuggester({ _, _ in throw ModelFailure() })
        var runs = 0
        var result: SuggestionResult
        repeat {
            result = try await engine(failing, limit: 2).suggest(root: fixture.root, rules: [])
            runs += 1
        } while result.hasMore && runs < 10
        #expect(runs == 2)
        #expect(failing.asked.count == 3)
        #expect(result.asked == 1 && result.problems.count == 3)
    }

    @Test("Files of a kind follow the folder earlier runs chose, even newer files asked first")
    func kindRememberedAcrossRuns() async throws {
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("Interview Records"),
                                                withIntermediateDirectories: false)
        // Only the first CV is placed in "Interview Records" by the model;
        // later ones would otherwise get a folder named "CVs".
        let asked = Counter()
        let suggester = ScriptedSuggester({ _, _ in
            asked.append(1)
            return FolderProposal(folder: asked.values.count == 1 ? "Interview Records" : "none", confidence: .medium, reason: "")
        }, confirm: { _, _ in true }, kind: { _ in .resume })
        let old = try fixture.write("charlie-cv.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: old.path)
        _ = try await engine(suggester, limit: 1).suggest(root: fixture.root, rules: [])
        // Newer CVs arrive later; newest files are decided first, before the remembered one.
        for name in ["alpha-cv.txt", "bravo-resume.txt"] { try fixture.write(name) }
        var result = SuggestionResult()
        for _ in 0..<2 { result = try await engine(suggester, limit: 1).suggest(root: fixture.root, rules: []) }
        #expect(result.suggestions.count == 3)
        #expect(Set(result.suggestions.map(\.folderName)) == ["Interview Records"])
    }

    @Test("The limit counts only files the model is asked about")
    func limitCountsNewOnly() async throws {
        for name in ["alpha", "bravo", "charlie"] { try fixture.write("\(name).txt") }
        _ = try await engine(housing, limit: 2).suggest(root: fixture.root, rules: [])
        let second = try await engine(housing, limit: 2).suggest(root: fixture.root, rules: [])
        #expect(second.suggestions.count == 3)
        #expect(housing.asked.count == 3)
    }

    @Test("Newest files are asked about first")
    func newestFirst() async throws {
        let old = try fixture.write("old.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: old.path)
        try fixture.write("new.txt")
        _ = try await engine(housing, limit: 1).suggest(root: fixture.root, rules: [])
        #expect(housing.asked.map(\.name) == ["new.txt"])
    }

    @Test("A new folder suggested in an earlier run is offered to later files")
    func newFolderAcrossRuns() async throws {
        try fixture.write("lease.txt")
        _ = try await engine(housing).suggest(root: fixture.root, rules: [])
        try fixture.write("tenancy.txt")
        let seen = ScriptedSuggester({ _, folders in
            #expect(folders.contains { $0.name == "Housing" && $0.sampleNames == ["lease.txt"] })
            return FolderProposal(folder: "Housing", confidence: .medium, reason: "")
        }, confirm: { _, _ in true })
        let result = try await engine(seen).suggest(root: fixture.root, rules: [])
        #expect(result.suggestions.filter { $0.folderName == "Housing" }.allSatisfy { $0.isNewFolder && $0.confidence == .medium })
    }

    @Test("Dismissed files aren't suggested again")
    func dismissed() async throws {
        try fixture.write("lease.txt")
        let first = try await engine(housing).suggest(root: fixture.root, rules: [])
        let suggestion = try #require(first.suggestions.first)
        try index.dismiss(suggestion.source, snapshot: suggestion.snapshot)
        #expect(try await engine(housing).suggest(root: fixture.root, rules: []).suggestions.isEmpty)
    }

    @Test("Progress is reported before the first question and as each answer arrives")
    func progress() async throws {
        for name in ["alpha", "bravo"] { try fixture.write("\(name).txt") }
        let counts = Counter()
        _ = try await engine(housing).suggest(root: fixture.root, rules: []) { partial in
            counts.append(partial.suggestions.count)
        }
        #expect(counts.values == [0, 1, 2])
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Int] = []
    var values: [Int] { lock.withLock { _values } }
    func append(_ value: Int) { lock.withLock { _values.append(value) } }
}
