// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A local HTTP model server running on the user's own Mac (#60).
public enum LocalServerKind: String, Codable, Hashable, CaseIterable, Sendable {
    case ollama
    case openAICompatible

    public var title: String {
        switch self {
        case .ollama: "Ollama"
        case .openAICompatible: "LM Studio / OpenAI-compatible"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .ollama: "http://127.0.0.1:11434"
        case .openAICompatible: "http://127.0.0.1:1234"
        }
    }

    public var setupHint: String {
        switch self {
        case .ollama:
            "Start Ollama (for example: ollama serve) and pull a model, then click Detect Models."
        case .openAICompatible:
            "Start your local server in LM Studio (or another OpenAI-compatible server on localhost), then click Detect Models."
        }
    }
}

/// Settings for a user-supplied local model server (#60).
public struct LocalModelConfig: Codable, Hashable, Sendable {
    public var serverKind: LocalServerKind
    public var baseURL: String
    public var modelName: String

    public init(serverKind: LocalServerKind = .ollama,
                baseURL: String? = nil,
                modelName: String = "") {
        self.serverKind = serverKind
        self.baseURL = baseURL ?? serverKind.defaultBaseURL
        self.modelName = modelName
    }
}

/// Which on-device or local model Linden uses for AI suggestions (#59).
public enum ModelChoice: Codable, Hashable, Sendable {
    case appleIntelligence
    case localModel(LocalModelConfig)
    case lindenModel(profileID: String)

    public var displayName: String {
        switch self {
        case .appleIntelligence:
            "Apple Intelligence"
        case .localModel(let config):
            config.modelName.isEmpty ? config.serverKind.title : "\(config.modelName) (\(config.serverKind.title))"
        case .lindenModel(let profileID):
            HardwareModelSelector.catalog.first { $0.id == profileID }?.displayName ?? profileID
        }
    }

    /// Stable identifier stored in `SuggestionIndex` so switching models never
    /// silently reuses cached answers from a different model.
    public var cacheIdentifier: String {
        switch self {
        case .appleIntelligence:
            "apple-intelligence"
        case .localModel(let config):
            "local:\(config.serverKind.rawValue):\(config.modelName)"
        case .lindenModel(let profileID):
            "linden:\(profileID)"
        }
    }
}

/// Per-task readiness of an AI model (#85).
public enum CapabilitySupport: String, Hashable, Sendable {
    case verified = "Verified"
    case untested = "Untested"
    case unavailable = "Unavailable"
}

/// What tasks a selected model is known to handle reliably (#85).
public struct ModelCapabilityProfile: Hashable, Sendable {
    public let folderSelection: CapabilitySupport
    public let newFolderNaming: CapabilitySupport
    public let documentUnderstanding: CapabilitySupport

    public static let appleIntelligence = Self(folderSelection: .verified,
                                               newFolderNaming: .verified,
                                               documentUnderstanding: .verified)

    public static let untestedLocal = Self(folderSelection: .untested,
                                           newFolderNaming: .untested,
                                           documentUnderstanding: .untested)

    public static let unavailable = Self(folderSelection: .unavailable,
                                         newFolderNaming: .unavailable,
                                         documentUnderstanding: .unavailable)
}

/// The resolved runtime backend for a `ModelChoice`.
public struct ResolvedModel: Sendable {
    public let suggester: (any FolderSuggester)?
    public let unavailableReason: String?
    public let profile: ModelCapabilityProfile

    public init(suggester: (any FolderSuggester)?, unavailableReason: String?, profile: ModelCapabilityProfile) {
        self.suggester = suggester
        self.unavailableReason = unavailableReason
        self.profile = profile
    }
}
