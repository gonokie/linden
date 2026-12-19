// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import LindenCore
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
        self.loader = ModelHolder(modelDirectory: modelDirectory)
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

private actor ModelHolder {
    private let modelDirectory: URL
    private var cachedContainer: ModelContainer?
    private var cachedGrammarTokenizer: GrammarTokenizer?

    init(modelDirectory: URL) {
        self.modelDirectory = modelDirectory
    }

    func runGuided(system: String, user: String, jsonSchema: String) async throws -> String {
        let container = try await loadContainerIfNeeded()
        let existingGrammarTokenizer = cachedGrammarTokenizer
        let (output, grammarTokenizer) = try await container.perform { context -> (String, GrammarTokenizer) in
            let tokenizer = context.tokenizer
            let grammarTok: GrammarTokenizer
            if let existing = existingGrammarTokenizer {
                grammarTok = existing
            } else {
                let vocab = TokenizerVocabExtractor.extractForGrammar(from: tokenizer)
                grammarTok = try GrammarTokenizer(
                    vocab: vocab.vocab,
                    vocabType: vocab.vocabType,
                    eosTokenId: Int32(tokenizer.eosTokenId ?? 0)
                )
            }
            let constraint = try GrammarConstraint(
                tokenizer: grammarTok,
                jsonSchema: jsonSchema,
                fastForward: true,
                hostTokenizer: tokenizer
            )
            let userInput = UserInput(
                chat: [.system(system), .user(user)],
                additionalContext: ["enable_thinking": false]
            )
            let lmInput = try await context.processor.prepare(input: userInput)
            var collected = ""
            try GuidedGenerationLoop.run(
                input: lmInput,
                context: context,
                constraint: constraint,
                maxTokens: 200,
                vocabSize: grammarTok.vocabSize
            ) { delta in
                collected += delta
                return true
            }
            return (collected, grammarTok)
        }
        cachedGrammarTokenizer = grammarTokenizer
        return output
    }

    private func loadContainerIfNeeded() async throws -> ModelContainer {
        if let cachedContainer { return cachedContainer }
        guard FileManager.default.fileExists(atPath: modelDirectory.path) else {
            throw MLXModelError.invalidModelDirectory(modelDirectory.path)
        }
        let container = try await LLMModelFactory.shared.loadContainer(
            from: modelDirectory,
            using: #huggingFaceTokenizerLoader()
        )
        cachedContainer = container
        return container
    }
}
