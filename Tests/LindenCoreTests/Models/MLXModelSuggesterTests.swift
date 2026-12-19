// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore
@testable import LindenModels

@Suite("MLXModelSuggester: offline MLX runtime, memory guard, and ModelChoice resolution")
struct MLXModelSuggesterTests {
    @Test("ModelChoice.lindenModel encodes, decodes, and uses stable cache identifiers")
    func lindenModelChoiceRoundTrips() throws {
        let choice = ModelChoice.lindenModel(profileID: "linden-enhanced")
        let encoded = try JSONEncoder().encode(choice)
        let decoded = try JSONDecoder().decode(ModelChoice.self, from: encoded)
        #expect(decoded == choice)
        #expect(choice.cacheIdentifier == "linden:linden-enhanced")
        #expect(choice.displayName.contains("Gemma 4 E4B"))
    }

    @Test("ModelFactory refuses uninstalled or unknown Linden models without silent fallback")
    func factoryRequiresVerifiedWeights() throws {
        let tmp = try TempDir()
        let missing = ModelFactory.resolve(.lindenModel(profileID: "linden-balanced"), modelsDirectory: tmp.url)
        #expect(missing.suggester == nil)
        #expect(missing.unavailableReason?.contains("Download") == true)

        let unknown = ModelFactory.resolve(.lindenModel(profileID: "nonexistent"), modelsDirectory: tmp.url)
        #expect(unknown.suggester == nil)
        #expect(unknown.unavailableReason?.contains("Unknown") == true)

        // Simulate verified installation marker on disk.
        let modelDir = tmp.url.appendingPathComponent("linden-balanced", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: modelDir.appendingPathComponent(".linden-verified.json"))

        let ready = ModelFactory.resolve(.lindenModel(profileID: "linden-balanced"), modelsDirectory: tmp.url,
                                         mlxRuntime: { .available })
        #expect(ready.suggester != nil)
        #expect(ready.unavailableReason == nil)
        #expect(ready.profile.folderSelection == .verified)

        // Without MLX's GPU shaders the model can't run: say so rather than crash.
        let noShaders = ModelFactory.resolve(.lindenModel(profileID: "linden-balanced"), modelsDirectory: tmp.url,
                                             mlxRuntime: { .unavailable("No shaders.") })
        #expect(noShaders.suggester == nil)
        #expect(noShaders.unavailableReason == "No shaders.")
    }

    @Test("The MLX shader library is the first candidate that exists")
    func locatesMetalLibrary() throws {
        let tmp = try TempDir()
        let first = tmp.url.appendingPathComponent("a.metallib")
        let second = tmp.url.appendingPathComponent("b.metallib")
        let missing = tmp.url.appendingPathComponent("missing.metallib")
        try Data().write(to: second)
        #expect(MLXRuntime.firstExisting([missing, second]) == second)
        try Data().write(to: first)
        #expect(MLXRuntime.firstExisting([missing, first, second]) == first)
        #expect(MLXRuntime.firstExisting([missing]) == nil)
    }

    @Test("With the shader library provided, MLX is ready to run Linden's own models",
          .enabled(if: ProcessInfo.processInfo.environment["LINDEN_MLX_METALLIB"] != nil))
    func runtimeIsPreparedWithShaders() {
        #expect(MLXRuntime.prepared == .available)
    }

