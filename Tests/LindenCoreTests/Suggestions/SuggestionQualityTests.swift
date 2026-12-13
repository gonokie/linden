// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("SeriesGrouper: related files are decided together")
struct SeriesGrouperTests {
    func groups(_ names: [String]) -> [[String]] {
        SeriesGrouper.group(names.map { fakeFile($0) }).map { $0.map(\.name) }
    }

    @Test("Numbered exercises from one course form one group")
    func exercises() {
        let names = ["3_SQL_ERD_Exercise_1.pdf", "4_SQL_Commands_Exercise_3.pdf", "4_SQL_Commands_Exercise_4.docx",
                     "5_SQL_Join Clauses_Exercise_5.pdf", "1_License to Reside - Alex - Signed.pdf"]
        #expect(groups(names) == [Array(names.prefix(4)), [names[4]]])
    }

    @Test("Backups group with their original")
    func backups() {
        let names = ["0_Presentation of the course.pptx", "0_Presentation of the course.backup-20260908-152947.pptx",
                     "0_Presentation of the course.backup-20260908-180208.pptx"]
        #expect(groups(names) == [names])
    }

    @Test("A person's name in many file names doesn't chain unrelated files together")
    func sharedPersonName() {
        let names = ["Alex Morgan Lee - CV.pdf", "Alex Morgan Lee.pdf", "Alex - Resume.pdf",
                     "MNA1129_Individual_Assignment_Alex_Morgan_Lee.pdf", "ALEX MORGAN LEE XDB2VJ 09JUN 0900 DUB.pdf",
                     "Alex Lee - TRL NDA.docx", "Alex Lee - TRL Independent Contractor Agreement.docx"]
        #expect(groups(names).allSatisfy { $0.count == 1 })
    }

    @Test("Names that are only numbers are never a series, except the same name in two formats")
    func numbersOnly() {
        let names = ["0000314873.docx", "0000316687.pdf", "1400406.png", "26252037.pdf", "12.jpg", "0000314873.pdf"]
        #expect(groups(names) == [["0000314873.docx", "0000314873.pdf"], ["0000316687.pdf"], ["1400406.png"],
                                  ["26252037.pdf"], ["12.jpg"]])
    }

    @Test("Phone photos and screenshots are never a series, except one shot in two formats")
    func cameraNames() {
        let names = ["IMG_0063.jpg", "IMG_0064.jpg", "IMG_7245.HEIC", "IMG_7245.jpg", "IMG_2876.mp4", "IMG_2876.srt",
                     "PXL_20260101_101010.jpg", "PXL_20260102_090909.jpg",
                     "Screenshot 2026-01-02 at 10.11.12.png", "Screenshot 2026-01-03 at 09.00.00.png"]
        #expect(groups(names) == [["IMG_0063.jpg"], ["IMG_0064.jpg"], ["IMG_7245.HEIC", "IMG_7245.jpg"],
                                  ["IMG_2876.mp4", "IMG_2876.srt"], ["PXL_20260101_101010.jpg"], ["PXL_20260102_090909.jpg"],
                                  ["Screenshot 2026-01-02 at 10.11.12.png"], ["Screenshot 2026-01-03 at 09.00.00.png"]])
    }

    @Test("The same document in two formats is one group")
    func formatTwins() {
        #expect(groups(["Assignment_Alex.docx", "Assignment_Alex.pdf"]).count == 1)
    }

    @Test("Unrelated files stay apart, even with a shared word")
    func unrelated() {
        let names = ["10_Introduction to Python.pdf", "Introduction to Accounting.pdf", "invoice-acme.pdf", "notes.txt"]
        #expect(groups(names).count == 4)
    }
}

@Suite("Folder name snapping: near-duplicates of existing folders")
struct FolderSnapTests {
    let existing = ["files_extraction", "sql", "PROJECT MANAGEMENT FOUNDATIONS", "agvance-deploy", "corpStrat", "final",
                    "python-experiments"]

    @Test("Variants of an existing name use the existing folder",
          arguments: [("files_extraction_new", "files_extraction"), ("Files Extraction", "files_extraction"),
                      ("SQL", "sql"), ("Project Management Foundations", "PROJECT MANAGEMENT FOUNDATIONS"),
                      ("Corporate Strategy", "corpStrat"), ("Corporate Strategy & AI Integration", "corpStrat")])
    func snaps(proposed: String, expected: String) {
        #expect(SuggestionEngine.snap(proposed, to: existing) == expected)
    }

