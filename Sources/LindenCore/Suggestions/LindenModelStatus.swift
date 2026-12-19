// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

/// Where the "Linden's Own Model" backend stands, for Settings.
public enum LindenModelStatus: Equatable, Sendable {
    /// This model answers suggestions now.
    case active(ModelProfile)
    /// Installed, but another backend is in use; in catalog order.
    case installed([ModelProfile])
    /// Nothing installed; the model that suits this Mac best.
    case notInstalled(recommended: ModelProfile)

    public init(choice: ModelChoice, installedIDs: Set<String>, physicalMemoryGB: Int) {
        let installed = HardwareModelSelector.catalog.filter { installedIDs.contains($0.id) }
        if case .lindenModel(let id) = choice, let active = installed.first(where: { $0.id == id }) {
            self = .active(active)
        } else if installed.isEmpty {
            self = .notInstalled(recommended: HardwareModelSelector.selectModel(physicalMemoryGB: physicalMemoryGB))
        } else {
            self = .installed(installed)
        }
    }
}