    @Test("Shader candidates start with the override, then the app, then MLX's own bundle")
    func metalLibraryCandidates() {
        let resources = URL(fileURLWithPath: "/Apps/Linden.app/Contents/Resources")
        let tests = URL(fileURLWithPath: "/build/Tests.xctest/Contents/Resources")
        let candidates = MLXRuntime.candidates(environment: ["LINDEN_MLX_METALLIB": "/tmp/override.metallib"],
                                               resourceDirectories: [resources, tests])
        #expect(candidates.map(\.path) == [
            "/tmp/override.metallib",
            "/Apps/Linden.app/Contents/Resources/mlx.metallib",
            "/Apps/Linden.app/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib",
            "/build/Tests.xctest/Contents/Resources/mlx.metallib",
            "/build/Tests.xctest/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib",
        ])
        #expect(MLXRuntime.candidates(environment: [:], resourceDirectories: []).isEmpty)
    }

    @Test("MLXModelSuggester refuses to load under critical macOS memory pressure")
    func criticalMemoryPressureBlocksLoad() async throws {
        let tmp = try TempDir()
        let suggester = MLXModelSuggester(modelDirectory: tmp.url, pressureProvider: { .critical })
        let sample = FileSample(name: "invoice.pdf", kind: .pdf, size: 100, created: .now, excerpt: "Total due 50.00")
        let folder = FolderProfile(name: "Invoices", sampleNames: ["bill.pdf"], contentHints: [])

        await #expect(throws: MLXModelError.criticalMemoryPressure) {
            _ = try await suggester.chooseExisting(for: sample, among: [folder])
        }
        await #expect(throws: MLXModelError.criticalMemoryPressure) {
            _ = try await suggester.confirm(sample, belongsIn: folder)
        }
        await #expect(throws: MLXModelError.criticalMemoryPressure) {
            _ = try await suggester.proposeNewFolder(for: sample, existingFolders: [folder])
        }
    }

    @Test("MLXModelSuggester reports missing model directory cleanly")
    func missingDirectoryFailsCleanly() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("linden-missing-\(UUID().uuidString)")
        let suggester = MLXModelSuggester(modelDirectory: missing, pressureProvider: { .normal })
        let sample = FileSample(name: "notes.txt", kind: .document, size: 16, created: .now, excerpt: "hello")
        await #expect(throws: MLXModelError.invalidModelDirectory(missing.path)) {
            _ = try await suggester.proposeNewFolder(for: sample, existingFolders: [])
        }
    }

    @Test("Live native MLXModelSuggester runs grammar-constrained JSON offline",
          .enabled(if: ProcessInfo.processInfo.environment["LINDEN_LIVE_MLX_SWIFT_DIR"] != nil),
          .timeLimit(.minutes(5)))
    func liveNativeMLXGuidedGeneration() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LINDEN_LIVE_MLX_SWIFT_DIR"])
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let suggester = MLXModelSuggester(modelDirectory: dir)
        let tmp = try TempDir()
        let root = tmp.url.resolvingSymlinksInPath().appendingPathComponent("Downloads", isDirectory: true)
        try EvalFixture.build(in: root, folders: EvalFixture.edgeFolders, items: EvalFixture.edgeItems)
        let engine = SuggestionEngine(suggester: suggester, index: try SuggestionIndex.inMemory(), modelID: "live-mlx-swift")
        let result = try await engine.suggest(root: root, rules: [])
        let score = EvalFixture.score(result, items: EvalFixture.edgeItems,
                                      environment: EvalEnvironment.current(model: "MLX-Swift (\(dir.lastPathComponent))"))
        print("\n=== Live MLX-Swift Edge-Case Eval ===\n\(score)\n")
        #expect(score.forbiddenPicked == 0)
        #expect(score.wrongButHigh == 0)
        #expect(score.correct >= score.total - 1)
    }

    @Test("Guided schemas list properties in answer order, so the model reasons before it decides")
    func schemaPropertiesFollowRequiredOrder() throws {
        let cases: [([String: Any], [String])] = [
            (SuggestionSchemas.choiceSchema(["Travel"]), ["fileIs", "kind", "folder"]),
            (SuggestionSchemas.verdictSchema, ["folderTopic", "fileTopic", "fit"]),
            (SuggestionSchemas.newFolderSchema, ["fileIs", "folder", "confidence", "reason"]),
        ]
        for (schema, order) in cases {
            let text = try SuggestionSchemas.jsonString(for: schema)
            let properties = try #require(text.range(of: "\"properties\":"))
            let positions = try order.map { key in
                try #require(text.range(of: "\"\(key)\":", range: properties.upperBound..<text.endIndex)).lowerBound
            }
            #expect(positions == positions.sorted(), "\(order) in \(text)")
        }
    }

    @Test("SuggestionSchemas produces valid JSON schema strings for guided generation")
    func jsonSchemaStringsAreValidJSON() throws {
        for schema in [
            SuggestionSchemas.choiceSchema(["Travel", "Recipes"]),
            SuggestionSchemas.verdictSchema,
            SuggestionSchemas.newFolderSchema,
        ] {
            let text = try SuggestionSchemas.jsonString(for: schema)
            let parsed = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            #expect(parsed?["type"] as? String == "object")
        }
    }
}
