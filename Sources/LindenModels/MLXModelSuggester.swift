// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import LindenCore
import MLX
import MLXGuidedGeneration
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Errors thrown by the in-app on-device MLX runtime (#61).
enum MLXModelError: Error, Equatable, Sendable, LocalizedError {
    case criticalMemoryPressure
    case invalidModelDirectory(String)

    var errorDescription: String? {
        switch self {
        case .criticalMemoryPressure:
            "Your Mac is under heavy memory pressure. Close memory-heavy apps before running the on-device MLX model."
        case .invalidModelDirectory(let path):
            "Verified model files were not found at \(path)."
        }
    }
}

/// On-device `FolderSuggester` backed by Apple Silicon MLX (`mlx-swift-lm`)
/// with hardware-accelerated grammar-constrained JSON (`MLXGuidedGeneration`).
/// Loads strictly offline from a verified Application Support directory.
struct MLXModelSuggester: FolderSuggester, Sendable {
    private let loader: ModelHolder
    private let pressureProvider: @Sendable () -> MemoryPressure

    init(
        modelDirectory: URL,
        pressureProvider: @escaping @Sendable () -> MemoryPressure = HardwareModelSelector.currentMemoryPressure
    ) {
        self.init(loadContainer: {
            guard FileManager.default.fileExists(atPath: modelDirectory.path) else {
                throw MLXModelError.invalidModelDirectory(modelDirectory.path)
            }
            return try await LLMModelFactory.shared.loadContainer(from: modelDirectory,
                                                                  using: #huggingFaceTokenizerLoader())
        }, pressureProvider: pressureProvider)
    }

    /// Runs on any loaded model; tests pass a small in-memory one.
    init(
        loadContainer: @escaping @Sendable () async throws -> ModelContainer,
        pressureProvider: @escaping @Sendable () -> MemoryPressure
    ) {
        self.loader = ModelHolder(loadContainer: loadContainer)
        self.pressureProvider = pressureProvider
    }

    func chooseExisting(for file: FileSample, among folders: [FolderProfile]) async throws -> FolderChoice {
        let offered = folders.filter { $0.name != SuggestionPrompts.noneOfThese }
        let names = offered.map(\.name)
        let schema = try SuggestionSchemas.jsonString(for: SuggestionSchemas.choiceSchema(names))
        let prompt = SuggestionPrompts.prompt(for: file, existingFolders: offered)
        let raw = try await generateJSON(system: SuggestionPrompts.chooseInstructions, user: prompt, schema: schema)
        let answer: SuggestionSchemas.ChoiceJSON = try SuggestionSchemas.decodeJSON(raw)
        return FolderChoice(folder: names.contains(answer.folder) ? answer.folder : nil,
                            fileIs: answer.fileIs,
                            kind: answer.kind.flatMap(DocumentKind.init(rawValue:)))
    }

    func confirm(_ file: FileSample, belongsIn folder: FolderProfile) async throws -> Bool? {
        let schema = try SuggestionSchemas.jsonString(for: SuggestionSchemas.verdictSchema)
        let prompt = SuggestionPrompts.confirmPrompt(for: file, folder: folder)
        let raw = try await generateJSON(system: SuggestionPrompts.confirmInstructions, user: prompt, schema: schema)
        let answer: SuggestionSchemas.VerdictJSON = try SuggestionSchemas.decodeJSON(raw)
        return answer.fit == "fitsTheFolder"
    }

    func proposeNewFolder(for file: FileSample, existingFolders: [FolderProfile]) async throws -> FolderProposal {
        let schema = try SuggestionSchemas.jsonString(for: SuggestionSchemas.newFolderSchema)
        let prompt = SuggestionPrompts.prompt(for: file, existingFolders: existingFolders)
        let raw = try await generateJSON(system: SuggestionPrompts.newFolderInstructions, user: prompt, schema: schema)
        let answer: SuggestionSchemas.NewFolderJSON = try SuggestionSchemas.decodeJSON(raw)
        let confidence = SuggestionConfidence(rawValue: answer.confidence.lowercased()) ?? .low
        return FolderProposal(folder: answer.folder, confidence: confidence, reason: answer.reason)
    }

    private func generateJSON(system: String, user: String, schema: String) async throws -> String {
        if pressureProvider() == .critical {
            throw MLXModelError.criticalMemoryPressure
        }
        return try await loader.runGuided(system: system, user: user, jsonSchema: schema)
    }
}

/// Tokenizer-derived state reused across requests: the grammar vocabulary and
/// the logit biases that keep models from padding JSON with endless
/// whitespace or running out of tokens before closing it.
struct GuidanceTables: @unchecked Sendable {
    let grammarTokenizer: GrammarTokenizer
    let closingBias: MLXArray
    let whitespaceBias: MLXArray
    let whitespaceTokenIDs: Set<Int>

    init(tokenizer: any MLXLMCommon.Tokenizer) throws {
        let vocab = TokenizerVocabExtractor.extractForGrammar(from: tokenizer)
        grammarTokenizer = try GrammarTokenizer(
            vocab: vocab.vocab,
            vocabType: vocab.vocabType,
            eosTokenId: Int32(tokenizer.eosTokenId ?? 0)
        )
        closingBias = ClosingTokenBias.compute(tokenizer: tokenizer, eosTokenId: tokenizer.eosTokenId)
        (whitespaceBias, whitespaceTokenIDs) = WhitespaceTokenBias.compute(tokenizer: tokenizer)
    }

    /// Compiles one schema and sizes its completion reserves the way
    /// mlx-swift-lm's own guided responses do: nudge toward closing the JSON
    /// in the last quarter of the budget, force it near the end. The budget
    /// grows with the schema (long folder names make longer answers), so the
    /// forced close never starts before the model has had room to answer.
    func request(jsonSchema: String, tokenizer: any MLXLMCommon.Tokenizer, minimumTokens: Int) throws -> GuidedRequest {
        let constraint = try GrammarConstraint(tokenizer: grammarTokenizer, jsonSchema: jsonSchema,
                                               fastForward: true, hostTokenizer: tokenizer)
        let structuralReserve = CompletionReserve.estimate(schemaJSON: jsonSchema, tokenizer: tokenizer)
        let maxTokens = max(minimumTokens, structuralReserve * 12)
        return GuidedRequest(constraint: constraint,
                             maxTokens: maxTokens,
                             completionReserve: max(structuralReserve * 3, maxTokens / 4),
                             hardReserve: structuralReserve * 8)
    }
}

struct GuidedRequest {
    let constraint: GrammarConstraint
    let maxTokens: Int
    let completionReserve: Int
    let hardReserve: Int
}

private actor ModelHolder {
    private static let minimumTokens = 200

    private let loadContainer: @Sendable () async throws -> ModelContainer
    private var cachedContainer: ModelContainer?
    private var cachedTables: GuidanceTables?

    init(loadContainer: @escaping @Sendable () async throws -> ModelContainer) {
        self.loadContainer = loadContainer
    }

    func runGuided(system: String, user: String, jsonSchema: String) async throws -> String {
        let container = try await loadContainerIfNeeded()
        let existingTables = cachedTables
        let (output, tables) = try await container.perform { context -> (String, GuidanceTables) in
            let tokenizer = context.tokenizer
            let tables = try existingTables ?? GuidanceTables(tokenizer: tokenizer)
            let request = try tables.request(jsonSchema: jsonSchema, tokenizer: tokenizer, minimumTokens: Self.minimumTokens)
            let userInput = UserInput(
                chat: [.system(system), .user(user)],
                additionalContext: ["enable_thinking": false]
            )
            let lmInput = try await context.processor.prepare(input: userInput)
            var collected = ""
            try GuidedGenerationLoop.run(
                input: lmInput,
                context: context,
                constraint: request.constraint,
                maxTokens: request.maxTokens,
                vocabSize: tables.grammarTokenizer.vocabSize,
                completionReserve: request.completionReserve,
                hardReserve: request.hardReserve,
                closingBias: tables.closingBias,
                whitespaceBias: tables.whitespaceBias,
                whitespaceTokenIDs: tables.whitespaceTokenIDs
            ) { delta in
                collected += delta
                return true
            }
            return (collected, tables)
        }
        cachedTables = tables
        return output
    }

    private func loadContainerIfNeeded() async throws -> ModelContainer {
        if let cachedContainer { return cachedContainer }
        let container = try await loadContainer()
        cachedContainer = container
        return container
    }
}
