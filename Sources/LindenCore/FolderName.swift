// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum FolderNameError: Error, Equatable, Sendable {
    case empty
    case tooLong
    case pathSeparator
    case traversal
    case hidden
    case homeReference
    case invalidCharacter
}

/// Validates a single folder name that Linden is about to create or use.
///
/// Every name from an untrusted source (the on-device model, which reads file
/// contents that may try to steer it, or imported rules) goes through here
/// before it reaches the file system. The result is exactly one path
/// component: no separators, no `.`/`..`, nothing hidden, no characters that
/// could disguise what the name says.
enum FolderName {
    /// Characters (grapheme clusters). Short enough to read in Finder.
    static let maxLength = 64
    /// APFS limit for one name, in UTF-8 bytes.
    static let maxBytes = 255

    /// Unicode bidirectional controls: they can make `invoice‮fdp.exe` display
    /// as `invoiceexe.pdf`. Not needed in a folder name.
    private static let bidiControls: Set<Unicode.Scalar> = [
        "\u{061C}", "\u{200E}", "\u{200F}",
        "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
        "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",
    ]

    /// Returns the cleaned name (NFC-normalized, trimmed) or throws.
    static func validate(_ raw: String) throws(FolderNameError) -> String {
        let name = raw.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !name.isEmpty else { throw .empty }
        guard name.count <= maxLength, name.utf8.count <= maxBytes else { throw .tooLong }

        for scalar in name.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || bidiControls.contains(scalar) {
                throw .invalidCharacter
            }
        }
        // "/" separates paths, ":" is the classic Mac separator Finder still
        // maps to "/", and "\" is a separator for anything Windows-shaped.
        guard !name.contains(where: { $0 == "/" || $0 == ":" || $0 == "\\" }) else { throw .pathSeparator }
        guard name != ".", name != ".." else { throw .traversal }
        guard !name.hasPrefix(".") else { throw .hidden }
        guard !name.hasPrefix("~") else { throw .homeReference }

        return name
    }
}
