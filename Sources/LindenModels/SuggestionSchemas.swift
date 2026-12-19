// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import LindenCore

/// Shared JSON schemas and response decoding used by both local loopback
/// servers (`LocalServerSuggester`) and the in-app MLX runtime (`MLXModelSuggester`).
enum SuggestionSchemas {
    struct ChoiceJSON: Decodable {
        let fileIs: String
        let kind: String?
        let folder: String
    }

    struct VerdictJSON: Decodable {
        let fit: String
    }

    struct NewFolderJSON: Decodable {
        let folder: String
        let confidence: String
        let reason: String
    }

    static func choiceSchema(_ names: [String]) -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "required": ["fileIs", "kind", "folder"],
            "properties": [
                "fileIs": ["type": "string", "description": "In a few words, what this file is"],
                "kind": ["type": "string", "enum": DocumentKind.allCases.map(\.rawValue)],
                "folder": ["type": "string", "enum": names + [SuggestionPrompts.noneOfThese]],
            ],
        ]
    }

    static var verdictSchema: [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "required": ["folderTopic", "fileTopic", "fit"],
            "properties": [
                "folderTopic": ["type": "string"],
                "fileTopic": ["type": "string"],
                "fit": ["type": "string", "enum": ["fitsTheFolder", "belongsSomewhereElse"]],
            ],
        ]
    }

    static var newFolderSchema: [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "required": ["fileIs", "folder", "confidence", "reason"],
            "properties": [
                "fileIs": ["type": "string"],
                "folder": ["type": "string"],
                "confidence": ["type": "string", "enum": ["low", "medium", "high"]],
                "reason": ["type": "string"],
            ],
        ]
    }

    static func jsonString(for schema: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw LocalModelClientError.malformedJSON
        }
        return text
    }

    static func decodeJSON<T: Decodable>(_ text: String) throws -> T {
        let cleaned = stripCodeFence(text)
        guard let data = cleaned.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            throw LocalModelClientError.malformedJSON
        }
        return decoded
    }

    private static func stripCodeFence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        if !lines.isEmpty { lines.removeFirst() }
        if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
