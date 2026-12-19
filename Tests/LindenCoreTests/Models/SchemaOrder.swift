// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The order a model must answer each suggestion schema in: describe the file
/// first, decide last.
enum SchemaOrder {
    static let choice = ["fileIs", "kind", "folder"]
    static let verdict = ["folderTopic", "fileTopic", "fit"]
    static let newFolder = ["fileIs", "folder", "confidence", "reason"]

    /// Whether `keys` appear in this order after the first `"properties":` in `json`.
    static func lists(_ keys: [String], inOrderIn json: String) -> Bool {
        guard let properties = json.range(of: "\"properties\":") else { return false }
        let positions = keys.compactMap { key in
            json.range(of: "\"\(key)\":", range: properties.upperBound..<json.endIndex)?.lowerBound
        }
        return positions.count == keys.count && positions == positions.sorted()
    }
}
