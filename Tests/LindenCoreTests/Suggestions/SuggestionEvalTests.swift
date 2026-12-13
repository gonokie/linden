// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import LindenCore

/// A realistic Downloads folder with known right answers, used to measure
/// suggestion quality against the real on-device model. Opt-in:
///   LINDEN_LIVE_MODEL_TESTS=1 swift test --filter SuggestionEval
/// Made-up content only; no real personal files.
enum EvalFixture {
    /// Where a file should go: a specific existing folder, or "some new
    /// folder" (any name that isn't one of the existing folders).
    enum Expected: Equatable {
        case existing(String)
        case newFolder
    }

    struct Item {
        let name: String
        let text: String?          // nil: not a format Linden reads (pptx, docx)
        let expected: Expected
        let group: String?         // topic: same topic, same folder; different topics, different new folders
    }

    static let folders: [String: [String: String?]] = [
        "agvance-deploy": ["deploy.sh": "#!/bin/sh\ndocker compose up -d agvance-api",
                           "docker-compose.yml": "services:\n  agvance-api:\n    image: agvance/api:2.3",
                           "README.md": "Deployment scripts for the Agvance API on staging and production."],
        "files_extraction": ["extract_files.py": "import zipfile\n# unpack vendor exports into CSV",
                             "requirements.txt": "pandas==2.2\nopenpyxl==3.1"],
        "sql": ["1_SQL_Intro_Exercise_1.pdf": "SQL exercise 1: SELECT statements on the Customers table.",
                "2_SQL_Select_Exercise_2.pdf": "SQL exercise 2: WHERE, ORDER BY and LIMIT."],
        "DCU": ["1.png": "Dublin City University", "2.png": "DCU Student Card", "3.png": "Semester 1 Timetable"],
        "PROJECT MANAGEMENT FOUNDATIONS": [
            "Week1_Project_Charter.pdf": "Project charter template: scope, stakeholders, milestones.",
            "Stakeholder_Register.xlsx": nil,
        ],
    ]

    static let items: [Item] = [
        Item(name: "1_License to Reside - Alex - Signed.pdf",
             text: "LICENCE TO RESIDE. This agreement is made between the Landlord and the Licensee, Alex Morgan, "
                 + "for the room at 12 Elm Street. The licence fee is 650 per month, payable in advance. Signed by both parties.",
             expected: .newFolder, group: "housing"),
        Item(name: "3_SQL_ERD_Exercise_1.pdf", text: "SQL exercise: draw the entity relationship diagram for a library database.",
             expected: .existing("sql"), group: "sql"),
        Item(name: "4_SQL_Commands_Exercise_3.pdf", text: "SQL commands exercise 3: INSERT, UPDATE and DELETE rows.",
             expected: .existing("sql"), group: "sql"),
        Item(name: "4_SQL_Commands_Exercise_4.docx", text: nil, expected: .existing("sql"), group: "sql"),
        Item(name: "4_SQL_Commands_Exercise_4.pdf", text: "SQL commands exercise 4: GROUP BY and HAVING with aggregate functions.",
             expected: .existing("sql"), group: "sql"),
        Item(name: "5_SQL_Join Clauses_Exercise_5.pdf", text: "SQL exercise 5: INNER JOIN, LEFT JOIN and joining three tables.",
             expected: .existing("sql"), group: "sql"),
        Item(name: "10_Introduction to Python.pdf",
             text: "Introduction to Python. Variables, lists, loops and functions. Your first Python program prints Hello World.",
             expected: .newFolder, group: "python"),
        Item(name: "Senior Data Analyst - Job Description.pdf",
             text: "Job posting: Senior Data Analyst. Responsibilities include operational reporting "
                 + "and stakeholder management. Apply by 30 June.",
             expected: .newFolder, group: "job"),
        Item(name: "Alex Morgan Lee - CV.pdf",
             text: "Alex Morgan Lee. Curriculum Vitae. Experience: data analyst at Acme, 2021 to 2025. Skills: SQL, Python, Tableau. "
                 + "Education: MSc Management.",
             expected: .newFolder, group: "resume"),
        Item(name: "Alex - Resume.pdf",
             text: "Alex Lee, resume. Summary: analyst with four years of experience. Work history and education.",
             expected: .newFolder, group: "resume"),
        Item(name: "MNA1129_Individual_Assignment_Alex_Morgan_Lee.pdf",
             text: "Dublin City University. MNA1129 Strategic Management. Individual assignment submitted by Alex Morgan Lee.",
             expected: .existing("DCU"), group: "dcu"),
        Item(name: "ALEX MORGAN LEE XDB2VJ 09JUN 0900 DUB.pdf",
             text: "Boarding pass. Passenger LEE/ALEX MORGAN. Flight from Dublin to London, 9 June, 09:00. Booking reference XDB2VJ.",
             expected: .newFolder, group: "travel"),
        Item(name: "Alex Lee - TRL NDA.docx", text: nil, expected: .newFolder, group: "nda"),
        Item(name: "0000314873.pdf",
             text: "Job description: Business Analyst. Gather requirements, write user stories, work with stakeholders.",
             expected: .newFolder, group: "job"),
        Item(name: "leaver_form.pdf",
             text: "Staff and student leaver form. Please return your ID card and complete this form with DCU Registry "
                 + "before your final day.",
             expected: .existing("DCU"), group: "dcu"),
        Item(name: "IMG_2041.png", text: "Boarding Pass Dublin to London", expected: .newFolder, group: "travel"),
        Item(name: "Project Risk Register - Week 3.pdf",
             text: "Week 3 assignment: build a risk register for the course project, with likelihood, impact and owner.",
             expected: .existing("PROJECT MANAGEMENT FOUNDATIONS"), group: "pm"),
    ]

