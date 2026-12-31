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
    @State private var selection: Set<HistoryEntry.ID> = []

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
        Table(filter.apply(to: model.activity), selection: $selection) {
            TableColumn("When") { entry in
                Text(entry.date, format: .dateTime.month(.abbreviated).day().hour().minute())
            }
            .width(min: 110, ideal: 130)
            TableColumn("File") { entry in
                Text((entry.originalPath as NSString).lastPathComponent)
                    .help(entry.originalPath)
            }
            TableColumn("What happened") { entry in
                Text(entry.kind == .trash ? "Moved to the Trash" : "Moved to \(folderName(entry.resultPath))")
                    .help(entry.resultPath)
            }
            TableColumn("Rule") { entry in
                Text(entry.ruleName).foregroundStyle(.secondary)
            }
            TableColumn("") { entry in actions(for: entry) }
                .width(min: 150, ideal: 190)
        }
        .contextMenu(forSelectionType: HistoryEntry.ID.self) { ids in
            if let id = ids.first, let entry = model.activity.first(where: { $0.id == id }) {
                menu(for: entry)
            }
        }
    }

    @ViewBuilder
    private func actions(for entry: HistoryEntry) -> some View {
        if entry.status == .applied {
            HStack {
                Button("Undo") { undo(entry) }
                    .disabled(model.isInProgress(entry.id))
                let inRun = model.activity.appliedCount(inRun: entry.runID)
                if inRun > 1 {
                    Button("Undo Run (\(inRun))") { undoRun(entry.runID) }
                        .disabled(model.isInProgress(entry.id))
                        .help("Undo all \(inRun) changes Linden made at the same time as this one")
                }
                Button("Reveal", systemImage: "magnifyingglass") { reveal(entry) }
                    .labelStyle(.iconOnly)
                    .help("Show this file in Finder")
            }
            .buttonStyle(.borderless)
        } else {
            Text("Undone").foregroundStyle(.secondary)
        }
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

    private func folderName(_ path: String) -> String {
        (URL(fileURLWithPath: path).deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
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
