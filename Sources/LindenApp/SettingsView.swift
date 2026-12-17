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

    private enum BackendTab: Hashable {
        case appleIntelligence
        case localServer
    }

    var body: some View {
        Form {
            Section("AI Model for Suggestions") {
                Picker("Backend", selection: $selection) {
                    Text("Apple Intelligence").tag(BackendTab.appleIntelligence)
                    Text("Your Own Local Model").tag(BackendTab.localServer)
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
            } else {
                localModelSection
            }

            capabilitySection

            Section("Linden's Own Model") {
                Text("An optional small model tuned specifically for sorting files is planned as a verified "
                     + "on-demand download. It is never bundled or downloaded without your choice.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 460)
        .onAppear(perform: syncFromModel)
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
