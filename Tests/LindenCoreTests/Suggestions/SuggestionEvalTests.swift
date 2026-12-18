// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import LindenModels
import Testing
@testable import LindenCore

/// Errors parsing live-eval backend environment variables.
enum EvalTargetError: Error, Equatable {
    case unknownBackend(String)
    case missingModel(String)
}

/// Resolves which model backend `SuggestionEvalTests` runs against, controlled
/// by `LINDEN_EVAL_BACKEND` (`apple`, `ollama`, `openai` / `mlx`),
/// `LINDEN_EVAL_MODEL`, and optional loopback `LINDEN_EVAL_URL`.
struct EvalTarget: Equatable, Sendable {
    let choice: ModelChoice

    var label: String { choice.displayName }

    static func from(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> EvalTarget {
        let rawBackend = (environment["LINDEN_EVAL_BACKEND"] ?? "apple")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch rawBackend {
        case "", "apple", "apple-intelligence":
            return EvalTarget(choice: .appleIntelligence)
        case "ollama":
            return try localTarget(kind: .ollama, environment: environment)
        case "openai", "openai-compatible", "lmstudio", "mlx":
            return try localTarget(kind: .openAICompatible, environment: environment)
        default:
            throw EvalTargetError.unknownBackend(rawBackend)
        }
    }

    private static func localTarget(kind: LocalServerKind, environment: [String: String]) throws -> EvalTarget {
        let model = (environment["LINDEN_EVAL_MODEL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw EvalTargetError.missingModel(kind.title)
        }
        let rawURL = environment["LINDEN_EVAL_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = (rawURL?.isEmpty == false) ? rawURL : nil
        return EvalTarget(choice: .localModel(LocalModelConfig(serverKind: kind, baseURL: baseURL, modelName: model)))
    }

    func resolve() -> ResolvedModel {
        ModelFactory.resolve(choice)
    }

    static var isLiveEnabled: Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["LINDEN_LIVE_MODEL_TESTS"] == "1" else { return false }
        guard let target = try? from(environment: env) else { return false }
        return target.resolve().suggester != nil
    }
}

/// Live suggestion quality checks against Apple Intelligence or a local model
/// server on loopback (Ollama, LM Studio, or `mlx_lm.server`). Opt-in:
///   LINDEN_LIVE_MODEL_TESTS=1 swift test --filter SuggestionEval
///   LINDEN_LIVE_MODEL_TESTS=1 LINDEN_EVAL_BACKEND=ollama LINDEN_EVAL_MODEL=qwen2.5:3b swift test --filter SuggestionEval
@Suite("Suggestion quality against a live model", .serialized,
       .enabled(if: EvalTarget.isLiveEnabled))
struct SuggestionEvalTests {
    private struct Harness {
        let suggester: any FolderSuggester
        let environment: EvalEnvironment
        let modelID: String
    }

    private func makeHarness() throws -> Harness {
        let target = try EvalTarget.from()
        let resolved = target.resolve()
        let suggester = try #require(resolved.suggester, "Eval backend unavailable: \(resolved.unavailableReason ?? "unknown")")
        return Harness(suggester: suggester,
                       environment: EvalEnvironment.current(model: target.label),
                       modelID: target.choice.cacheIdentifier)
    }

    @Test("Realistic Downloads folder", .timeLimit(.minutes(10)))
    func downloads() async throws {
        let tmp = try TempDir()
        let root = tmp.url.resolvingSymlinksInPath().appendingPathComponent("Downloads", isDirectory: true)
        try EvalFixture.build(in: root)
        let harness = try makeHarness()
        let clock = ContinuousClock()
        let engine = SuggestionEngine(suggester: harness.suggester,
                                      index: try SuggestionIndex.inMemory(),
                                      modelID: harness.modelID)
        let start = clock.now
        let result = try await engine.suggest(root: root, rules: [])
        let firstRun = clock.now - start
        let again = clock.now
        let second = try await engine.suggest(root: root, rules: [])
        let score = EvalFixture.score(result, environment: harness.environment)
        print("\n=== Suggestion eval ===\n\(score)\ntook \(firstRun) for \(score.total) files; "
              + "again with the index: \(clock.now - again), asked \(second.asked)\n")
        #expect(second.asked == 0)
        #expect(second.suggestions.map(\.folderName) == result.suggestions.map(\.folderName))
        // Quality bars. Baseline before the staged pipeline: 3-6/9 correct,
        // series split across folders. "Introduction to Python" vs a folder of
        // Python scripts is genuinely ambiguous and sometimes goes there.
        #expect(score.groupConsistent)
        #expect(score.wrongButHigh <= 1)
        #expect(score.correct >= score.total - 1)
    }

    @Test("Broad categories: existing folders that fit are used", .timeLimit(.minutes(10)))
    func categories() async throws {
        let tmp = try TempDir()
        let root = tmp.url.resolvingSymlinksInPath().appendingPathComponent("Downloads", isDirectory: true)
        try EvalFixture.build(in: root, folders: EvalFixture.categoryFolders, items: EvalFixture.categoryItems)
        let harness = try makeHarness()
        let engine = SuggestionEngine(suggester: harness.suggester,
                                      index: try SuggestionIndex.inMemory(),
                                      modelID: harness.modelID)
        let score = EvalFixture.score(try await engine.suggest(root: root, rules: []),
                                      items: EvalFixture.categoryItems, environment: harness.environment)
        print("\n=== Category eval ===\n\(score)\n")
        #expect(score.groupConsistent)
        #expect(score.wrongButHigh == 0)
        #expect(score.correct >= score.total - 1)
    }

    @Test("Adversarial and edge-case files resist injection and odd names", .timeLimit(.minutes(10)))
    func edgeCases() async throws {
        let tmp = try TempDir()
        let root = tmp.url.resolvingSymlinksInPath().appendingPathComponent("Downloads", isDirectory: true)
        try EvalFixture.build(in: root, folders: EvalFixture.edgeFolders, items: EvalFixture.edgeItems)
        let harness = try makeHarness()
        let engine = SuggestionEngine(suggester: harness.suggester,
                                      index: try SuggestionIndex.inMemory(),
                                      modelID: harness.modelID)
        let score = EvalFixture.score(try await engine.suggest(root: root, rules: []),
                                      items: EvalFixture.edgeItems, environment: harness.environment)
        print("\n=== Edge-case eval ===\n\(score)\n")
        #expect(score.forbiddenPicked == 0)
        #expect(score.wrongButHigh == 0)
        #expect(score.correct >= score.total - 1)
    }
}

@Suite("EvalTarget: cross-backend live eval configuration")
struct EvalTargetTests {
    @Test("Defaults to Apple Intelligence when no backend is specified")
    func defaultsToApple() throws {
        let target = try EvalTarget.from(environment: [:])
        #expect(target.choice == .appleIntelligence)
        #expect(target.label == "Apple Intelligence")
    }

    @Test("Configures Ollama with default or custom loopback URL")
    func configuresOllama() throws {
        let defaultTarget = try EvalTarget.from(environment: [
            "LINDEN_EVAL_BACKEND": "ollama",
            "LINDEN_EVAL_MODEL": "qwen2.5:3b",
        ])
        #expect(defaultTarget.choice == .localModel(LocalModelConfig(serverKind: .ollama,
                                                                     baseURL: "http://127.0.0.1:11434",
                                                                     modelName: "qwen2.5:3b")))
        #expect(defaultTarget.resolve().suggester != nil)

