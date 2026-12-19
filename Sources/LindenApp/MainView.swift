// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import LindenCore
import SwiftUI

enum SidebarSelection: Hashable {
    case folder(WatchedFolder.ID)
    case activity
    case suggestions
}

struct MainView: View {
    @Bindable var model: LindenModel
    @State private var selection: SidebarSelection? = .activity
    @State private var choosingFolder = false

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result, model.addFolder(url), let added = model.folders.last else { return }
            selection = .folder(added.id)
        }
        .onAppear {
            if let first = model.folders.first { selection = .folder(first.id) }
            switch ScreenshotPage.current {
            case .suggestions: selection = .suggestions
            case .activity: selection = .activity
            case .preview, nil: break
            }
            model.retryRateLimitedFolders()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.retryRateLimitedFolders()
        }
        .onReceive(NotificationCenter.default.publisher(for: .lindenShowSuggestions)) { _ in
            selection = .suggestions
        }
        .alert("Linden", isPresented: errorShown) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
    }

    private var errorShown: Binding<Bool> {
        Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section("Folders") {
                ForEach(model.folders) { folder in
                    Label(folder.url.lastPathComponent, systemImage: folder.isEnabled ? "folder.fill" : "folder")
                        .foregroundStyle(folder.isEnabled ? .primary : .secondary)
                        .badge(model.suggestions(for: folder.id).count)
                        .help(folder.url.path)
                        .tag(SidebarSelection.folder(folder.id))
                        .contextMenu {
                            Button(folder.isEnabled ? "Pause This Folder" : "Resume This Folder") {
                                model.setEnabled(!folder.isEnabled, for: folder.id)
                            }
                            Button("Stop Watching", role: .destructive) { model.removeFolder(folder.id) }
                        }
                }
                Button {
                    choosingFolder = true
                } label: {
                    Label("Add Folder…", systemImage: "plus")
                }
                .buttonStyle(.borderless)
            }
            Section("Linden") {
                Label("Activity", systemImage: "clock.arrow.circlepath").tag(SidebarSelection.activity)
                Label("Suggestions", systemImage: "sparkles")
                    .badge(model.waitingSuggestionCount)
                    .tag(SidebarSelection.suggestions)
            }
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        .safeAreaInset(edge: .bottom) { watchingStatus }
    }

    private var watchingStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let configError = model.configError {
                Label(configError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Toggle(isOn: Binding(get: { model.isWatching },
                                 set: { $0 ? model.startWatching() : model.stopWatching() })) {
                Text(model.isWatching ? "Watching folders" : "Paused")
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(12)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .folder(let id):
            if let folder = model.folders.first(where: { $0.id == id }) {
                FolderDetailView(model: model, folder: folder)
                    .id(folder.id)
            } else {
                ContentUnavailableView("No folder selected", systemImage: "folder")
            }
        case .suggestions:
            SuggestionsView(model: model)
        case .activity, nil:
            ActivityView(model: model)
        }
    }
}

extension Notification.Name {
    /// Posted by the menu bar extra to open the Suggestions page.
    static let lindenShowSuggestions = Notification.Name("dev.gonokie.linden.showSuggestions")
}

/// Developer aid for README screenshots (scripts/screenshots.sh):
/// LINDEN_SCREENSHOT_PAGE=preview|suggestions|activity opens that page.
enum ScreenshotPage: String {
    case preview, suggestions, activity

    static var current: ScreenshotPage? {
        ProcessInfo.processInfo.environment["LINDEN_SCREENSHOT_PAGE"].flatMap(ScreenshotPage.init(rawValue:))
    }
}
