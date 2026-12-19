// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import LindenCore

@Suite("ModelProfile and hardware-adaptive model selection")
struct ModelProfileTests {
    @Test("Selects the expected tier for every Mac unified-memory band")
    func selectsTierByPhysicalMemory() {
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 0).tier == .lightweight)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 8).tier == .lightweight)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 11).tier == .lightweight)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 12).tier == .balanced)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 16).tier == .balanced)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 18).tier == .balanced)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 19).tier == .balanced)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 20).tier == .enhanced)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 24).tier == .enhanced)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 31).tier == .enhanced)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 32).tier == .advanced)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 36).tier == .advanced)
        #expect(HardwareModelSelector.selectModel(physicalMemoryGB: 64).tier == .advanced)
    }

    @Test("Selector recommends a tier without blocking compatible alternatives")
    func compatibilityRecommendsAndAllowsSmallerTiers() {
        let balanced = HardwareModelSelector.profile(for: .balanced)
        let enhanced = HardwareModelSelector.profile(for: .enhanced)
        let advanced = HardwareModelSelector.profile(for: .advanced)

        #expect(HardwareModelSelector.compatibility(of: enhanced, physicalMemoryGB: 24, pressure: .normal) == .recommended)
        #expect(HardwareModelSelector.compatibility(of: balanced, physicalMemoryGB: 24, pressure: .normal) == .compatible)

        let tooLarge = HardwareModelSelector.compatibility(of: advanced, physicalMemoryGB: 16, pressure: .normal)
        guard case .warning(let reason) = tooLarge else {
            Issue.record("Expected memory warning for advanced tier on 16 GB Mac, got \(tooLarge)")
            return
        }
        #expect(reason.contains("16 GB"))
    }

    @Test("Runtime memory pressure warns even when physical RAM meets minimumMemoryGB")
    func runtimeMemoryPressureOverridesHardMinimum() {
        let balanced = HardwareModelSelector.profile(for: .balanced)

        let elevated = HardwareModelSelector.compatibility(of: balanced, physicalMemoryGB: 36, pressure: .elevated)
        guard case .warning(let elevatedMsg) = elevated else {
            Issue.record("Expected warning under elevated memory pressure")
            return
        }
        #expect(elevatedMsg.lowercased().contains("pressure"))

        let critical = HardwareModelSelector.compatibility(of: balanced, physicalMemoryGB: 36, pressure: .critical)
        guard case .warning(let criticalMsg) = critical else {
            Issue.record("Expected warning under critical memory pressure")
            return
        }
        #expect(criticalMsg.lowercased().contains("heavy memory pressure"))
    }

    @Test("Catalog profiles carry distinct IDs, sizes, capabilities, and evaluation status")
    func catalogIntegrity() {
        let catalog = HardwareModelSelector.catalog
        #expect(catalog.count == ModelTier.allCases.count)
        #expect(Set(catalog.map(\.id)).count == catalog.count)
        for profile in catalog {
            #expect(!profile.modelID.isEmpty)
            #expect(!profile.displayName.isEmpty)
            #expect(!profile.tier.title.isEmpty)
            #expect(profile.quantization >= 4)
            #expect(profile.estimatedDownloadMB > 0)
            #expect(profile.minimumMemoryGB > 0)
            #expect(profile.contextLength >= 4096)
            #expect(!ModelProfile.formatDownloadSize(megabytes: profile.estimatedDownloadMB).isEmpty)
        }
        #expect(ModelProfile.formatDownloadSize(megabytes: 850) == "850 MB")
        let compact = HardwareModelSelector.profile(for: .lightweight)
        #expect(ModelProfile.formatDownloadSize(megabytes: compact.estimatedDownloadMB).hasSuffix("MB"))
        let balanced = HardwareModelSelector.profile(for: .balanced)
        #expect(balanced.evaluationStatus == .benchmarked)
        #expect(balanced.capabilities.folderSelection == .verified)
        #expect(ModelProfile.formatDownloadSize(megabytes: balanced.estimatedDownloadMB).hasSuffix("GB"))
        let enhanced = HardwareModelSelector.profile(for: .enhanced)
        #expect(enhanced.evaluationStatus == .benchmarked)
        #expect(enhanced.capabilities.documentUnderstanding == .verified)
    }

    @Test("Reads host physical memory and maps Darwin memory pressure levels")
    func hostMemoryAndPressureMapping() {
        #expect(HardwareModelSelector.currentPhysicalMemoryGB() >= 1)
        _ = HardwareModelSelector.currentMemoryPressure()
        #expect(HardwareModelSelector.memoryPressure(fromSysctlLevel: 1) == .normal)
        #expect(HardwareModelSelector.memoryPressure(fromSysctlLevel: 2) == .elevated)
        #expect(HardwareModelSelector.memoryPressure(fromSysctlLevel: 4) == .critical)
        #expect(HardwareModelSelector.memoryPressure(fromSysctlLevel: 0) == .normal)
    }

    @Test("Linden's own model backend reports the active model, other installed ones, or what to get")
    func lindenModelStatus() {
        let balanced = HardwareModelSelector.profile(for: .balanced)
        let enhanced = HardwareModelSelector.profile(for: .enhanced)

        #expect(LindenModelStatus(choice: .lindenModel(profileID: balanced.id),
                                  installedIDs: [balanced.id, enhanced.id], physicalMemoryGB: 16)
                == .active(balanced))
        #expect(LindenModelStatus(choice: .appleIntelligence,
                                  installedIDs: [enhanced.id, balanced.id], physicalMemoryGB: 16)
                == .installed([balanced, enhanced]))
        #expect(LindenModelStatus(choice: .appleIntelligence, installedIDs: [], physicalMemoryGB: 24)
                == .notInstalled(recommended: enhanced))
        // The chosen model was deleted: say so instead of pretending it's active.
        #expect(LindenModelStatus(choice: .lindenModel(profileID: balanced.id), installedIDs: [],
                                  physicalMemoryGB: 16)
                == .notInstalled(recommended: balanced))
        #expect(LindenModelStatus(choice: .appleIntelligence, installedIDs: ["unknown"], physicalMemoryGB: 8)
                == .notInstalled(recommended: HardwareModelSelector.profile(for: .lightweight)))
    }
}
