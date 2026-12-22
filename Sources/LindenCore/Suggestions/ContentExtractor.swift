// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import PDFKit
import UniformTypeIdentifiers

/// A short, cleaned excerpt of a file's text for the on-device model.
/// Reads only plain-text files and PDFs, only the beginning, and strips
/// control characters (including terminal escape codes) so the excerpt is
/// plain data. Never logged, never leaves the Mac.
enum ContentExtractor {
    /// Characters of text kept per file.
    static let defaultLimit = 1_500
    private static let maxPDFPages = 3
    /// PDFs larger than this aren't opened, for their text or as scans.
    static let maxPDFBytes: Int64 = 100 * 1024 * 1024

    /// A regular file no larger than `limit`.
    static func isSmallEnough(_ url: URL, limit: Int64) -> Bool {
        guard let info = try? FileInfo.read(url) else { return false }
        return info.type == .regularFile && info.size <= limit
    }

    static func excerpt(of url: URL, limit: Int = defaultLimit) -> String? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        let raw: String?
        if type.conforms(to: .pdf) {
            raw = pdfText(url)
        } else if type.conforms(to: .plainText) || type.conforms(to: .sourceCode) {
            raw = plainText(url, limit: limit)
        } else {
            raw = nil
        }
        guard let raw else { return nil }
        let cleaned = clean(raw, limit: limit)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func plainText(_ url: URL, limit: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // Up to 4 bytes per character in UTF-8; read no more than needed.
        guard let data = try? handle.read(upToCount: limit * 4) else { return nil }
        // Lenient on purpose: the byte limit can split a multi-byte character
        // at the end, and the strict initializer would then drop everything.
        return String(decoding: data, as: UTF8.self)   // swiftlint:disable:this optional_data_string_conversion
    }

    private static func pdfText(_ url: URL) -> String? {
        guard isSmallEnough(url, limit: maxPDFBytes),
              let document = PDFDocument(url: url), !document.isLocked else { return nil }
        let pages = (0..<min(document.pageCount, maxPDFPages)).compactMap { document.page(at: $0)?.string }
        return pages.isEmpty ? nil : pages.joined(separator: "\n")
    }

    /// Drops control characters, collapses runs of spaces and blank lines,
    /// and caps the length.
    static func clean(_ text: String, limit: Int) -> String {
        var result = ""
        var lastWasSpace = false
        var newlines = 0
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                newlines += 1
                if newlines <= 2 { result.unicodeScalars.append(scalar) }
                lastWasSpace = true
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar) && scalar != "\t" { continue }
            if CharacterSet.whitespaces.contains(scalar) {
                if !lastWasSpace { result.append(" ") }
                lastWasSpace = true
                continue
            }
            newlines = 0
            lastWasSpace = false
            result.unicodeScalars.append(scalar)
        }
        return String(result.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }
}
