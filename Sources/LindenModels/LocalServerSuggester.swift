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

    func chooseExisting(for file: FileSample, among folders: [FolderProfile]) async throws -> FolderChoice {
        let offered = folders.filter { $0.name != SuggestionPrompts.noneOfThese }
        let names = offered.map(\.name)
        let schema = SuggestionSchemas.choiceSchema(names)
        let prompt = SuggestionPrompts.prompt(for: file, existingFolders: offered)
        let raw = try await ask(system: SuggestionPrompts.chooseInstructions, user: prompt,
                                schemaName: "Choice", schema: schema)
        let answer: SuggestionSchemas.ChoiceJSON = try SuggestionSchemas.decodeJSON(raw)
        return FolderChoice(folder: names.contains(answer.folder) ? answer.folder : nil,
                            fileIs: answer.fileIs,
                            kind: answer.kind.flatMap(DocumentKind.init(rawValue:)))
    }

    func confirm(_ file: FileSample, belongsIn folder: FolderProfile) async throws -> Bool? {
        let prompt = SuggestionPrompts.confirmPrompt(for: file, folder: folder)
        let raw = try await ask(system: SuggestionPrompts.confirmInstructions, user: prompt,
                                schemaName: "Verdict", schema: SuggestionSchemas.verdictSchema)
        let answer: SuggestionSchemas.VerdictJSON = try SuggestionSchemas.decodeJSON(raw)
        return answer.fit == "fitsTheFolder"
    }

    func proposeNewFolder(for file: FileSample, existingFolders: [FolderProfile]) async throws -> FolderProposal {
        let prompt = SuggestionPrompts.prompt(for: file, existingFolders: existingFolders)
        let raw = try await ask(system: SuggestionPrompts.newFolderInstructions, user: prompt,
                                schemaName: "NewFolderAnswer", schema: SuggestionSchemas.newFolderSchema)
        let answer: SuggestionSchemas.NewFolderJSON = try SuggestionSchemas.decodeJSON(raw)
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
                "format": SuggestionSchemas.schemaPlaceholder,
                "options": ["temperature": 0],
            ]
            let body = try SuggestionSchemas.requestBody(payload, schema: schema)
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
                        "schema": SuggestionSchemas.schemaPlaceholder,
                    ],
                ],
            ]
            let body = try SuggestionSchemas.requestBody(payload, schema: schema)
            let data = try await client.postJSON(to: baseURL.appendingPathComponent("v1/chat/completions"), body: body)
            guard let response = try? JSONDecoder().decode(OpenAIChatResponse.self, from: data),
                  let content = response.choices.first?.message.content else {
                throw LocalModelClientError.malformedJSON
            }
            return content
        }
    }
}

/// Resolves a `ModelChoice` into a live `FolderSuggester` without ever
/// silently switching to a different model.
public enum ModelFactory {
    public static func resolve(_ choice: ModelChoice) -> ResolvedModel {
        resolve(choice, modelsDirectory: ModelDownloadManager.defaultModelsDirectory())
    }

    static func resolve(_ choice: ModelChoice, modelsDirectory: URL,
                        mlxRuntime: () -> MLXRuntime.Status = { MLXRuntime.prepared }) -> ResolvedModel {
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
        case .lindenModel(let profileID):
            guard let profile = HardwareModelSelector.catalog.first(where: { $0.id == profileID }) else {
                return ResolvedModel(suggester: nil,
                                     unavailableReason: "Unknown Linden model profile: \(profileID).",
                                     profile: .unavailable)
            }
            guard let directory = ModelDownloadManager.verifiedDirectory(for: profileID, in: modelsDirectory) else {
                return ResolvedModel(suggester: nil,
                                     unavailableReason: "Download \(profile.displayName) in Settings before using it.",
                                     profile: .unavailable)
            }
            if case .unavailable(let reason) = mlxRuntime() {
                return ResolvedModel(suggester: nil, unavailableReason: reason, profile: .unavailable)
            }
            return ResolvedModel(suggester: MLXModelSuggester(modelDirectory: directory),
                                 unavailableReason: nil,
                                 profile: profile.capabilities)
        }
    }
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
