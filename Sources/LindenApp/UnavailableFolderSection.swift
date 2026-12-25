// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import LindenCore
import SwiftUI

/// Shown above a watched folder that can't be watched: what's wrong, and
/// how to fix it.
struct UnavailableFolderSection: View {
    let model: LindenModel
    let folder: WatchedFolder
    @State private var locating = false

    var body: some View {
        let availability = model.availability(of: folder.id)
        if let problem = availability.problem {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(explanation(availability))
                    .foregroundStyle(.secondary)
                HStack {
                    if case .moved(let found) = availability {
                        Button("Use New Location") { model.relocateFolder(folder.id, to: found) }
                            .help(found.path)
                    }
                    Button("Locate…") { locating = true }
                    Spacer()
                    Button("Stop Watching", role: .destructive) { model.removeFolder(folder.id) }
                }
            }
            .fileImporter(isPresented: $locating, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { model.relocateFolder(folder.id, to: url) }
            }
        }
    }

    private func explanation(_ availability: FolderAvailability) -> String {
        switch availability {
        case .driveNotConnected:
            "Linden will start watching again when the drive is connected."
        case .moved(let found):
            "It looks like this folder is now at \((found.path as NSString).abbreviatingWithTildeInPath). "
                + "Linden won't follow it there until you say so."
        case .missing, .available:
            "Linden can't find this folder, so its rules aren't running. Locate it if it was renamed or moved."
        }
    }
}
