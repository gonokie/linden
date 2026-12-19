// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import LindenCore
import LindenModels
import SwiftUI

/// Settings for the "Linden's Own Model" backend: the active model, the
/// installed ones to choose from, or the one that suits this Mac.
struct LindenModelSection: View {
    let model: LindenModel
    let downloadManager: ModelDownloadManager

    var body: some View {
        let installedIDs = Set(HardwareModelSelector.catalog.map(\.id).filter {
            if case .installed = downloadManager.state(for: $0) { true } else { false }
        })
        let status = LindenModelStatus(choice: model.modelChoice, installedIDs: installedIDs,
                                       physicalMemoryGB: HardwareModelSelector.currentPhysicalMemoryGB())
        return Section("Linden's Own Model") {
            switch status {
            case .active(let profile):
                Label("\(profile.displayName) answers suggestions", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("It runs on this Mac with MLX. To switch, choose another installed model below.")
                    .font(.caption).foregroundStyle(.secondary)
            case .installed(let profiles):
                ForEach(profiles) { profile in
                    HStack {
                        Text(profile.displayName)
                        Spacer()
                        Button("Use") { model.selectModel(.lindenModel(profileID: profile.id)) }
                    }
                }
                Text(stillInUse).font(.caption).foregroundStyle(.secondary)
            case .notInstalled(let recommended):
                Label("No Linden model is installed yet", systemImage: "arrow.down.circle")
                Text("\(recommended.displayName) suits this Mac "
                     + "(\(ModelProfile.formatDownloadSize(megabytes: recommended.estimatedDownloadMB))). "
                     + "Downloading it from Linden arrives in a later version. \(stillInUse)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// What answers suggestions until a Linden model is chosen.
    private var stillInUse: String {
        if case .lindenModel = model.modelChoice {
            "Until then, suggestions are off."
        } else {
            "Until then, \(model.modelChoice.displayName) stays in use."
        }
    }
}
