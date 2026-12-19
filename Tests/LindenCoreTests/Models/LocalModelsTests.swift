// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Synchronization
import Testing
@testable import LindenCore
@testable import LindenModels

@Suite("LoopbackURL: local model servers can never leave the Mac")
struct LoopbackURLTests {
    @Test("Valid loopback addresses are accepted and normalized", arguments: [
        ("http://127.0.0.1:11434", "http://127.0.0.1:11434"),
        ("http://localhost:1234/", "http://localhost:1234"),
        ("https://[::1]:8080/api/", "https://[::1]:8080/api"),
        ("  http://LOCALHOST:11434?x=1#top  ", "http://LOCALHOST:11434"),
    ])
    func acceptsLoopback(raw: String, expected: String) throws {
        #expect(try LoopbackURL.validate(raw).absoluteString == expected)
    }

    @Test("Remote hosts, LAN IPs, and spoofed loopback hostnames are refused", arguments: [
        "https://api.openai.com",
        "http://192.168.1.5:11434",
        "http://0.0.0.0:11434",
        "http://127.0.0.1.evil.com:11434",
        "http://localhost.example.com:11434",
    ])
    func refusesRemoteHosts(raw: String) {
        #expect(throws: LoopbackURLError.self) { try LoopbackURL.validate(raw) }
    }

    @Test("Non-HTTP schemes, userinfo tricks, and blank strings are refused")
    func refusesSchemesAndUserinfo() {
        #expect(throws: LoopbackURLError.unsupportedScheme("ftp")) { try LoopbackURL.validate("ftp://127.0.0.1:21") }
        #expect(throws: LoopbackURLError.userinfoNotAllowed) { try LoopbackURL.validate("http://127.0.0.1@evil.com") }
        #expect(throws: LoopbackURLError.invalidURL) { try LoopbackURL.validate("   ") }
        #expect(LoopbackURLError.nonLoopbackHost("evil.com").localizedDescription.contains("evil.com"))
    }
}

@Suite("LocalModelClient & LocalServerSuggester: Ollama and OpenAI-compatible loopback servers")
struct LocalModelsTests {
    let sample = FileSample(name: "boarding.pdf", kind: .pdf, size: 100, created: fixedNow, excerpt: "Flight TP1944 Lisbon to Porto")
    let travel = FolderProfile(name: "Travel", sampleNames: ["hotel.pdf"])

    @Test("Lists models from Ollama (/api/tags) and OpenAI-compatible (/v1/models) servers")
    func listModels() async throws {
        let server = try LoopbackTestServer { request in
            switch request.path {
            case "/api/tags":
                return .json(["models": [["name": "qwen2.5:7b"], ["name": "llama3.2"], ["name": "llama3.2"]]])
            case "/v1/models":
                return .json(["data": [["id": "phi-4"], ["id": "gemma-3"]]])
            default:
                return .text("not found", status: 404)
            }
        }
        defer { server.stop() }
        let client = LocalModelClient(timeout: 5)
        let ollama = try await client.listModels(serverKind: .ollama, baseURL: server.baseURL)
        #expect(ollama.map(\.name) == ["llama3.2", "qwen2.5:7b"])

        let openai = try await client.listModels(serverKind: .openAICompatible, baseURL: server.baseURL)
        #expect(openai.map(\.name) == ["gemma-3", "phi-4"])
    }