    @Test("Genuinely new names are left alone",
          arguments: ["Housing", "Python", "Job Applications", "Deployments", "Final Year Project", "Python Basics", "Corporate"])
    func newNames(proposed: String) {
        #expect(SuggestionEngine.snap(proposed, to: existing) == nil)
    }
}

@Suite("SuggestionEngine: Linden, not the model, decides how confident to be")
struct SuggestionConfidenceTests {
    let fixture: ExecutionFixture

    init() throws {
        fixture = try ExecutionFixture()
        let sql = fixture.root.appendingPathComponent("sql")
        try FileManager.default.createDirectory(at: sql, withIntermediateDirectories: false)
        try fixture.write("1_SQL_Intro_Exercise_1.pdf", in: sql)
    }

    func suggest(with suggester: ScriptedSuggester) async throws -> Suggestion? {
        try await SuggestionEngine(suggester: suggester).suggest(root: fixture.root, rules: []).suggestions.first
    }

    @Test("The model sees what is inside each existing folder")
    func folderProfiles() async throws {
        try fixture.write("x.txt")
        let suggester = ScriptedSuggester { _, folders in
            #expect(folders.map(\.name) == ["sql"])
            #expect(folders.first?.sampleNames == ["1_SQL_Intro_Exercise_1.pdf"])
            return FolderProposal(folder: "sql", confidence: .high, reason: "")
        }
        _ = try await SuggestionEngine(suggester: suggester).suggest(root: fixture.root, rules: [])
    }

    @Test("Folders with uninformative names are described by what's in their files")
    func folderContents() async throws {
        let dcu = fixture.root.appendingPathComponent("DCU")
        try FileManager.default.createDirectory(at: dcu, withIntermediateDirectories: false)
        try fixture.write("1.txt", "Dublin City University student card", in: dcu)
        try fixture.write("2.txt", String(repeating: "Semester timetable ", count: 50), in: dcu)
        try fixture.write("x.txt")
        let suggester = ScriptedSuggester { _, folders in
            let profile = folders.first { $0.name == "DCU" }
            #expect(profile?.contentHints.first == "Dublin City University student card")
            #expect(profile?.contentHints.count == 2)
            #expect(profile?.contentHints.allSatisfy { $0.count <= SuggestionEngine.hintLength } == true)
            return FolderProposal(folder: "DCU", confidence: .high, reason: "")
        }
        _ = try await suggest(with: suggester)
        #expect(!suggester.asked.isEmpty)
    }

    @Test("Reading a file twice uses the in-memory cache, and a changed file is read again")
    func contentCache() async throws {
        let cache = ContentCache()
        let file = try fixture.write("a.txt", "first")
        let info = try FileInfo.read(file)
        #expect(await cache.read(info) == "first")
        try Data("second".utf8).write(to: file)
        #expect(await cache.read(info) == "first")             // same snapshot: cached
        #expect(await cache.read(try FileInfo.read(file)) == "second")
    }

    @Test("A series is asked about once and lands in one folder")
    func seriesAskedOnce() async throws {
        for name in ["3_SQL_ERD_Exercise_1.txt", "4_SQL_Commands_Exercise_3.txt", "5_SQL_Join Clauses_Exercise_5.txt"] {
            try fixture.write(name)
        }
        let suggester = ScriptedSuggester { file, _ in
            #expect(file.relatedNames.count == 2)
            return FolderProposal(folder: "sql", confidence: .high, reason: "")
        }
        let result = try await SuggestionEngine(suggester: suggester).suggest(root: fixture.root, rules: [])
        #expect(suggester.asked.count == 1)
        #expect(Set(result.suggestions.map(\.folderName)) == ["sql"])
        #expect(result.suggestions.count == 3)
    }

