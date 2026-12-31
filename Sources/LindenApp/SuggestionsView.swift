// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import LindenCore
import QuickLook
import SwiftUI

struct SuggestionsView: View {
    let model: LindenModel
    @State private var folderID: WatchedFolder.ID?
    @State private var quickLook: URL?
    @State private var ruleDraft: RuleDraft?

    var body: some View {
        Group {
            if let reason = model.suggestionsUnavailableReason {
                ContentUnavailableView {
                    Label("Suggestions aren't available", systemImage: "sparkles")
                } description: {
                    Text(reason)
                } actions: {
                    SettingsLink { Text("Model Settings…") }
                }
            } else if model.folders.isEmpty {
                ContentUnavailableView("Add a folder first", systemImage: "folder.badge.plus",
                                       description: Text("Suggestions are made for files your rules don't cover."))
            } else {
                content
            }
        }
        .navigationTitle("Suggestions")
        .onAppear { keepFolderSelected(model.folders.map(\.id)) }
        .onChange(of: model.folders.map(\.id)) { _, ids in keepFolderSelected(ids) }
    }

    /// The picker shows a folder that still exists, even after one is removed.
    private func keepFolderSelected(_ ids: [WatchedFolder.ID]) {
        if folderID.map(ids.contains) != true { folderID = ids.first }
    }

    private func reveal(_ url: URL) {
        guard let found = model.locate(url) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([found])
    }