    @Test("Refuses redirects, bad HTTP status codes, malformed JSON, and remote URLs")
    func handlesErrorsAndBlocksRedirects() async throws {
        let server = try LoopbackTestServer { request in
            switch request.path {
            case "/redirect/api/tags":
                return .text("", status: 302, headers: ["Location": "https://example.com/steal"])
            case "/badjson/api/tags":
                return .text("not json")
            default:
                return .text("boom", status: 500)
            }
        }
        defer { server.stop() }
        let client = LocalModelClient(timeout: 5)

        // Redirect is NOT followed (returns 302 -> badResponse(302)).
        await #expect(throws: LocalModelClientError.badResponse(302)) {
            _ = try await client.listModels(serverKind: .ollama, baseURL: server.baseURL + "/redirect")
        }
        await #expect(throws: LocalModelClientError.malformedJSON) {
            _ = try await client.listModels(serverKind: .ollama, baseURL: server.baseURL + "/badjson")
        }
        await #expect(throws: LocalModelClientError.badResponse(500)) {
            _ = try await client.listModels(serverKind: .openAICompatible, baseURL: server.baseURL + "/fail")
        }
        await #expect(throws: LocalModelClientError.self) {
            _ = try await client.listModels(serverKind: .ollama, baseURL: "https://example.com")
        }
    }

    @Test("Ollama suggester runs chooseExisting, confirm, and proposeNewFolder via /api/chat")
    func ollamaSuggester() async throws {
        let server = try LoopbackTestServer { request in
            #expect(request.path == "/api/chat")
            let text = String(data: request.body, encoding: .utf8) ?? ""
            let reply: String
            if text.contains("Does this file belong in that folder") {
                reply = #"{"folderTopic":"trips","fileTopic":"boarding pass","fit":"fitsTheFolder"}"#
            } else if text.contains("You name a new folder") {
                reply = "```json\n"
                    + "{\"fileIs\":\"boarding pass\",\"folder\":\"Trips\",\"confidence\":\"high\",\"reason\":\"Flight ticket\"}\n```"
            } else {
                reply = #"{"fileIs":"boarding pass","kind":"ticket, boarding pass or booking","folder":"Travel"}"#
            }
            return .json(["message": ["content": reply]])
        }
        defer { server.stop() }
        let suggester = try LocalServerSuggester(
            config: LocalModelConfig(serverKind: .ollama, baseURL: server.baseURL, modelName: "llama3.2"),
            client: LocalModelClient(timeout: 5))

        let choice = try await suggester.chooseExisting(for: sample, among: [travel])
        #expect(choice.folder == "Travel")
        #expect(choice.kind == .ticket)
        #expect(try await suggester.confirm(sample, belongsIn: travel) == true)
        let proposal = try await suggester.proposeNewFolder(for: sample, existingFolders: [])
        #expect(proposal.folder == "Trips" && proposal.confidence == .high)
    }

    @Test("OpenAI-compatible suggester works via /v1/chat/completions and hostile answers are still blocked by SuggestionEngine")
    func openAISuggesterAndUntrustedValidation() async throws {
        let server = try LoopbackTestServer { request in
            #expect(request.path == "/v1/chat/completions")
            let text = String(data: request.body, encoding: .utf8) ?? ""
            let reply: String
            if text.contains("You name a new folder") {
                reply = #"{"fileIs":"doc","folder":"../../.ssh","confidence":"high","reason":"Hostile"}"#
            } else {
                reply = #"{"fileIs":"doc","kind":"something else","folder":"none of these"}"#
            }
            return .json(["choices": [["message": ["content": reply]]]])
        }
        defer { server.stop() }
        let suggester = try LocalServerSuggester(
            config: LocalModelConfig(serverKind: .openAICompatible, baseURL: server.baseURL, modelName: "qwen2.5"),
            client: LocalModelClient(timeout: 5))

        let fixture = try ExecutionFixture()
        try fixture.write("doc.txt", "Hello")
        let result = try await SuggestionEngine(suggester: suggester).suggest(root: fixture.root, rules: [])
        #expect(result.suggestions.isEmpty)
        #expect(result.problems.count == 1)
    }

    @Test("Both local servers receive schemas in answer order", arguments: [LocalServerKind.ollama, .openAICompatible])
    func localServersReceiveOrderedSchemas(kind: LocalServerKind) async throws {
        let bodies = Mutex<[String]>([])
        let server = try LoopbackTestServer { request in
            let text = String(data: request.body, encoding: .utf8) ?? ""
            bodies.withLock { $0.append(text) }
            let reply: String
            if text.contains("Does this file belong in that folder") {
                reply = #"{"folderTopic":"trips","fileTopic":"boarding pass","fit":"fitsTheFolder"}"#
            } else if text.contains("You name a new folder") {
                reply = #"{"fileIs":"boarding pass","folder":"Trips","confidence":"high","reason":"Flight"}"#
            } else {
                reply = #"{"fileIs":"boarding pass","kind":"ticket, boarding pass or booking","folder":"Travel"}"#
            }
            return kind == .ollama
                ? .json(["message": ["content": reply]])
                : .json(["choices": [["message": ["content": reply]]]])
        }
        defer { server.stop() }
        let suggester = try LocalServerSuggester(
            config: LocalModelConfig(serverKind: kind, baseURL: server.baseURL, modelName: "m"),
            client: LocalModelClient(timeout: 5))

        _ = try await suggester.chooseExisting(for: sample, among: [travel])
        _ = try await suggester.confirm(sample, belongsIn: travel)
        _ = try await suggester.proposeNewFolder(for: sample, existingFolders: [])

        let sent = bodies.withLock { $0 }
        #expect(sent.count == 3)
        for (body, order) in zip(sent, [SchemaOrder.choice, SchemaOrder.verdict, SchemaOrder.newFolder]) {
            #expect(SchemaOrder.lists(order, inOrderIn: body), "\(order) in \(body)")
            #expect((try? JSONSerialization.jsonObject(with: Data(body.utf8))) != nil)
        }
    }

    @Test("A request body refuses a placeholder that is missing or also appears in file text")
    func requestBodyRefusesAmbiguousPlaceholder() throws {
        let schema = SuggestionSchemas.verdictSchema
        #expect(throws: LocalModelClientError.malformedJSON) {
            _ = try SuggestionSchemas.requestBody(["format": "none"], schema: schema)
        }
        #expect(throws: LocalModelClientError.malformedJSON) {
            let echo = SuggestionSchemas.schemaPlaceholder
            _ = try SuggestionSchemas.requestBody(["format": echo, "messages": [["content": echo]]], schema: schema)
        }
    }

    @Test("ModelFactory validates local configs without silently falling back to Apple Intelligence")
    func modelFactory() {
        let missing = ModelFactory.resolve(.localModel(LocalModelConfig(serverKind: .ollama, modelName: "")))
        #expect(missing.suggester == nil && missing.unavailableReason != nil && missing.profile == .unavailable)

        let remote = ModelFactory.resolve(.localModel(LocalModelConfig(serverKind: .ollama, baseURL: "https://evil.com", modelName: "x")))
        #expect(remote.suggester == nil && remote.unavailableReason?.contains("evil.com") == true)

        let valid = ModelFactory.resolve(.localModel(LocalModelConfig(serverKind: .ollama, modelName: "llama3.2")))
        #expect(valid.suggester != nil && valid.unavailableReason == nil && valid.profile == .untestedLocal)
        #expect(LocalServerKind.ollama.setupHint.contains("ollama"))
        #expect(LocalServerKind.openAICompatible.setupHint.contains("LM Studio"))
    }
}

