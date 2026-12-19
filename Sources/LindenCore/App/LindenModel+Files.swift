// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension LindenModel {
    /// The file to show in Quick Look or Finder, or nil with an explanation
    /// when it has moved or vanished since the list was made.
    public func locate(_ url: URL) -> URL? {
        if FileManager.default.fileExists(atPath: url.path) { return url }
        lastError = "\(url.lastPathComponent) is no longer where Linden found it. It may have been moved or deleted."
        return nil
    }
}
