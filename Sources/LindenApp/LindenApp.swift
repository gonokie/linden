// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import LindenCore
import LindenModels
import SwiftUI

/// Creates the model once. If settings or history can't be opened, the
/// window explains why instead of starting with nothing.
@MainActor
final class Bootstrap {
    let result: Result<LindenModel, any Error>

    init() {
        result = Result { try LindenModel.live(suggesterFactory: ModelFactory.resolve) }
        if case .success(let model) = result { model.startWatching() }
    }

    var model: LindenModel? { try? result.get() }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Built with SwiftPM there is no app bundle yet, so ask to be a
        // regular app with a Dock icon and bring the window forward.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()

        // Developer aid: LINDEN_SNAPSHOT=/path/to/file.png draws the main
        // window into that file and quits. Needs no screen-recording access.
        if let path = ProcessInfo.processInfo.environment["LINDEN_SNAPSHOT"], !path.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                Self.snapshotMainWindow(to: URL(fileURLWithPath: path))
                NSApp.terminate(nil)
            }
        }
    }

    @MainActor
    private static func snapshotMainWindow(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 }),
              let view = window.contentView?.superview ?? window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

@main
struct LindenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var bootstrap = Bootstrap()

    var body: some Scene {
        // The main window is the primary interface (docs/OBJECTIVES.md #3).
        // One window: Open Linden brings it forward instead of adding another.
        Window("Linden", id: "main") {
            Group {
                switch bootstrap.result {
                case .success(let model):
                    MainView(model: model)
                case .failure(let error):
                    ContentUnavailableView("Linden couldn't start", systemImage: "exclamationmark.triangle",
                                           description: Text(String(describing: error)))
                }
            }
            .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1100, height: 720)

        // A convenience, not the app.
        MenuBarExtra("Linden", systemImage: "tree") {
            MenuBarContent(model: bootstrap.model)
        }

        Settings {
            if let model = bootstrap.model {
                SettingsView(model: model)
            }
        }
    }
}

struct MenuBarContent: View {
    let model: LindenModel?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let model {
            Text(model.statusSummary)
            Divider()
        }
        Button("Open Linden") {
            openWindow(id: "main")
            NSApp.activate()
        }
        if let model {
            Button(model.waitingSuggestionCount > 0 ? "Review Suggestions…" : "Suggestions…") {
                openWindow(id: "main")
                NSApp.activate()
                NotificationCenter.default.post(name: .lindenShowSuggestions, object: nil)
            }
            Button(model.isWatching ? "Pause Watching" : "Resume Watching") {
                model.isWatching ? model.stopWatching() : model.startWatching()
            }
        }
        Divider()
        Button("Quit Linden") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
