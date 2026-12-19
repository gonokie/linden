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

    /// Serializes a top-level object schema with its `properties` in `required`
    /// order. Grammar-constrained decoding emits fields in the order the schema
    /// lists them, and each schema is written so the model describes the file
    /// before it decides; sorted keys would make it decide first.
    static func jsonString(for schema: [String: Any]) throws -> String {
        let required = schema["required"] as? [String] ?? []
        let members = try schema.keys.sorted().map { key in
            let value = schema[key] ?? NSNull()
            guard key == "properties", let properties = value as? [String: Any] else {
                return try "\(fragment(key)):\(fragment(value))"
            }
            let order = required.filter { properties[$0] != nil }
                + properties.keys.sorted().filter { !required.contains($0) }
            let fields = try order.map { try "\(fragment($0)):\(fragment(properties[$0] ?? NSNull()))" }
            return "\(try fragment(key)):{\(fields.joined(separator: ","))}"
        }
        return "{\(members.joined(separator: ","))}"
    }

    /// Stands in for the schema inside a request payload until `requestBody`
    /// swaps in the ordered schema text.
    static let schemaPlaceholder = "linden-schema-placeholder-7f3c"

    /// Serializes a request payload whose `schemaPlaceholder` value becomes
    /// `schema`, written in answer order by `jsonString(for:)`. Plain
    /// dictionary serialization would not keep that order.
    static func requestBody(_ payload: [String: Any], schema: [String: Any]) throws -> Data {
        let text = try fragment(payload)
        let quoted = try fragment(schemaPlaceholder)
        guard text.components(separatedBy: quoted).count == 2 else {
            throw LocalModelClientError.malformedJSON
        }
        return Data(text.replacingOccurrences(of: quoted, with: try jsonString(for: schema)).utf8)
    }

    private static func fragment(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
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
