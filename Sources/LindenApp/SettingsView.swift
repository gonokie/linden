// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import LindenCore
import LindenModels
import SwiftUI

struct SettingsView: View {
    let model: LindenModel
    @State private var selection: BackendTab = .appleIntelligence
    @State private var serverKind: LocalServerKind = .ollama
    @State private var baseURL = LocalServerKind.ollama.defaultBaseURL
    @State private var modelName = ""
    @State private var detectedModels: [LocalModelInfo] = []
    @State private var isDetecting = false
    @State private var detectError: String?
    @State private var downloadManager = ModelDownloadManager()
    @State private var downloadError: String?

    private enum BackendTab: Hashable {
        case appleIntelligence
        case localServer
        case lindenModel
    }

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { generalTab }
            Tab("AI Model", systemImage: "sparkles") { modelTab }
            Tab("Advanced", systemImage: "slider.horizontal.3") { advancedTab }
        }
        .frame(width: 560)
        .onAppear {
            syncFromModel()
            downloadManager.refreshInstalledStates(profileIDs: HardwareModelSelector.catalog.map(\.id))
        }
    }

    private var generalTab: some View {
        Form {
            Section("Watching") {
                Toggle("Watch folders and organize new files", isOn: Binding(
                    get: { model.isWatching },
                    set: { $0 ? model.startWatching() : model.stopWatching() }))
                Text("Only folders with \"Organize files automatically\" turned on are organized.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HistorySettingsSection(model: model)
        }
        .formStyle(.grouped)
        .frame(height: 300)
    }

    private var advancedTab: some View {
        Form {
            capabilitySection
            hardwareProfilesSection
        }
        .formStyle(.grouped)
        .frame(height: 560)
    }

    private var modelTab: some View {
        Form {
            Section("AI Model for Suggestions") {
                Picker("Backend", selection: $selection) {
                    Text("Apple Intelligence").tag(BackendTab.appleIntelligence)
                    Text("Your Own Local Model").tag(BackendTab.localServer)
                    Text("Linden's Own Model (MLX)").tag(BackendTab.lindenModel)
                }
                .pickerStyle(.radioGroup)
                .onChange(of: selection) { _, next in
                    if next == .appleIntelligence {
                        model.selectModel(.appleIntelligence)
                    }
                }
                Text("Everything runs on this Mac. Linden never sends file names or contents over the internet, "
                     + "and never switches models without asking.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if selection == .appleIntelligence {
                appleIntelligenceSection
            } else if selection == .localServer {
                localModelSection
            } else {
                LindenModelSection(model: model, downloadManager: downloadManager)
            }
        }
        .formStyle(.grouped)
        .frame(height: 460)
    }

    private var appleIntelligenceSection: some View {
        Section("Apple Intelligence") {
            switch AppleIntelligenceSuggester.availability {
            case .available:
                Label("Ready on this Mac", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .unavailable(let reason):
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }

    private var localModelSection: some View {
        Section("Local Model Server") {
            Picker("Server", selection: $serverKind) {
                ForEach(LocalServerKind.allCases, id: \.self) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .onChange(of: serverKind) { old, next in
                if baseURL == old.defaultBaseURL { baseURL = next.defaultBaseURL }
                detectedModels = []
                detectError = nil
            }

            TextField("Server address", text: $baseURL, prompt: Text(serverKind.defaultBaseURL))
                .textFieldStyle(.roundedBorder)

            if let urlProblem {
                Label(urlProblem, systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Detect Models") { Task { await detectModels() } }
                    .disabled(isDetecting || urlProblem != nil)
                if isDetecting { ProgressView().controlSize(.small) }
                Spacer()
                Button("Use Model") {
                    model.selectModel(.localModel(LocalModelConfig(serverKind: serverKind,
                                                                   baseURL: baseURL,
                                                                   modelName: modelName)))
                }
                .buttonStyle(.borderedProminent)
                .disabled(urlProblem != nil || modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !detectedModels.isEmpty {
                Picker("Installed models", selection: $modelName) {
                    ForEach(detectedModels) { item in
                        Text(item.name).tag(item.name)
                    }
                }
            }

            TextField("Model name", text: $modelName, prompt: Text("e.g. llama3.2 or qwen2.5:7b"))
                .textFieldStyle(.roundedBorder)

            if let detectError {
                Label(detectError, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text(serverKind.setupHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var capabilitySection: some View {
        Section("Capabilities (\(model.modelChoice.displayName))") {
            CapabilityRow(title: "Folder selection", support: model.capabilityProfile.folderSelection)
            CapabilityRow(title: "New folder naming", support: model.capabilityProfile.newFolderNaming)
            CapabilityRow(title: "Document understanding", support: model.capabilityProfile.documentUnderstanding)
        }
    }

    private var hardwareProfilesSection: some View {
        let memoryGB = HardwareModelSelector.currentPhysicalMemoryGB()
        let pressure = HardwareModelSelector.currentMemoryPressure()
        let recommended = HardwareModelSelector.selectModel(physicalMemoryGB: memoryGB)
        return Section("Linden's Optional Model Profiles") {
            HStack {
                Text("This Mac: \(memoryGB) GB unified memory")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Recommended: \(recommended.tier.title)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            if pressure != .normal {
                let label = pressure == .critical ? "Critical memory pressure" : "Elevated memory pressure"
                Label("\(label) detected right now; loading larger models may swap.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            ForEach(HardwareModelSelector.catalog) { profile in
                ModelProfileRow(
                    profile: profile,
                    compatibility: HardwareModelSelector.compatibility(of: profile,
                                                                       physicalMemoryGB: memoryGB,
                                                                       pressure: pressure),
                    downloadState: downloadManager.state(for: profile.id),
                    isSelected: model.modelChoice == .lindenModel(profileID: profile.id),
                    onUse: {
                        selection = .lindenModel
                        model.selectModel(.lindenModel(profileID: profile.id))
                    },
                    onPause: { downloadManager.pause(profileID: profile.id) },
                    onDelete: {
                        do {
                            try downloadManager.delete(profileID: profile.id)
                            downloadError = nil
                        } catch {
                            downloadError = error.localizedDescription
                        }
                    }
                )
            }
            if let downloadError {
                Label(downloadError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Text("Optional models are never bundled or downloaded without your choice. "
                 + "Recommendations reflect your Mac's memory and current pressure, not hard locks.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var urlProblem: String? {
        do {
            _ = try LoopbackURL.validate(baseURL)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func syncFromModel() {
        switch model.modelChoice {
        case .appleIntelligence:
            selection = .appleIntelligence
        case .localModel(let config):
            selection = .localServer
            serverKind = config.serverKind
            baseURL = config.baseURL
            modelName = config.modelName
        case .lindenModel:
            selection = .lindenModel
        }
    }

    private func detectModels() async {
        isDetecting = true
        detectError = nil
        defer { isDetecting = false }
        do {
            let found = try await LocalModelClient(timeout: 10)
                .listModels(serverKind: serverKind, baseURL: baseURL)
            detectedModels = found
            if found.isEmpty {
                detectError = "The server is running, but no models are installed yet."
            } else if modelName.isEmpty || !found.contains(where: { $0.name == modelName }) {
                modelName = found[0].name
            }
        } catch {
            detectedModels = []
            detectError = error.localizedDescription
        }
    }
}

private struct CapabilityRow: View {
    let title: String
    let support: CapabilitySupport

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Badge(text: support.rawValue, color: color)
        }
    }

    private var color: Color {
        switch support {
        case .verified: .green
        case .untested: .orange
        case .unavailable: .secondary
        }
    }
}

private struct ModelProfileRow: View {
    let profile: ModelProfile
    let compatibility: MemoryCompatibility
    let downloadState: ModelDownloadState
    let isSelected: Bool
    let onUse: () -> Void
    let onPause: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(profile.displayName)
                    .fontWeight(.medium)
                Badge(text: profile.tier.title, color: .secondary)
                if case .recommended = compatibility {
                    Badge(text: "Recommended", color: .accentColor)
                }
                Spacer()
                Badge(text: profile.evaluationStatus.rawValue, color: statusColor)
            }
            Text("\(profile.modelID) · Q\(profile.quantization) · "
                 + "\(ModelProfile.formatDownloadSize(megabytes: profile.estimatedDownloadMB)) · "
                 + "\(profile.contextLength / 1024)k ctx · min \(profile.minimumMemoryGB) GB")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Capabilities: Selection \(profile.capabilities.folderSelection.rawValue), "
                 + "Naming \(profile.capabilities.newFolderNaming.rawValue), "
                 + "Docs \(profile.capabilities.documentUnderstanding.rawValue)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            downloadStatusView
            if case .warning(let message) = compatibility {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var downloadStatusView: some View {
        switch downloadState {
        case .notInstalled:
            EmptyView()
        case .downloading(let progress, let written, let total):
            HStack {
                ProgressView(value: progress)
                Text("\(written / 1_048_576)/\(max(1, total / 1_048_576)) MB")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button("Pause", action: onPause)
                    .buttonStyle(.borderless)
            }
        case .paused(let progress):
            Text("Paused at \(Int(progress * 100))%")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .verifying:
            Label("Verifying signature & SHA-256…", systemImage: "checkmark.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .installed(let dir):
            HStack {
                Label("Installed (\(dir.lastPathComponent))", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                Spacer()
                Button(isSelected ? "Active" : "Use Model", action: onUse)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isSelected)
                Button("Delete", role: .destructive, action: onDelete)
                    .buttonStyle(.borderless)
            }
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private var statusColor: Color {
        switch profile.evaluationStatus {
        case .benchmarked: .green
        case .experimental: .orange
        case .unverified: .secondary
        }
    }
}
