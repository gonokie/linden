// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

extension SuggestionResult {
    /// What to tell the user when the run stopped before every file was
    /// looked at, or nil when it didn't.
    public var stopNote: String? {
        guard wasRateLimited else { return nil }
        let files = filesWaiting == 1 ? "1 file wasn't" : "\(filesWaiting) files weren't"
        return "Stopped early: the model is limiting requests, so \(files) looked at. Try again in a few minutes."
    }
}
