// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import LindenCore
import SwiftUI

/// How long Activity remembers changes.
struct HistorySettingsSection: View {
    let model: LindenModel

    var body: some View {
        Section("History") {
            Picker("Keep history for", selection: Binding(get: { model.historyRetention },
                                                          set: { model.setHistoryRetention($0) })) {
                ForEach(HistoryRetention.choices, id: \.self) { choice in
                    Text(choice.displayName).tag(choice)
                }
            }
            Text("Older changes are forgotten, with their file names, and can no longer be undone. "
                 + "You can also clear all history from Activity.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
