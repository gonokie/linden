// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import LindenCore
import SwiftUI

struct ActivityView: View {
    let model: LindenModel
    @State private var undoProblem: String?
    @State private var confirmingClear = false

    var body: some View {
        Group {
            if model.activity.isEmpty {
                ContentUnavailableView("No activity yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Every change Linden makes shows up here, and each one can be undone."))
            } else {
                Table(model.activity) {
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
                    TableColumn("") { entry in
                        if entry.status == .applied {
                            Button("Undo") { undo(entry) }
                                .disabled(model.isInProgress(entry.id))
                        } else {
                            Text("Undone").foregroundStyle(.secondary)
                        }
                    }
                    .width(70)
                }
            }
        }
        .navigationTitle("Activity")
        .toolbar {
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

    private func folderName(_ path: String) -> String {
        (URL(fileURLWithPath: path).deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    private func undo(_ entry: HistoryEntry) {
        Task {
            if let problem = await model.undo(entry.id) {
                undoProblem = "Linden didn't undo this because \(problem.explanation)."
            }
        }
    }
}
