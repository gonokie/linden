// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import MLX
import MLXLMCommon
import MLXNN
import Synchronization
import Testing
@testable import LindenCore
@testable import LindenModels

/// A character-level tokenizer: one token per printable ASCII character and
/// JSON whitespace, plus an end-of-sequence token. Enough for the grammar and
/// bias tables without loading a model.
private struct CharacterTokenizer: MLXLMCommon.Tokenizer {
    static let eos = "</s>"
    let tokens: [String] = ["\t", "\n", " "] + (33...126).map { String(UnicodeScalar(UInt8($0))) } + [eos]

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        text.compactMap { convertTokenToId(String($0)) }
    }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        tokenIds.compactMap(convertIdToToken).filter { !skipSpecialTokens || $0 != Self.eos }.joined()
    }
    func convertTokenToId(_ token: String) -> Int? { tokens.firstIndex(of: token) }
    func convertIdToToken(_ id: Int) -> String? { tokens.indices.contains(id) ? tokens[id] : nil }
    var bosToken: String? { nil }
    var eosToken: String? { Self.eos }
    var unknownToken: String? { nil }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] { [] }
}

private struct FixedPromptProcessor: UserInputProcessor {
    func prepare(input: UserInput) async throws -> LMInput { LMInput(tokens: MLXArray([Int32(1), 2, 3])) }
}

/// Always prefers end-of-sequence, then the lowest token ids. The grammar decides
/// what is allowed, so every answer is still valid JSON.
private final class PreferLowTokensModel: Module, LanguageModel {
    let vocabularySize: Int
    let eos: Int

    init(vocabularySize: Int, eos: Int) {
        self.vocabularySize = vocabularySize
        self.eos = eos
    }

    func prepare(_ input: LMInput, cache: [KVCache], state: LMOutput.State?,
                 prefill: PrefillParameters) throws -> PrepareResult { .tokens(input.text) }

    func newCache(parameters: GenerateParameters?) throws -> [KVCache] { [] }

    func callAsFunction(_ input: LMInput.Text, cache: [KVCache]?, state: LMOutput.State?) -> LMOutput {
        let count = input.tokens.size
        var row = (0..<vocabularySize).map { -Float($0) / 1000 }
        row[eos] = 20
        return LMOutput(logits: MLXArray(Array(repeating: row, count: count).flatMap { $0 })
            .reshaped(1, count, vocabularySize))
    }
}

/// Whether the address sanitizer's runtime is loaded into this test run.
private let addressSanitizerIsActive = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__asan_init") != nil

/// MLX needs its GPU shaders even to make an array; without them (a plain
/// SwiftPM build) these tests are skipped rather than stopping the run.
/// They're also skipped under the address sanitizer: xgrammar, vendored in
/// mlx-swift-lm 3.33.0, reads a queue element after popping it
/// (GrammarFSMHasherImpl::HashFsm), which ASan stops on. Upstream xgrammar has
/// fixed it; the normal, coverage and thread-sanitizer runs still cover this.
/// Remove once mlx-swift-lm ships the fix: #124.
@Suite("Guided generation setup: grammar, whitespace suppression, and completion reserves",
       .enabled(if: MLXRuntime.prepared == .available && !addressSanitizerIsActive))
struct GuidanceTablesTests {
    private let tokenizer = CharacterTokenizer()

    @Test("Tables cover the whole vocabulary and mark exactly the whitespace tokens")
    func tablesClassifyWhitespace() throws {
        let tables = try GuidanceTables(tokenizer: tokenizer)
        #expect(tables.grammarTokenizer.vocabSize == tokenizer.tokens.count)
        #expect(tables.whitespaceTokenIDs == [0, 1, 2])
    }

    @Test("Every suggestion schema compiles, with reserves that leave room to answer before forcing a close")
    func requestsCompileForEverySchema() throws {
        let tables = try GuidanceTables(tokenizer: tokenizer)
        for schema in [SuggestionSchemas.choiceSchema(["Travel", "Recipes"]),
                       SuggestionSchemas.verdictSchema,
                       SuggestionSchemas.newFolderSchema] {
            let request = try tables.request(jsonSchema: SuggestionSchemas.jsonString(for: schema),
                                             tokenizer: tokenizer, minimumTokens: 200)
            #expect(request.maxTokens >= 200)
            #expect(request.hardReserve > 0)
            #expect(request.completionReserve >= request.maxTokens / 4)
            #expect(request.completionReserve < request.maxTokens)
            #expect(request.hardReserve < request.maxTokens * 3 / 4)
        }
    }

    @Test("The suggester answers every question with valid JSON from a loaded model")
    func suggesterRunsGuidedGenerationEndToEnd() async throws {
        let tokenizer = tokenizer
        let calls = Mutex(0)
        let suggester = MLXModelSuggester(loadContainer: {
            calls.withLock { $0 += 1 }
            let model = PreferLowTokensModel(vocabularySize: tokenizer.tokens.count,
                                             eos: tokenizer.tokens.count - 1)
            return ModelContainer(context: ModelContext(configuration: ModelConfiguration(id: "prefer-low"),
                                                        model: model, processor: FixedPromptProcessor(),
                                                        tokenizer: tokenizer))
        }, pressureProvider: { .normal })
        let sample = FileSample(name: "flight.pdf", kind: .pdf, size: 10, created: .now, excerpt: "Boarding pass")
        let travel = FolderProfile(name: "Travel", sampleNames: ["trip.pdf"], contentHints: [])

        try await Device.withDefaultDevice(.cpu) {
            let choice = try await suggester.chooseExisting(for: sample, among: [travel])
            #expect(choice.folder == nil || choice.folder == "Travel")
            _ = try await suggester.confirm(sample, belongsIn: travel)
            let proposal = try await suggester.proposeNewFolder(for: sample, existingFolders: [travel])
            #expect(SuggestionConfidence.allCases.contains(proposal.confidence))
        }
        #expect(calls.withLock { $0 } == 1)
    }
}