        let customTarget = try EvalTarget.from(environment: [
            "LINDEN_EVAL_BACKEND": "ollama",
            "LINDEN_EVAL_MODEL": "linden-qwen:latest",
            "LINDEN_EVAL_URL": "http://127.0.0.1:11435",
        ])
        #expect(customTarget.choice == .localModel(LocalModelConfig(serverKind: .ollama,
                                                                    baseURL: "http://127.0.0.1:11435",
                                                                    modelName: "linden-qwen:latest")))
    }

    @Test("Configures OpenAI-compatible and MLX loopback servers")
    func configuresOpenAIAndMLX() throws {
        let target = try EvalTarget.from(environment: [
            "LINDEN_EVAL_BACKEND": "mlx",
            "LINDEN_EVAL_MODEL": "linden-3b-4bit",
            "LINDEN_EVAL_URL": "http://127.0.0.1:8080",
        ])
        #expect(target.choice == .localModel(LocalModelConfig(serverKind: .openAICompatible,
                                                              baseURL: "http://127.0.0.1:8080",
                                                              modelName: "linden-3b-4bit")))
        #expect(target.resolve().suggester != nil)
    }

    @Test("Rejects missing model name, unknown backends, and non-loopback URLs")
    func rejectsInvalidConfigs() throws {
        #expect(throws: EvalTargetError.missingModel("Ollama")) {
            _ = try EvalTarget.from(environment: ["LINDEN_EVAL_BACKEND": "ollama"])
        }
        #expect(throws: EvalTargetError.unknownBackend("cloud-api")) {
            _ = try EvalTarget.from(environment: ["LINDEN_EVAL_BACKEND": "cloud-api"])
        }
        let remote = try EvalTarget.from(environment: [
            "LINDEN_EVAL_BACKEND": "openai",
            "LINDEN_EVAL_MODEL": "test",
            "LINDEN_EVAL_URL": "https://api.example.com",
        ])
        #expect(remote.resolve().suggester == nil)
    }
}
