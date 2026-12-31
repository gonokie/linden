// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

/// What sort of document a file is, picked from a fixed list so that the
/// same kind always gets the same label (a small model calls one CV "CV",
/// the next "Resume", the next "Professional profile").
public enum DocumentKind: String, CaseIterable, Sendable {
    case resume = "CV or resume"
    case coverLetter = "cover letter"
    case jobDescription = "job posting or description"
    case invoice = "invoice or receipt"
    case payslip = "payslip"
    case bankStatement = "bank statement"
    case taxDocument = "tax document"
    case ticket = "ticket, boarding pass or booking"
    case certificate = "certificate"
    case contract = "contract or agreement"
    case form = "form"
    case letter = "letter"
    case lectureMaterial = "lecture or course material"
    case coursework = "assignment or coursework"
    case researchPaper = "research paper or article"
    case book = "book or book chapter"
    case presentation = "presentation"
    case data = "spreadsheet or data"
    case code = "code or software"
    case photo = "photo"
    case screenshot = "screenshot"
    case artwork = "artwork or illustration"
    case other = "something else"

    /// Personal records whose topic is the kind itself, so they belong
    /// together whatever they say (one CV is about data, the next about
    /// security). For course material or articles the topic decides instead.
    public var keepsTogether: Bool { folderName != nil }

    /// Whether later files of this kind follow an earlier one into `folder`.
    /// A CV goes wherever the first CV went. Contracts are about different
    /// matters (a lease, an NDA): they share the kind's own folder, but one
    /// filed in a folder for its topic (Housing) doesn't pull the rest along.
    public func gathers(in folder: String) -> Bool {
        guard keepsTogether else { return false }
        guard self == .contract, let name = folderName else { return true }
        return folder.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// The folder a kind that keeps together gets when no existing folder
    /// fits: named for the kind, not for the first file's topic. Photos and
    /// screenshots too: with no text, their "topic" is a guess from what's
    /// in the picture ("Electronics", "Wood Structures").
    public var folderName: String? {
        switch self {
        case .resume: "CVs"
        case .coverLetter: "Cover Letters"
        case .jobDescription: "Job Descriptions"
        case .invoice: "Invoices"
        case .payslip: "Payslips"
        case .bankStatement: "Bank Statements"
        case .taxDocument: "Tax Documents"
        case .ticket: "Tickets"
        case .certificate: "Certificates"
        case .contract: "Contracts"
        case .photo: "Photos"
        case .screenshot: "Screenshots"
        default: nil
        }
    }
}
