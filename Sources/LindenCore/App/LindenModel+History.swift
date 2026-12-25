// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension LindenModel {
    /// Keeps history for `retention` from now on, saves the choice, and
    /// prunes right away.
    public func setHistoryRetention(_ retention: HistoryRetention) {
        if let configError { lastError = configError; return }
        do {
            try config.save(AppConfig(folders: folders, modelChoice: modelChoice, historyRetention: retention))
        } catch {
            lastError = "Couldn't save settings: \(error.localizedDescription)"
            return
        }
        historyRetention = retention
        pruneHistory()
    }

    /// Removes history older than the retention time, then refreshes Activity.
    public func pruneHistory(now: Date = Date()) {
        if let cutoff = historyRetention.cutoff(now: now) {
            do {
                try history.deleteEntries(before: cutoff)
            } catch {
                lastError = "Couldn't remove old history: \(error)"
            }
        }
        refreshActivity()
    }

    /// Forgets every change Linden made. Files stay where they are; the
    /// changes just can't be undone any more.
    public func clearHistory() {
        do {
            try history.deleteAll()
        } catch {
            lastError = "Couldn't clear history: \(error)"
        }
        refreshActivity()
    }

    /// Prunes again every `interval` (a day in the app); stops once the
    /// model is gone.
    func schedulePruning(every interval: Duration) {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self else { return }
                pruneHistory()
            }
        }
    }
}
