// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import LindenCore
import QuickLook
import SwiftUI

struct FolderDetailView: View {
    let model: LindenModel
    let folder: WatchedFolder

    @State private var editing: RuleDraft?
    @State private var preview: Plan?
    @State private var pendingRun: Plan?
    @State private var running = false
    @State private var lastRun: RunReport?
    @State private var quickLook: URL?
    @State private var deleting: Rule?

    var body: some View {
        Form {
            UnavailableFolderSection(model: model, folder: folder)

            Section {
                LabeledContent("Folder") {
                    HStack {
                        Text((folder.url.path as NSString).abbreviatingWithTildeInPath)
                            .textSelection(.enabled)
                            .truncationMode(.middle)
                            .lineLimit(1)
                        Button("Reveal in Finder", systemImage: "folder") {
                            guard let found = model.locate(folder.url) else { return }
                            NSWorkspace.shared.activateFileViewerSelecting([found])
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Show this folder in Finder")
                    }
                }
                Toggle("Organize files automatically",
                       isOn: Binding(get: { folder.isEnabled }, set: { model.setEnabled($0, for: folder.id) }))
                    .help("Applies the rules to files already here and to new ones as they arrive. Use Preview to see what would move.")
            }

            Section {
                if folder.rules.isEmpty {
                    Text("No rules yet. Add one to tell Linden where files go.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(folder.rules.enumerated()), id: \.element.id) { index, rule in
                    RuleRow(rule: rule, canMoveUp: index > 0, canMoveDown: index < folder.rules.count - 1,
                            onToggle: { model.setRuleEnabled($0, rule.id, in: folder.id) },
                            onEdit: { editing = RuleDraft(rule) },
                            onMoveUp: { model.moveRule(in: folder.id, from: index, to: index - 1) },
                            onMoveDown: { model.moveRule(in: folder.id, from: index, to: index + 1) },
                            onDelete: { deleting = rule })
                        .draggable(rule.id.uuidString)
                        .dropDestination(for: String.self) { dropped, _ in
                            guard let id = dropped.first.flatMap(UUID.init(uuidString:)), id != rule.id else { return false }
                            model.moveRule(id, onto: rule.id, in: folder.id)
                            return true
                        }
                }
            } header: {
                HStack {
                    Text("Rules")
                    Text("The first matching rule wins").foregroundStyle(.secondary)
                    Spacer()
                    Menu("Add Rule…") {
                        Button("New Rule…") { editing = RuleDraft() }
                        Divider()
                        Section("Start from") {
                            ForEach(RulePreset.allCases) { preset in
                                Button("\(preset.title)…") { editing = preset.draft }
                            }
                        }
                    } primaryAction: {
                        editing = RuleDraft()
                    }
                    .fixedSize()
                }
            }

            Section("Preview") {
                if let preview {
                    PlanList(plan: preview, model: model, quickLook: $quickLook)
                } else {
                    Text("Preview shows what the rules would do to the files here right now. Nothing is changed.")
                        .foregroundStyle(.secondary)
                }
            }

            if let lastRun {
                Section("Last run") {
                    Text("\(lastRun.applied.count) done, \(lastRun.failures.count) failed. Each change can be undone in Activity.")
                    ForEach(lastRun.failures, id: \.self) { failure in
                        Label("\(failure.source.lastPathComponent): \(failure.reason.explanation)",
                              systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .quickLookPreview($quickLook)
        .navigationTitle(folder.url.lastPathComponent)
        .onAppear { if ScreenshotPage.current == .preview { preview = plan() } }
        .onChange(of: folder.rules) { preview = nil }
        .toolbar {
            ToolbarItemGroup {
                Button("Preview", systemImage: "eye") { preview = plan() }
                    .labelStyle(.titleAndIcon)
                    .help("Show what the rules would do, without changing anything")
                Button("Run Now", systemImage: "play.fill") {
                    guard let planned = plan() else { return }
                    if planned.steps.isEmpty {
                        preview = planned
                    } else {
                        pendingRun = planned
                    }
                }
                    .labelStyle(.titleAndIcon)
                    .disabled(running || folder.rules.isEmpty)
                    .help("Apply the rules to the files here now")
            }
        }
        .sheet(item: $editing) { draft in
            RuleEditorView(draft: draft, model: model, folderID: folder.id,
                           onSave: { rule in
                               model.saveRule(rule, in: folder.id)
                               editing = nil
                           },
                           onCancel: { editing = nil })
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Rule", role: .destructive) {
                if let rule = deleting { model.deleteRule(rule.id, in: folder.id) }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("Files it already moved stay where they are, and those changes can still be undone in Activity.")
        }
        .confirmationDialog(runQuestion, isPresented: Binding(get: { pendingRun != nil }, set: { if !$0 { pendingRun = nil } })) {
            Button("Run Now") { runNow() }
            Button("Cancel", role: .cancel) { pendingRun = nil }
        } message: {
            Text("Every change is recorded and can be undone from Activity.")
        }
    }

    private var runQuestion: String {
        let count = pendingRun?.steps.count ?? 0
        return count == 1 ? "Organize 1 file now?" : "Organize \(count) files now?"
    }

    private func plan() -> Plan? {
        do {
            return try model.preview(folder.id)
        } catch {
            model.lastError = "Couldn't read \(folder.url.lastPathComponent): \(error.localizedDescription)"
            return nil
        }
    }

    private func runNow() {
        guard let confirmed = pendingRun else { return }
        pendingRun = nil
        running = true
        Task {
            lastRun = await model.execute(confirmed)
            preview = nil
            running = false
        }
    }
}

struct RuleRow: View {
    let rule: Rule
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .help("Drag onto another rule to reorder")
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.name).fontWeight(.medium)
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            .opacity(rule.isEnabled ? 1 : 0.5)
            Spacer()
            Toggle(rule.isEnabled ? "On" : "Off", isOn: Binding(get: { rule.isEnabled }, set: { onToggle($0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .help(rule.isEnabled ? "Turn this rule off" : "Turn this rule on")
            Button("Edit…", action: onEdit)
                .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onEdit)
        .contextMenu {
            Button("Edit…", action: onEdit)
            Button(rule.isEnabled ? "Turn Off" : "Turn On") { onToggle(!rule.isEnabled) }
            Divider()
            Button("Move Up", action: onMoveUp).disabled(!canMoveUp)
            Button("Move Down", action: onMoveDown).disabled(!canMoveDown)
            Divider()
            Button("Delete…", role: .destructive, action: onDelete)
        }
        .accessibilityActions {
            if canMoveUp { Button("Move Up", action: onMoveUp) }
            if canMoveDown { Button("Move Down", action: onMoveDown) }
            Button("Delete…", action: onDelete)
        }
    }

    private var summary: String {
        let joiner = rule.match == .all ? " and " : " or "
        let conditions = rule.conditions.map(describe).joined(separator: joiner)
        let action = switch rule.action {
        case .moveToSubfolder(let template): "move to \(template)"
        case .moveToFolder(let path, let template): "move to \(template.map { "\(path)/\($0)" } ?? path)"
        case .trash: "move to the Trash"
        }
        return "If \(conditions), \(action)"
    }

    private func describe(_ condition: Condition) -> String {
        switch condition {
        case .nameContains(let text): "name contains “\(text)”"
        case .nameStartsWith(let text): "name starts with “\(text)”"
        case .nameEndsWith(let text): "name ends with “\(text)”"
        case .extensionIs(let list): "extension is \(list.joined(separator: "/"))"
        case .kindIs(let kind): "kind is \(kind.folderName)"
        case .sizeAtLeast(let bytes): "size ≥ \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        case .sizeAtMost(let bytes): "size ≤ \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        case .modifiedBefore(let days), .addedBefore(let days), .createdBefore(let days), .openedBefore(let days):
            "\(Self.dateWord(condition)) over \(days) days ago"
        case .modifiedWithin(let days), .addedWithin(let days), .createdWithin(let days), .openedWithin(let days):
            "\(Self.dateWord(condition)) in the last \(days) days"
        case .downloadedFrom(let site): "downloaded from \(site)"
        }
    }

    /// Which date a condition talks about, in the words the rest of the UI uses.
    private static func dateWord(_ condition: Condition) -> String {
        switch condition {
        case .addedBefore, .addedWithin: "added"
        case .createdBefore, .createdWithin: "created"
        case .openedBefore, .openedWithin: "opened"
        default: "modified"
        }
    }
}

struct PlanList: View {
    let plan: Plan
    let model: LindenModel
    @Binding var quickLook: URL?

    var body: some View {
        let unmatched = plan.skipped.filter { $0.reason == .noMatchingRule }.count
        if plan.steps.isEmpty && plan.skipped.count == unmatched {
            Text(unmatched == 0 ? "The folder is empty." : "No files match any rule (\(unmatched) checked).")
                .foregroundStyle(.secondary)
        }
        ForEach(plan.steps, id: \.self) { step in
            HStack {
                Text(step.source.lastPathComponent)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                switch step.operation {
                case .move(let target):
                    Text((target.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary)
                case .trash:
                    Text("Trash").foregroundStyle(.secondary)
                }
                Spacer()
                Text(step.ruleName).font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .fileActions(for: step.source, model: model, quickLook: $quickLook)
        }
        ForEach(plan.skipped.filter { $0.reason != .noMatchingRule }, id: \.self) { skip in
            Label("\(skip.url.lastPathComponent): \(skip.reason.explanation)", systemImage: "forward.fill")
                .foregroundStyle(.secondary)
        }
        if unmatched > 0 && !plan.steps.isEmpty {
            Text("\(unmatched) other files don't match any rule and stay where they are.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
