// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import FoundationModels

/// Folder suggestions from Apple's on-device language model (Apple
/// Intelligence). Runs entirely on the Mac; nothing is sent anywhere.
///
/// The model's answer is structured (guided generation) but still untrusted:
/// `SuggestionEngine` validates every field before anything can move.
public struct AppleIntelligenceSuggester: FolderSuggester {
    public init() {}

    public enum Availability: Equatable, Sendable {
        case available
        case unavailable(String)
    }

    public static var availability: Availability {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            return switch reason {
            case .deviceNotEligible: .unavailable("This Mac doesn't support Apple Intelligence.")
            case .appleIntelligenceNotEnabled: .unavailable("Turn on Apple Intelligence in System Settings to get suggestions.")
            case .modelNotReady: .unavailable("Apple Intelligence is still getting ready. Try again in a little while.")
            @unknown default: .unavailable("Apple Intelligence isn't available right now.")
            }
        }
    }

    static let chooseInstructions = SuggestionPrompts.chooseInstructions
    static let newFolderInstructions = SuggestionPrompts.newFolderInstructions
    static let confirmInstructions = SuggestionPrompts.confirmInstructions
    static let noneOfThese = SuggestionPrompts.noneOfThese

    static func prompt(for file: FileSample, existingFolders: [FolderProfile]) -> String {
        SuggestionPrompts.prompt(for: file, existingFolders: existingFolders)
    }

    static func confirmPrompt(for file: FileSample, folder: FolderProfile) -> String {
        SuggestionPrompts.confirmPrompt(for: file, folder: folder)
    }

    /// Room left for the model's answer.
    static let answerReserve = 600

    /// Trims a question until `measure` says it fits in `budget`: first the
    /// folder previews, then the least likely folders (they come best first;
    /// at least two stay), then the excerpt.
    static func fit(_ file: FileSample, _ folders: [FolderProfile], budget: Int,
                    measure: @Sendable (String) async throws -> Int,
                    render: (FileSample, [FolderProfile]) -> String = prompt(for:existingFolders:))
        async -> (file: FileSample, folders: [FolderProfile]) {
        var file = file
        var folders = folders
        func fits() async -> Bool {
            ((try? await measure(render(file, folders))) ?? .max) <= budget
        }
        if await fits() { return (file, folders) }
        folders = folders.map { FolderProfile(name: $0.name, sampleNames: $0.sampleNames, sites: $0.sites) }
        if await fits() { return (file, folders) }
        while folders.count > 2 {
            folders.removeLast()
            if await fits() { return (file, folders) }
        }
        while let excerpt = file.excerpt {
            file = file.replacingExcerpt(excerpt.count > 100 ? String(excerpt.prefix(excerpt.count / 2)) : nil)
            if await fits() { break }
        }
        return (file, folders)
    }

    /// The double-check question trimmed the same way: its one folder's
    /// previews, then the excerpt.
    static func fitConfirm(_ file: FileSample, _ folder: FolderProfile, budget: Int,
                           measure: @Sendable (String) async throws -> Int) async -> (file: FileSample, folder: FolderProfile) {
        let fitted = await fit(file, [folder], budget: budget, measure: measure) { file, folders in
            confirmPrompt(for: file, folder: folders.first ?? folder)
        }
        return (fitted.file, fitted.folders.first ?? folder)
    }

    /// How many tokens a question may use, and how to count them: the real
    /// count on macOS 26.4 and later, a cautious estimate before.
    static func budget(instructions: String, schema: GenerationSchema) async
        -> (tokens: Int, measure: @Sendable (String) async throws -> Int) {
        let model = SystemLanguageModel.default
        if #available(macOS 26.4, *) {
            let fixed = ((try? await model.tokenCount(for: Instructions(instructions))) ?? 1_000)
                + ((try? await model.tokenCount(for: schema)) ?? 1_000)
            return (model.contextSize - fixed - answerReserve, { try await model.tokenCount(for: $0) })
        }
        return (model.contextSize - 2_500, { $0.utf8.count / 2 })
    }

    private static func choiceSchema(_ names: [String]) throws -> GenerationSchema {
        try GenerationSchema(root: DynamicGenerationSchema(name: "Choice", properties: [
            .init(name: "fileIs", description: "In a few words, what this file is, for example: tenancy agreement, SQL exercise",
                  schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "kind", description: "Which of these kinds of document the file is",
                  schema: DynamicGenerationSchema(name: "Kind", anyOf: DocumentKind.allCases.map(\.rawValue))),
            .init(name: "folder", description: "The folder whose files are about the same topic, or \(Self.noneOfThese)",
                  schema: DynamicGenerationSchema(name: "Folder", anyOf: names + [Self.noneOfThese])),
        ]), dependencies: [])
    }

    static func translate(_ error: any Error) -> any Error {
        guard let generation = error as? LanguageModelSession.GenerationError else { return error }
        switch generation {
        case .rateLimited: return FolderSuggesterError.rateLimited
        case .guardrailViolation, .refusal: return FolderSuggesterError.refused
        default: return error
        }
    }

    private static func respond<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch {
            throw translate(error)
        }
    }

    /// A forced choice: the model can only answer with one of the offered
    /// names or "none of these", so it can't invent a near-miss name.
    public func chooseExisting(for file: FileSample, among folders: [FolderProfile]) async throws -> FolderChoice {
        let offered = folders.filter { $0.name != Self.noneOfThese }
        let budget = await Self.budget(instructions: Self.chooseInstructions, schema: try Self.choiceSchema(offered.map(\.name)))
        let (file, fitting) = await Self.fit(file, offered, budget: budget.tokens, measure: budget.measure)
        let names = fitting.map(\.name)
        let schema = try Self.choiceSchema(names)
        // A fresh session per question: no file can influence the answer for another.
        let session = LanguageModelSession(instructions: Self.chooseInstructions)
        let content = try await Self.respond {
            try await session.respond(to: Self.prompt(for: file, existingFolders: fitting), schema: schema).content
        }
        let picked = try content.value(String.self, forProperty: "folder")
        return FolderChoice(folder: names.contains(picked) ? picked : nil,
                            fileIs: try content.value(String.self, forProperty: "fileIs"),
                            kind: (try? content.value(String.self, forProperty: "kind")).flatMap(DocumentKind.init(rawValue:)))
    }

    public func proposeNewFolder(for file: FileSample, existingFolders: [FolderProfile]) async throws -> FolderProposal {
        let budget = await Self.budget(instructions: Self.newFolderInstructions, schema: NewFolderAnswer.generationSchema)
        let (file, fitting) = await Self.fit(file, existingFolders, budget: budget.tokens, measure: budget.measure)
        let session = LanguageModelSession(instructions: Self.newFolderInstructions)
        let answer = try await Self.respond {
            try await session.respond(to: Self.prompt(for: file, existingFolders: fitting),
                                      generating: NewFolderAnswer.self).content
        }
        let confidence: SuggestionConfidence = switch answer.confidence {
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
        return FolderProposal(folder: answer.folder, confidence: confidence, reason: answer.reason)
    }

    public func confirm(_ file: FileSample, belongsIn folder: FolderProfile) async throws -> Bool? {
        let budget = await Self.budget(instructions: Self.confirmInstructions, schema: Verdict.generationSchema)
        let (file, folder) = await Self.fitConfirm(file, folder, budget: budget.tokens, measure: budget.measure)
        let session = LanguageModelSession(instructions: Self.confirmInstructions)
        return try await Self.respond {
            try await session.respond(to: Self.confirmPrompt(for: file, folder: folder),
                                      generating: Verdict.self).content.belongs
        }
    }
}

@Generable
enum ModelConfidence {
    case low, medium, high
}

/// Field order matters: the model writes them in this order, so it decides
/// what the file is before it names a folder.
@Generable
struct NewFolderAnswer {
    @Guide(description: "In a few words, what this file is")
    var fileIs: String
    @Guide(description: "A short new folder name for this topic")
    var folder: String
    @Guide(description: "How confident you are that this folder name fits the file")
    var confidence: ModelConfidence
    @Guide(description: "One short sentence explaining the choice")
    var reason: String
}

/// The model names the folder's topic and the file's topic before it
/// answers, which makes a small model's yes/no far more reliable.
@Generable
struct Verdict {
    @Guide(description: "In a few words, the category this folder is for, judging by its name and its files")
    var folderTopic: String
    @Guide(description: "In a few words, what the file is")
    var fileTopic: String
    @Guide(description: "Whether the file is part of the folder's category")
    var fit: Fit

    /// A named choice, not a Bool: a small model writes the right topics and
    /// then often gets a bare true/false wrong.
    var belongs: Bool { fit == .fitsTheFolder }
}

@Generable
enum Fit {
    case fitsTheFolder
    case belongsSomewhereElse
}
