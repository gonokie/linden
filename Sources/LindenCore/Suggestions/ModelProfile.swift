// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Hardware tier for an optional local model profile (#61).
public enum ModelTier: String, Codable, CaseIterable, Hashable, Sendable {
    case lightweight
    case balanced
    case enhanced
    case advanced

    public var title: String {
        switch self {
        case .lightweight: "Lightweight"
        case .balanced: "Balanced"
        case .enhanced: "Enhanced"
        case .advanced: "Advanced"
        }
    }
}

/// Evaluation maturity of a local model profile against `SuggestionEval` (#61, #85).
public enum EvaluationStatus: String, Codable, Hashable, Sendable {
    case benchmarked = "Benchmarked"
    case experimental = "Experimental"
    case unverified = "Unverified"
}

/// Snapshot of macOS runtime memory pressure, checked alongside physical RAM
/// so `minimumMemoryGB` is never treated as a hard guarantee.
public enum MemoryPressure: String, Hashable, Sendable {
    case normal
    case elevated
    case critical
}

/// Result of checking a `ModelProfile` against a Mac's unified memory and
/// current memory pressure. Recommendations never hide other profiles.
public enum MemoryCompatibility: Equatable, Sendable {
    case recommended
    case compatible
    case warning(String)
}

/// Hardware requirements, download metadata, and capability status for one
/// optional on-device model tier. Kept independent from any single vendor
/// checkpoint until benchmarks establish which model ships.
public struct ModelProfile: Identifiable, Hashable, Sendable {
    public let id: String
    public let modelID: String
    public let displayName: String
    public let tier: ModelTier
    public let quantization: Int
    public let estimatedDownloadMB: Int
    public let minimumMemoryGB: Int
    public let contextLength: Int
    public let capabilities: ModelCapabilityProfile
    public let evaluationStatus: EvaluationStatus

    public static func formatDownloadSize(megabytes: Int) -> String {
        if megabytes >= 1000 {
            let gigabytes = Double(megabytes) / 1000.0
            return String(format: "%.1f GB", gigabytes)
        }
        return "\(megabytes) MB"
    }
}

/// Pure hardware-adaptive recommendation logic for optional local models.
/// Recommends the best tier for a Mac's unified memory without blocking
/// compatible alternatives or silently switching models.
public enum HardwareModelSelector {
    private static let verifiedLocal = ModelCapabilityProfile(
        folderSelection: .verified,
        newFolderNaming: .verified,
        documentUnderstanding: .verified
    )

    public static let catalog: [ModelProfile] = [
        ModelProfile(id: "linden-lightweight",
                     modelID: "mlx-community/Qwen2.5-1.5B-Instruct-4bit",
                     displayName: "Qwen 2.5 1.5B (4-bit)",
                     tier: .lightweight,
                     quantization: 4,
                     estimatedDownloadMB: 980,
                     minimumMemoryGB: 8,
                     contextLength: 4096,
                     capabilities: .untestedLocal,
                     evaluationStatus: .experimental),
        ModelProfile(id: "linden-balanced",
                     modelID: "mlx-community/Ministral-3-3B-Instruct-2512-4bit",
                     displayName: "Ministral 3 3B (4-bit)",
                     tier: .balanced,
                     quantization: 4,
                     estimatedDownloadMB: 2050,
                     minimumMemoryGB: 12,
                     contextLength: 4096,
                     capabilities: verifiedLocal,
                     evaluationStatus: .benchmarked),
        ModelProfile(id: "linden-enhanced",
                     modelID: "mlx-community/gemma-4-e4b-it-4bit",
                     displayName: "Gemma 4 E4B (4-bit)",
                     tier: .enhanced,
                     quantization: 4,
                     estimatedDownloadMB: 5180,
                     minimumMemoryGB: 20,
                     contextLength: 8192,
                     capabilities: verifiedLocal,
                     evaluationStatus: .benchmarked),
        ModelProfile(id: "linden-advanced",
                     modelID: "lmstudio-community/gemma-4-E4B-it-MLX-8bit",
                     displayName: "Gemma 4 E4B (8-bit)",
                     tier: .advanced,
                     quantization: 8,
                     estimatedDownloadMB: 7800,
                     minimumMemoryGB: 32,
                     contextLength: 8192,
                     capabilities: .untestedLocal,
                     evaluationStatus: .experimental),
    ]

    static func profile(for tier: ModelTier) -> ModelProfile {
        switch tier {
        case .lightweight: catalog[0]
        case .balanced: catalog[1]
        case .enhanced: catalog[2]
        case .advanced: catalog[3]
        }
    }

    /// Recommends a `ModelProfile` based on total unified memory in GiB.
    public static func selectModel(physicalMemoryGB: Int) -> ModelProfile {
        switch physicalMemoryGB {
        case ..<12:
            profile(for: .lightweight)
        case 12..<20:
            profile(for: .balanced)
        case 20..<32:
            profile(for: .enhanced)
        default:
            profile(for: .advanced)
        }
    }

    /// Evaluates whether `profile` is recommended, compatible, or likely to
    /// struggle given both total physical memory and live memory pressure.
    public static func compatibility(of profile: ModelProfile,
                                     physicalMemoryGB: Int,
                                     pressure: MemoryPressure = .normal) -> MemoryCompatibility {
        if pressure == .critical {
            return .warning("Your Mac is currently under heavy memory pressure. Close memory-heavy apps before loading "
                            + "\(profile.displayName).")
        }
        if physicalMemoryGB < profile.minimumMemoryGB {
            return .warning("Needs about \(profile.minimumMemoryGB) GB of unified memory; this Mac has "
                            + "\(physicalMemoryGB) GB, so performance may slow down.")
        }
        if pressure == .elevated {
            return .warning("Memory pressure is currently elevated; loading \(profile.displayName) may cause swapping.")
        }
        if profile.id == selectModel(physicalMemoryGB: physicalMemoryGB).id {
            return .recommended
        }
        return .compatible
    }

    /// Total unified memory of this Mac, rounded to the nearest GiB.
    public static func currentPhysicalMemoryGB() -> Int {
        let bytes = ProcessInfo.processInfo.physicalMemory
        let gib: UInt64 = 1_073_741_824
        return max(1, Int((bytes + gib / 2) / gib))
    }

    /// Live macOS VM memory pressure level (`kern.memorystatus_vm_pressure_level`).
    public static func currentMemoryPressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .normal
        }
        return memoryPressure(fromSysctlLevel: level)
    }

    static func memoryPressure(fromSysctlLevel level: Int32) -> MemoryPressure {
        switch level {
        case 4: .critical
        case 2: .elevated
        default: .normal
        }
    }
}
