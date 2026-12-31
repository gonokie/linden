// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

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

    private var content: some View {
        Form {
            Section {
                Picker("Folder", selection: $folderID) {
                    ForEach(model.folders) { Text($0.url.lastPathComponent).tag(Optional($0.id)) }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(model.modelChoice.displayName) looks at files no rule matches and suggests where they belong. "
                             + "It runs on this Mac, and nothing moves until you approve it.")
                        Text("While Linden is watching, suggestions are prepared in the background as files arrive.")
                    }
                    .font(.caption).foregroundStyle(.secondary)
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
                    Section {
                        ForEach(suggestions) { suggestion in
                            SuggestionRow(suggestion: suggestion, isBusy: model.isInProgress(suggestion.id),
                                          onQuickLook: { quickLook = model.locate(suggestion.source) },
                                          onMakeRule: { ruleDraft = model.ruleDraft(from: suggestion, alongside: suggestions) },
                                          onApprove: { Task { await model.approve([suggestion.id], in: folderID) } },
                                          onDismiss: { model.dismiss(suggestion.id, in: folderID) })
                                .fileActions(for: suggestion.source, model: model, quickLook: $quickLook)
                        }
                    } header: {
                        HStack {
                            Text("\(suggestions.count) suggestions")
                            Spacer()
                            let confident = suggestions.filter { $0.confidence == .high && !model.isInProgress($0.id) }
                                .map(\.id)
                            Button("Approve \(confident.count) High-Confidence") {
                                Task { await model.approve(confident, in: folderID) }
                            }
                            .disabled(confident.isEmpty)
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

struct SuggestionRow: View {
    let suggestion: Suggestion
    /// Approving is under way: don't offer to approve or dismiss it again.
    let isBusy: Bool
    let onQuickLook: () -> Void
    let onMakeRule: () -> Void
    let onApprove: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(suggestion.source.lastPathComponent).fontWeight(.medium)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(suggestion.folderName)
                    if suggestion.isNewFolder { Badge(text: "New folder", color: .blue) }
                    Badge(text: suggestion.confidence.rawValue.capitalized, color: color)
                }
                if !suggestion.reason.isEmpty {
                    Text(suggestion.reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Quick Look", systemImage: "eye", action: onQuickLook)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Look at this file before deciding")
            Button("Turn into Rule…", systemImage: "wand.and.stars", action: onMakeRule)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Make a rule that always files files like this one here; you can review it first")
            Button("Dismiss", action: onDismiss).disabled(isBusy)
            Button("Approve", action: onApprove).buttonStyle(.borderedProminent).disabled(isBusy)
        }
    }

    private var color: Color {
        switch suggestion.confidence {
        case .high: .green
        case .medium: .orange
        case .low: .secondary
        }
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
