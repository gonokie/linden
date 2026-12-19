// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import LindenCore
import SwiftUI

/// Quick Look and Reveal in Finder for a file in a list. Files that have
/// moved or vanished are explained instead of failing silently.
struct FileActions: ViewModifier {
    let url: URL
    let model: LindenModel
    @Binding var quickLook: URL?

    func body(content: Content) -> some View {
        content.contextMenu {
            Button("Quick Look") { quickLook = model.locate(url) }
            Button("Reveal in Finder") {
                guard let found = model.locate(url) else { return }
                NSWorkspace.shared.activateFileViewerSelecting([found])
            }
        }
    }
}

extension View {
    func fileActions(for url: URL, model: LindenModel, quickLook: Binding<URL?>) -> some View {
        modifier(FileActions(url: url, model: model, quickLook: quickLook))
    }
}