    /// Broad, user-named categories (#48, #49): a file fits a category
    /// without being about the same thing as the files already there.
    static let categoryFolders: [String: [String: String?]] = [
        "Travel": ["Lisbon hotel confirmation.pdf": "Hotel Alfama. Booking confirmation 48213. Check-in 12 May, 3 nights.",
                   "Train tickets Porto.pdf": "Comboios de Portugal. Lisboa Santa Apolonia to Porto Campanha, 2 adults."],
        "Recipes": ["Shakshuka.pdf": "Shakshuka. 6 eggs, 2 cans tomatoes, 1 red pepper, cumin, paprika. Simmer 10 minutes.",
                    "Sourdough starter.pdf": "Sourdough starter. Equal parts flour and water, feed daily for a week."],
        "Home Renovation": ["Kitchen quote.pdf": "Quote for kitchen worktops and cabinets. Oak finish. Installation included.",
                            "Paint colours.pdf": "Paint colours: living room Sage Mist, hallway Warm Linen, bedroom Dusk Blue."],
    ]

    static let categoryItems: [Item] = [
        Item(name: "boarding-pass-LIS-OPO.pdf", text: "Boarding pass. Flight TP1944 Lisbon to Porto. Seat 14C. Gate closes 07:40.",
             expected: .existing("Travel"), group: "travel"),
        Item(name: "porto-walking-tour.pdf",
             text: "Walking tour of Porto: Ribeira, Livraria Lello, Clerigos Tower, Dom Luis I bridge.",
             expected: .existing("Travel"), group: "travel"),
        Item(name: "banana-bread.pdf",
             text: "Banana bread. 3 ripe bananas, 250 g flour, 100 g butter, 2 eggs. Bake 55 minutes at 180 C.",
             expected: .existing("Recipes"), group: "recipes"),
        Item(name: "tile-samples-bathroom.pdf",
             text: "Bathroom tile samples: terracotta hexagon, white metro, green zellige. Prices per square metre.",
             expected: .existing("Home Renovation"), group: "renovation"),
        Item(name: "electrician-estimate.pdf", text: "Estimate: rewire kitchen sockets and add under-cabinet lights.",
             expected: .existing("Home Renovation"), group: "renovation"),
        Item(name: "Car insurance renewal.pdf",
             text: "Motor insurance renewal notice. Policy MX-55120. Premium due 1 July. Third party, fire and theft.",
             expected: .newFolder, group: "insurance"),
    ]

    static func build(in root: URL, folders: [String: [String: String?]] = folders, items: [Item] = items) throws {
        let fileManager = FileManager.default
        for (folder, files) in folders {
            let url = root.appendingPathComponent(folder, isDirectory: true)
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
            for (name, text) in files { try write(name: name, text: text, in: url) }
        }
        for item in items { try write(name: item.name, text: item.text, in: root) }
        // Like the real folder: DCU holds screenshots with no download record,
        // so the site signal can't help and the files' contents must.
    }

    static func write(name: String, text: String?, in folder: URL) throws {
        let url = folder.appendingPathComponent(name)
        if name.hasSuffix(".png"), let text {
            try writePNG(try textImage(text), to: url)
        } else if name.hasSuffix(".pdf"), let text {
            try writePDF(text: text, to: url)
        } else {
            try Data((text ?? "binary office file placeholder").utf8).write(to: url)
        }
    }

