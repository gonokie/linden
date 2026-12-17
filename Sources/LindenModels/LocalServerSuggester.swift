// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import LindenCore

/// Folder suggestions from a user-supplied local model server (Ollama,
/// LM Studio, or any OpenAI-compatible server on loopback).
///
/// Every answer is treated as untrusted and validated by `SuggestionEngine`
/// (`FolderName`, `PathConfinement`) before it can affect the file system.
struct LocalServerSuggester: FolderSuggester, Sendable {
    let config: LocalModelConfig
    private let baseURL: URL
    private let client: LocalModelClient

    init(config: LocalModelConfig, client: LocalModelClient = LocalModelClient()) throws {
        let modelName = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelName.isEmpty else {
            throw LocalModelClientError.serverUnreachable("no model selected")
        }
        do {
            baseURL = try LoopbackURL.validate(config.baseURL)
        } catch {
            throw LocalModelClientError.invalidURL(error)
        }
        self.config = LocalModelConfig(serverKind: config.serverKind, baseURL: baseURL.absoluteString, modelName: modelName)
        self.client = client
    }

    public func chooseExisting(for file: FileSample, among folders: [FolderProfile]) async throws -> FolderChoice {
        let offered = folders.filter { $0.name != SuggestionPrompts.noneOfThese }
        let names = offered.map(\.name)
        let schema = Self.choiceSchema(names)
        let prompt = SuggestionPrompts.prompt(for: file, existingFolders: offered)
        let raw = try await ask(system: SuggestionPrompts.chooseInstructions, user: prompt,
                                schemaName: "Choice", schema: schema)
        let answer: ChoiceJSON = try Self.decodeJSON(raw)
        return FolderChoice(folder: names.contains(answer.folder) ? answer.folder : nil,
                            fileIs: answer.fileIs,
                            kind: answer.kind.flatMap(DocumentKind.init(rawValue:)))
    }

    public func confirm(_ file: FileSample, belongsIn folder: FolderProfile) async throws -> Bool? {
        let prompt = SuggestionPrompts.confirmPrompt(for: file, folder: folder)
        let raw = try await ask(system: SuggestionPrompts.confirmInstructions, user: prompt,
                                schemaName: "Verdict", schema: Self.verdictSchema)
        let answer: VerdictJSON = try Self.decodeJSON(raw)
        return answer.fit == "fitsTheFolder"
    }

    public func proposeNewFolder(for file: FileSample, existingFolders: [FolderProfile]) async throws -> FolderProposal {
        let prompt = SuggestionPrompts.prompt(for: file, existingFolders: existingFolders)
        let raw = try await ask(system: SuggestionPrompts.newFolderInstructions, user: prompt,
                                schemaName: "NewFolderAnswer", schema: Self.newFolderSchema)
        let answer: NewFolderJSON = try Self.decodeJSON(raw)
        let confidence = SuggestionConfidence(rawValue: answer.confidence.lowercased()) ?? .low
        return FolderProposal(folder: answer.folder, confidence: confidence, reason: answer.reason)
    }

    private func ask(system: String, user: String, schemaName: String, schema: [String: Any]) async throws -> String {
        let messages: [[String: String]] = [
            ["role": "system", "content": system],
            ["role": "user", "content": user],
        ]
        switch config.serverKind {
        case .ollama:
            let payload: [String: Any] = [
                "model": config.modelName,
                "messages": messages,
                "stream": false,
                "format": schema,
                "options": ["temperature": 0],
            ]
            let body = try JSONSerialization.data(withJSONObject: payload)
            let data = try await client.postJSON(to: baseURL.appendingPathComponent("api/chat"), body: body)
            guard let response = try? JSONDecoder().decode(OllamaChatResponse.self, from: data) else {
                throw LocalModelClientError.malformedJSON
            }
            return response.message.content
        case .openAICompatible:
            let payload: [String: Any] = [
                "model": config.modelName,
                "messages": messages,
                "temperature": 0,
                "response_format": [
                    "type": "json_schema",
                    "json_schema": [
                        "name": schemaName,
                        "strict": true,
                        "schema": schema,
                    ],
                ],
            ]
            let body = try JSONSerialization.data(withJSONObject: payload)
            let data = try await client.postJSON(to: baseURL.appendingPathComponent("v1/chat/completions"), body: body)
            guard let response = try? JSONDecoder().decode(OpenAIChatResponse.self, from: data),
                  let content = response.choices.first?.message.content else {
                throw LocalModelClientError.malformedJSON
            }
            return content
        }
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

    private static func choiceSchema(_ names: [String]) -> [String: Any] {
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

    private static var verdictSchema: [String: Any] {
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

    private static var newFolderSchema: [String: Any] {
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
}

/// Resolves a `ModelChoice` into a live `FolderSuggester` without ever
/// silently switching to a different model.
public enum ModelFactory {
    public static func resolve(_ choice: ModelChoice) -> ResolvedModel {
        switch choice {
        case .appleIntelligence:
            switch AppleIntelligenceSuggester.availability {
            case .available:
                return ResolvedModel(suggester: AppleIntelligenceSuggester(), unavailableReason: nil, profile: .appleIntelligence)
            case .unavailable(let reason):
                return ResolvedModel(suggester: nil, unavailableReason: reason, profile: .unavailable)
            }
        case .localModel(let config):
            let trimmed = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return ResolvedModel(suggester: nil,
                                     unavailableReason: "Choose a model in Settings to use \(config.serverKind.title).",
                                     profile: .unavailable)
            }
            do {
                return ResolvedModel(suggester: try LocalServerSuggester(config: config),
                                     unavailableReason: nil, profile: .untestedLocal)
            } catch {
                return ResolvedModel(suggester: nil, unavailableReason: error.localizedDescription, profile: .unavailable)
            }
        }
    }
}

private struct ChoiceJSON: Decodable {
    let fileIs: String
    let kind: String?
    let folder: String
}

private struct VerdictJSON: Decodable {
    let fit: String
}

private struct NewFolderJSON: Decodable {
    let folder: String
    let confidence: String
    let reason: String
}

private struct OllamaChatResponse: Decodable {
    struct Message: Decodable { let content: String }
    let message: Message
}

private struct OpenAIChatMessage: Decodable {
    let content: String
}

private struct OpenAIChatResponse: Decodable {
    struct Choice: Decodable { let message: OpenAIChatMessage }
    let choices: [Choice]
}