    private var content: some View {
        Form {
            Section {
                Picker("Folder", selection: $folderID) {
                    ForEach(model.folders) { Text($0.url.lastPathComponent).tag(Optional($0.id)) }
                }
                HStack {
                    Text("\(model.modelChoice.displayName) suggests homes for files no rule matches. Nothing moves until you approve.")
                        .font(.caption).foregroundStyle(.secondary)
                        .help("It runs on this Mac. While Linden is watching, suggestions are prepared in the background as files arrive.")
                    Spacer()
                    SettingsLink { Text("Model…") }
                    if let folderID, let status = model.suggestionStatus(for: folderID) {
                        ProgressView().controlSize(.small)
                        Text(status).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Button("Find Suggestions") {
                        guard let folderID else { return }
                        Task { await model.findSuggestions(in: folderID) }
                    }
                    .disabled(folderID.map(model.isFinding) ?? true)
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        guard let folderID else { return }
                        Task { await model.refreshSuggestions(in: folderID) }
                    }
                    .labelStyle(.iconOnly)
                    .help("Forget remembered suggestions and ask again about every file, "
                          + "for example after adding or reorganizing folders")
                    .disabled(folderID.map(model.isFinding) ?? true)
                }
            }

            if let folderID {
                let suggestions = model.suggestions(for: folderID)
                if !suggestions.isEmpty {
                    let groups = suggestions.groupedByFolder()
                    Section {
                        HStack {
                            Text("\(suggestions.count) \(suggestions.count == 1 ? "suggestion" : "suggestions") "
                                 + "for \(groups.count) \(groups.count == 1 ? "folder" : "folders")")
                            Spacer()
                            let confident = suggestions.filter { $0.confidence == .high && !model.isInProgress($0.id) }
                                .map(\.id)
                            Button("Approve \(confident.count) High-Confidence") {
                                Task { await model.approve(confident, in: folderID) }
                            }
                            .disabled(confident.isEmpty)
                        }
                    }
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.suggestions) { suggestion in
                                SuggestionRow(suggestion: suggestion, isBusy: model.isInProgress(suggestion.id),
                                              onQuickLook: { quickLook = model.locate(suggestion.source) },
                                              onReveal: { reveal(suggestion.source) },
                                              onMakeRule: { ruleDraft = model.ruleDraft(from: suggestion, alongside: suggestions) },
                                              onApprove: { Task { await model.approve([suggestion.id], in: folderID) } },
                                              onDismiss: { model.dismiss(suggestion.id, in: folderID) })
                            }
                        } header: {
                            SuggestionGroupHeader(group: group, isBusy: group.suggestions.contains { model.isInProgress($0.id) },
                                                  onApproveAll: {
                                                      Task { await model.approve(group.suggestions.map(\.id), in: folderID) }
                                                  },
                                                  onDismissAll: {
                                                      group.suggestions.forEach { model.dismiss($0.id, in: folderID) }
                                                  })
                        }
                    }
                }
                DismissedSection(model: model, folderID: folderID)
                let problems = model.suggestionProblems(for: folderID)
                if !problems.isEmpty {
                    Section("Skipped") {
                        ForEach(problems, id: \.self) { problem in
                            Label("\(problem.url.lastPathComponent): \(problem.message)", systemImage: "exclamationmark.circle")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .quickLookPreview($quickLook)
        .sheet(item: $ruleDraft) { draft in
            if let folderID {
                RuleEditorView(draft: draft, model: model, folderID: folderID,
                               onSave: { rule in
                                   model.saveRule(rule, in: folderID)
                                   ruleDraft = nil
                               },
                               onCancel: { ruleDraft = nil })
            }
        }
    }
}

/// Files the user dismissed, which stay hidden until they change, with a
/// way to bring each one back.
struct DismissedSection: View {
    let model: LindenModel
    let folderID: WatchedFolder.ID

    var body: some View {
        let dismissed = model.dismissedFiles(in: folderID)
        if !dismissed.isEmpty {
            Section {
                DisclosureGroup("Dismissed (\(dismissed.count))") {
                    ForEach(dismissed, id: \.self) { url in
                        HStack {
                            Text(url.lastPathComponent)
                            Spacer()
                            Button("Restore") { Task { await model.restoreDismissed(url, in: folderID) } }
                                .help("Suggest a folder for this file again")
                        }
                    }
                }
            } footer: {
                Text("Dismissed files stay hidden until they change.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// One folder's suggestions: its name, whether it's new, how many files,
/// and buttons to approve or dismiss them all.
struct SuggestionGroupHeader: View {
    let group: SuggestionGroup
    let isBusy: Bool
    let onApproveAll: () -> Void
    let onDismissAll: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: group.isNewFolder ? "folder.badge.plus" : "folder")
            Text(group.folderName).fontWeight(.semibold)
            if group.isNewFolder { Badge(text: "New folder", color: .blue) }
            Text("\(group.suggestions.count) \(group.suggestions.count == 1 ? "file" : "files")").foregroundStyle(.secondary)
            Spacer()
            if group.suggestions.count > 1 {
                Button("Dismiss All", action: onDismissAll).disabled(isBusy)
                Button("Approve All (\(group.suggestions.count))", action: onApproveAll).disabled(isBusy)
            }
        }
        .buttonStyle(.borderless)
    }
}

struct SuggestionRow: View {
    let suggestion: Suggestion
    /// Approving is under way: don't offer to approve or dismiss it again.
    let isBusy: Bool
    let onQuickLook: () -> Void
    let onReveal: () -> Void
    let onMakeRule: () -> Void
    let onApprove: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: suggestion.source.path))
                .resizable()
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(suggestion.source.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    // High is the usual case; only say so when it's less sure.
                    if suggestion.confidence != .high {
                        Badge(text: suggestion.confidence.rawValue.capitalized, color: color)
                    }
                }
                if !suggestion.reason.isEmpty {
                    Text(suggestion.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Button("Quick Look", systemImage: "eye", action: onQuickLook)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Look at this file before deciding")
            Button("Dismiss", action: onDismiss).disabled(isBusy)
            Button("Approve", action: onApprove).buttonStyle(.borderedProminent).disabled(isBusy)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Quick Look", action: onQuickLook)
            Button("Reveal in Finder", action: onReveal)
            Divider()
            Button("Turn into Rule…", action: onMakeRule)
            Divider()
            Button("Approve", action: onApprove).disabled(isBusy)
            Button("Dismiss", action: onDismiss).disabled(isBusy)
        }
    }

    private var color: Color {
        suggestion.confidence == .medium ? .orange : .secondary
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