    static func writePDF(text: String, to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(NSAttributedString(string: text)),
                                             CFRange(location: 0, length: 0),
                                             CGPath(rect: CGRect(x: 40, y: 40, width: 532, height: 712), transform: nil), nil)
        CTFrameDraw(frame, context)
        context.endPDFPage()
        context.closePDF()
    }

    struct Score: CustomStringConvertible {
        var correct = 0
        var total = 0
        var wrongButHigh = 0
        /// Each topic lands in one folder, and no two topics share a folder.
        var groupConsistent = true
        var lines: [String] = []

        var description: String {
            (lines + ["", "correct \(correct)/\(total), wrong-but-high \(wrongButHigh), "
                      + "topics consistent: \(groupConsistent)"]).joined(separator: "\n")
        }
    }

    static func score(_ result: SuggestionResult, items: [Item] = items) -> Score {
        var score = Score()
        var groupFolders: [String: Set<String>] = [:]
        for item in items {
            score.total += 1
            guard let suggestion = result.suggestions.first(where: { $0.source.lastPathComponent == item.name }) else {
                score.lines.append("✘ \(item.name): no suggestion")
                continue
            }
            let isCorrect = switch item.expected {
            case .existing(let folder): suggestion.folderName == folder
            case .newFolder: suggestion.isNewFolder
            }
            if isCorrect { score.correct += 1 } else if suggestion.confidence == .high { score.wrongButHigh += 1 }
            if let group = item.group { groupFolders[group, default: []].insert(suggestion.folderName) }
            score.lines.append("\(isCorrect ? "✔" : "✘") \(item.name) → \(suggestion.folderName)"
                               + "\(suggestion.isNewFolder ? " (new)" : "") [\(suggestion.confidence.rawValue)]")
        }
        let eachTopicOneFolder = groupFolders.values.allSatisfy { $0.count == 1 }
        let folders = groupFolders.values.flatMap(\.self)
        score.groupConsistent = eachTopicOneFolder && Set(folders).count == folders.count
        return score
    }
}

@Suite("Suggestion quality against the real on-device model", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["LINDEN_LIVE_MODEL_TESTS"] == "1"
                && AppleIntelligenceSuggester.availability == .available))
struct SuggestionEvalTests {
    @Test("Realistic Downloads folder", .timeLimit(.minutes(5)))
    func downloads() async throws {
        let tmp = try TempDir()
        let root = tmp.url.resolvingSymlinksInPath().appendingPathComponent("Downloads", isDirectory: true)
        try EvalFixture.build(in: root)
        let clock = ContinuousClock()
        let engine = SuggestionEngine(suggester: AppleIntelligenceSuggester(), index: try SuggestionIndex.inMemory())
        let start = clock.now
        let result = try await engine.suggest(root: root, rules: [])
        let firstRun = clock.now - start
        let again = clock.now
        let second = try await engine.suggest(root: root, rules: [])
        let score = EvalFixture.score(result)
        print("\n=== Suggestion eval ===\n\(score)\ntook \(firstRun) for \(score.total) files; "
              + "again with the index: \(clock.now - again), asked \(second.asked)\n")
        #expect(second.asked == 0)
        #expect(second.suggestions.map(\.folderName) == result.suggestions.map(\.folderName))
        // Quality bars. Baseline before the staged pipeline: 3-6/9 correct,
        // series split across folders. "Introduction to Python" vs a folder of
        // Python scripts is genuinely ambiguous and sometimes goes there.
        #expect(score.groupConsistent)
        #expect(score.wrongButHigh <= 1)
        #expect(score.correct >= score.total - 1)
    }

    @Test("Broad categories: existing folders that fit are used", .timeLimit(.minutes(5)))
    func categories() async throws {
        let tmp = try TempDir()
        let root = tmp.url.resolvingSymlinksInPath().appendingPathComponent("Downloads", isDirectory: true)
        try EvalFixture.build(in: root, folders: EvalFixture.categoryFolders, items: EvalFixture.categoryItems)
        let engine = SuggestionEngine(suggester: AppleIntelligenceSuggester(), index: try SuggestionIndex.inMemory())
        let score = EvalFixture.score(try await engine.suggest(root: root, rules: []), items: EvalFixture.categoryItems)
        print("\n=== Category eval ===\n\(score)\n")
        #expect(score.groupConsistent)
        #expect(score.wrongButHigh == 0)
        #expect(score.correct >= score.total - 1)
    }
}