    @Test("An existing folder is high only when the second check agrees")
    func confirmedIsHigh() async throws {
        try fixture.write("x.txt")
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "sql", confidence: .high, reason: "") },
                                          confirm: { _, _ in true })
        let suggestion = try #require(try await suggest(with: suggester))
        #expect(suggestion.confidence == .high)
    }

    @Test("If the second check disagrees, the suggestion is low and says so")
    func rejectedIsLow() async throws {
        try fixture.write("lease.txt")
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "sql", confidence: .high, reason: "Fits.") },
                                          confirm: { _, _ in false })
        let suggestion = try #require(try await suggest(with: suggester))
        #expect(suggestion.confidence == .low)
        #expect(suggestion.reason.hasPrefix("Linden's check doubts"))
    }

    @Test("Without a second check, an existing folder is at most medium")
    func unverifiedIsMedium() async throws {
        try fixture.write("x.txt")
        let suggester = ScriptedSuggester { _, _ in FolderProposal(folder: "sql", confidence: .high, reason: "") }
        let suggestion = try #require(try await suggest(with: suggester))
        #expect(suggestion.confidence == .medium)
    }

    @Test("A new folder is at most medium")
    func newFolderIsMedium() async throws {
        try fixture.write("lease.txt")
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "Housing", confidence: .high, reason: "") },
                                          confirm: { _, _ in true })
        let suggestion = try #require(try await suggest(with: suggester))
        #expect(suggestion.isNewFolder && suggestion.confidence == .medium)
    }

    @Test("A new folder suggested earlier in a run is offered for later files")
    func newFoldersShared() async throws {
        try fixture.write("alpha-cv.txt")
        try fixture.write("zulu-resume.txt")
        let offered = Counter()
        let suggester = ScriptedSuggester({ file, folders in
            // Whichever file comes second is offered the first one's folder.
            if let resumes = folders.first(where: { $0.name == "Resumes" }) {
                #expect(resumes.sampleNames.count == 1 && resumes.sampleNames != [file.name])
                offered.append(1)
            }
            return FolderProposal(folder: "Resumes", confidence: .medium, reason: "")
        }, confirm: { _, _ in true })
        let result = try await SuggestionEngine(suggester: suggester).suggest(root: fixture.root, rules: [])
        #expect(offered.values.count >= 1)
        #expect(result.suggestions.map(\.folderName) == ["Resumes", "Resumes"])
        #expect(result.suggestions.map(\.isNewFolder) == [true, true])
        #expect(result.suggestions.map(\.confidence) == [.medium, .medium])
    }

    @Test("Files of the same personal kind, such as CVs, go to the folder the first one got")
    func sameKindTogether() async throws {
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("Interview"), withIntermediateDirectories: false)
        for name in ["alpha-cv.txt", "bravo-resume.txt", "charlie.txt"] { try fixture.write(name) }
        let proposals = Counter()
        let suggester = ScriptedSuggester({ _, _ in
            proposals.append(1)
            return FolderProposal(folder: "Folder \(proposals.values.count)", confidence: .medium, reason: "")
        }, confirm: { _, _ in true }, kind: { file in file.name == "charlie.txt" ? .lectureMaterial : .resume })
        let result = try await SuggestionEngine(suggester: suggester).suggest(root: fixture.root, rules: [])
        let byName = Dictionary(uniqueKeysWithValues: result.suggestions.map { ($0.source.lastPathComponent, $0) })
        let cvs = try [#require(byName["alpha-cv.txt"]), #require(byName["bravo-resume.txt"])]
        #expect(cvs.allSatisfy { $0.folderName == "CVs" && $0.isNewFolder })   // named for the kind, not one CV's topic
        #expect(cvs.contains { $0.reason.contains("Like the other CV") })
        #expect(try #require(byName["charlie.txt"]).folderName != cvs[0].folderName)   // other kinds decide on their own
    }

    @Test("A kind's folder that already exists is used, and photos keep together too")
    func kindFolderExists() async throws {
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("photos"), withIntermediateDirectories: false)
        for name in ["IMG_0063.jpg", "IMG_0064.jpg"] { try fixture.write(name) }
        let suggester = ScriptedSuggester({ file, _ in FolderProposal(folder: "Topic of \(file.name)", confidence: .medium, reason: "") },
                                          confirm: { _, _ in false }, kind: { _ in .photo })
        let result = try await SuggestionEngine(suggester: suggester).suggest(root: fixture.root, rules: [])
        #expect(result.suggestions.map(\.folderName) == ["photos", "photos"])
        #expect(result.suggestions.allSatisfy { !$0.isNewFolder })
    }

    @Test("A folder the file names is still offered, at low, when the check disagrees")
    func rejectedMentionIsLow() async throws {
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("DCU"), withIntermediateDirectories: false)
        try fixture.write("leaver_form.txt", "DCU staff leaver form.")
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "Leaver Forms", confidence: .medium, reason: "") },
                                          confirm: { _, _ in false }, kind: { _ in .form })
        let suggestion = try #require(try await suggest(with: suggester))
        #expect(suggestion.folderName == "DCU" && suggestion.confidence == .low)
        #expect(suggestion.reason.contains("mentions DCU") && suggestion.reason.contains("doubts"))
    }

    @Test("A CV that names a university still goes with the other CVs")
    func kindBeatsTextMention() async throws {
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("DCU"), withIntermediateDirectories: false)
        try fixture.write("resume.txt", "Skills: Python. Studied at DCU.")
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "AI Engineering", confidence: .medium, reason: "") },
                                          confirm: { _, _ in true }, kind: { _ in .resume })
        let suggestion = try #require(try await suggest(with: suggester))
        #expect(suggestion.folderName == "CVs")
    }

    @Test("Folders invented earlier in a run aren't matched as mentions")
    func mentionsOnlyRealFolders() async throws {
        try fixture.write("aaa.txt", "Studied Business Analytics")
        try fixture.write("zzz.txt", "Studied Business Analytics")
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "Business Analytics", confidence: .medium, reason: "") },
                                          confirm: { _, _ in true })
        let result = try await SuggestionEngine(suggester: suggester).suggest(root: fixture.root, rules: [])
        #expect(result.suggestions.allSatisfy { !$0.reason.contains("mentions") })
    }

    @Test("A file whose name names exactly one folder is checked against that folder first")
    func mentionedFolder() async throws {
        let dcu = fixture.root.appendingPathComponent("DCU")
        try FileManager.default.createDirectory(at: dcu, withIntermediateDirectories: false)
        try fixture.write("DCU_leaver_form.txt", "Staff leaver form. Return to Human Resources before your last day.")
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "Job Applications", confidence: .medium, reason: "") },
                                          confirm: { _, folder in folder.name == "DCU" })
        let suggestion = try #require(try await suggest(with: suggester))
        #expect(suggestion.folderName == "DCU" && suggestion.confidence == .high)
        #expect(suggestion.reason.contains("mentions DCU"))
        #expect(suggester.asked.isEmpty)
    }

    @Test("Any folder named in the file name counts; in the text, only distinctive names written the same way")
    func mentionRules() {
        let folders = ["DCU", "sql", "final", "research", "BAA1112", "Tax", "Business Analytics"]
            .map { FolderProfile(name: $0, sampleNames: []) }
        func mentioned(_ name: String, _ text: String = "") -> String? {
            SuggestionEngine.mentionedFolder(name: name, text: text, among: folders)?.name
        }
        #expect(mentioned("SQL_assignment.ipynb") == "sql")
        #expect(mentioned("dcu_leaver_form.pdf") == "DCU")
        #expect(mentioned("leaver_form.pdf", "Return to DCU HR") == "DCU")
        #expect(mentioned("grades.xlsx", "Module BAA1112 results") == "BAA1112")
        // Ordinary words in the text say nothing about where a file belongs.
        #expect(mentioned("Resume.pdf", "Skills: SQL, Python. Research assistant, final year") == nil)
        #expect(mentioned("Resume.pdf", "Skills: SQL, Python. Studied at DCU") == "DCU")
        #expect(mentioned("notes.txt", "the dcu bus") == nil)
        #expect(mentioned("Resume.pdf", "MSc in Business Analytics") == nil)   // a title-case name is not a code
        #expect(mentioned("notes.txt", "the DCUX project, syntax") == nil)
        #expect(mentioned("notes.txt", "DCU and BAA1112") == nil)
        #expect(mentioned("sql_vs_tax.txt", "DCU") == nil)
        #expect(mentioned("", "") == nil)
    }

    @Test("A mention found only in the text is at most medium")
    func textMentionIsMedium() async throws {
        let dcu = fixture.root.appendingPathComponent("DCU")
        try FileManager.default.createDirectory(at: dcu, withIntermediateDirectories: false)
        try fixture.write("form.txt", "Staff leaver form. Return to DCU Human Resources before your last day.")
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "Job Applications", confidence: .medium, reason: "") },
                                          confirm: { _, folder in folder.name == "DCU" })
        let suggestion = try #require(try await suggest(with: suggester))
        #expect(suggestion.folderName == "DCU" && suggestion.confidence == .medium)
    }

    @Test("A near-duplicate new name goes to the existing folder")
    func snapping() async throws {
        try fixture.write("x.txt")
        let suggester = ScriptedSuggester({ _, _ in FolderProposal(folder: "SQL_new", confidence: .high, reason: "") },
                                          confirm: { _, _ in true })
        let suggestion = try #require(try await suggest(with: suggester))
        #expect(suggestion.folderName == "sql" && !suggestion.isNewFolder)
    }
}
