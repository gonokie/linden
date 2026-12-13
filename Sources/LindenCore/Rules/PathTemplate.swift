// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum PathTemplateError: Error, Equatable, Sendable {
    case emptySegment
    case unclosedToken
    case unknownToken(String)
    case invalidSegment(String, FolderNameError)
}

/// Expands folder templates such as "Invoices/{year}/{month}" for one file.
///
/// Tokens: {year} {month} {day} {quarter} (from the creation date),
/// {ext} (lowercased extension) and {kind} (e.g. "PDFs").
/// Each resulting segment must pass `FolderName.validate`, so a template can
/// never contain "..", a hidden folder, or an absolute path.
enum PathTemplate {
    static func expand(_ template: String, for file: FileInfo, calendar: Calendar) throws -> [String] {
        var parts = template.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count > 1, parts.last == "" { parts.removeLast() }   // allow "Work/"

        return try parts.map { part in
            guard !part.trimmingCharacters(in: .whitespaces).isEmpty else { throw PathTemplateError.emptySegment }
            let expanded = try expandTokens(in: part, for: file, calendar: calendar)
            do throws(FolderNameError) {
                return try FolderName.validate(expanded)
            } catch {
                throw PathTemplateError.invalidSegment(expanded, error)
            }
        }
    }

    private static func expandTokens(in segment: String, for file: FileInfo, calendar: Calendar) throws -> String {
        var result = ""
        var rest = Substring(segment)
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else { throw PathTemplateError.unclosedToken }
            let token = String(rest[rest.index(after: open)..<close])
            result += try value(of: token, for: file, calendar: calendar)
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }

    private static func value(of token: String, for file: FileInfo, calendar: Calendar) throws -> String {
        let date = calendar.dateComponents([.year, .month, .day], from: file.created)
        switch token {
        case "year": return String(format: "%04d", date.year ?? 0)
        case "month": return String(format: "%02d", date.month ?? 0)
        case "day": return String(format: "%02d", date.day ?? 0)
        case "quarter": return String(((date.month ?? 1) - 1) / 3 + 1)
        case "ext": return file.fileExtension
        case "kind": return FileKind(for: file).folderName
        default: throw PathTemplateError.unknownToken(token)
        }
    }
}