@MainActor
@Suite("Model choice: cache isolation and live switching in LindenModel")
struct ModelChoiceIntegrationTests {
    @Test("Switching models in SuggestionIndex does not mix cached answers, while keeping dismissals")
    func indexScopesByModelID() throws {
        let index = try SuggestionIndex.inMemory()
        let file = URL(fileURLWithPath: "/tmp/Downloads/a.pdf")
        let snap = FileSnapshot(device: 1, inode: 2, size: 3, modifiedNanoseconds: 4)
        let appleAnswer = CachedAnswer(folderName: "Travel", isNewFolder: false, confidence: .high, reason: "Apple")
        let localAnswer = CachedAnswer(folderName: "Trips", isNewFolder: true, confidence: .medium, reason: "Ollama")

        try index.store(appleAnswer, for: file, snapshot: snap, modelID: "apple-intelligence", now: fixedNow)
        #expect(try index.answer(for: file, snapshot: snap, modelID: "apple-intelligence", now: fixedNow) == appleAnswer)
        #expect(try index.answer(for: file, snapshot: snap, modelID: "local:ollama:llama3.2", now: fixedNow) == nil)

        try index.store(localAnswer, for: file, snapshot: snap, modelID: "local:ollama:llama3.2", now: fixedNow)
        #expect(try index.answer(for: file, snapshot: snap, modelID: "local:ollama:llama3.2", now: fixedNow) == localAnswer)

        try index.dismiss(file, snapshot: snap)
        #expect(try index.isDismissed(file, snapshot: snap))
    }

    @Test("LindenModel persists modelChoice, switches capability profile, and clears stale suggestions")
    func selectModelPersistsAndSwitches() async throws {
        let fixture = try ExecutionFixture()
        let configURL = fixture.tmp.url.appendingPathComponent("config.json")
        let apple = ScriptedSuggester { _, _ in FolderProposal(folder: "AppleTrips", confidence: .medium, reason: "Apple") }
        let local = ScriptedSuggester { _, _ in FolderProposal(folder: "LocalTrips", confidence: .medium, reason: "Local") }
        let factory: SuggesterFactory = { choice in
            switch choice {
            case .appleIntelligence: ResolvedModel(suggester: apple, unavailableReason: nil, profile: .appleIntelligence)
            case .localModel, .lindenModel: ResolvedModel(suggester: local, unavailableReason: nil, profile: .untestedLocal)
            }
        }
        let model = LindenModel(config: ConfigStore(url: configURL), history: fixture.store,
                                service: AutomationService(runner: fixture.runner),
                                suggesterFactory: factory, suggestionIndex: try SuggestionIndex.inMemory(),
                                preparationDelay: .zero)
        model.addFolder(fixture.root)
        let id = try #require(model.folders.first?.id)
        try fixture.write("flight.txt")

        await model.findSuggestions(in: id)
        #expect(model.suggestions(for: id).map(\.folderName) == ["AppleTrips"])
        #expect(model.capabilityProfile == .appleIntelligence)

        let localChoice = ModelChoice.localModel(LocalModelConfig(serverKind: .ollama, modelName: "llama3.2"))
        #expect(model.selectModel(localChoice))
        #expect(model.modelChoice == localChoice)
        #expect(model.capabilityProfile == .untestedLocal)
        #expect(model.suggestions(for: id).isEmpty)
        #expect(try ConfigStore(url: configURL).loadConfig().modelChoice == localChoice)

        await model.findSuggestions(in: id)
        #expect(model.suggestions(for: id).map(\.folderName) == ["LocalTrips"])
    }
}
