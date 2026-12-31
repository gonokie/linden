// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import LindenCore
import SwiftUI

struct ActivityView: View {
    let model: LindenModel
    @State private var undoProblem: String?
    @State private var confirmingClear = false
    @State private var filter = ActivityFilter()

    var body: some View {
        Group {
            if model.activity.isEmpty {
                ContentUnavailableView("No activity yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Every change Linden makes shows up here, and each one can be undone."))
            } else if filter.apply(to: model.activity).isEmpty {
                if let message = filter.emptyMessage {
                    ContentUnavailableView(message, systemImage: "line.3.horizontal.decrease.circle")
                } else {
                    ContentUnavailableView.search(text: filter.text)
                }
            } else {
                table
            }
        }
        .navigationTitle("Activity")
        .searchable(text: $filter.text, prompt: "File, rule, or folder")
        .toolbar {
            Picker("Show", selection: $filter.status) {
                ForEach(ActivityFilter.Status.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Show every change, only those still in place, or only those undone")
            Button("Clear History…", systemImage: "trash") { confirmingClear = true }
                .help("Forget every change Linden has made")
                .disabled(model.activity.isEmpty)
        }
        .confirmationDialog("Clear all history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive) { model.clearHistory() }
        } message: {
            Text("Linden forgets every change it has made. Files stay where they are, "
                 + "but these changes can no longer be undone.")
        }
        .alert("Can't undo", isPresented: Binding(get: { undoProblem != nil }, set: { if !$0 { undoProblem = nil } })) {
            Button("OK") { undoProblem = nil }
        } message: {
            Text(undoProblem ?? "")
        }
    }

    private var table: some View {
        List {
            ForEach(filter.apply(to: model.activity).groupedByRun()) { run in
                Section {
                    ForEach(run.entries) { entry in
                        ActivityRow(entry: entry, isBusy: model.isInProgress(entry.id),
                                    onUndo: { undo(entry) }, onReveal: { reveal(entry) })
                            .contextMenu { menu(for: entry) }
                    }
                } header: {
                    runHeader(run)
                }
            }
        }
        .listStyle(.inset)
    }

    private func runHeader(_ run: ActivityRun) -> some View {
        HStack {
            Text(run.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                .fontWeight(.semibold)
            Text(run.title).foregroundStyle(.secondary)
            Spacer()
            // Counted over all activity, not just what the search shows, so
            // the number matches what Undo Run will do.
            let inRun = model.activity.appliedCount(inRun: run.id)
            if inRun > 1 {
                Button("Undo Run (\(inRun))") { undoRun(run.id) }
                    .buttonStyle(.borderless)
                    .disabled(run.entries.contains { model.isInProgress($0.id) })
                    .help("Undo all \(inRun) changes still in place from this run")
            }
        }
        .font(.callout)
    }

    @ViewBuilder
    private func menu(for entry: HistoryEntry) -> some View {
        if entry.status == .applied {
            Button("Reveal in Finder") { reveal(entry) }
            Button("Undo") { undo(entry) }
            if model.activity.appliedCount(inRun: entry.runID) > 1 {
                Button("Undo Run") { undoRun(entry.runID) }
            }
        }
    }

    private func reveal(_ entry: HistoryEntry) {
        guard let found = model.locate(URL(fileURLWithPath: entry.resultPath)) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([found])
    }

    private func undo(_ entry: HistoryEntry) {
        Task {
            if let problem = await model.undo(entry.id) {
                undoProblem = "Linden didn't undo this because \(problem.explanation)."
            }
        }
    }

    private func undoRun(_ runID: UUID) {
        Task {
            if let report = await model.undoRun(runID), let problem = report.problem(in: model.activity) {
                undoProblem = problem
            }
        }
    }
}

/// One change: the file, where it went, and Undo / Reveal while it's in place.
struct ActivityRow: View {
    let entry: HistoryEntry
    let isBusy: Bool
    let onUndo: () -> Void
    let onReveal: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: entry.kind == .trash ? "trash" : "arrow.forward.circle")
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text((entry.originalPath as NSString).lastPathComponent)
                    .lineLimit(1).truncationMode(.middle)
                    .help(entry.originalPath)
                Text(entry.kind == .trash ? "Moved to the Trash" : "Moved to \(entry.destination)")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(entry.resultPath)
            }
            Spacer()
            if entry.status == .applied {
                Button("Reveal in Finder", systemImage: "magnifyingglass", action: onReveal)
                    .labelStyle(.iconOnly)
                    .help("Show this file in Finder")
                Button("Undo", action: onUndo).disabled(isBusy)
            } else {
                Text("Undone").font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.borderless)
        .opacity(entry.status == .applied ? 1 : 0.55)
        .padding(.vertical, 2)
    }
}
