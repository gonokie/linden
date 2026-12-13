// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Whether a file is still being written by someone else.
///
/// macOS has no "writer closed the file" event, so we rely on the conventions
/// apps use. Moving a file mid-write leaves a truncated copy behind. The
/// Finder-date and Firefox conventions are documented by Forel; this is an
/// independent implementation.
enum FileReadiness {
    /// Finder (and AirDrop) give a file being copied this creation date,
    /// 1946-02-14 08:34:56 UTC, and restore the real one when done.
    static let finderBusyDate = Date(timeIntervalSince1970: -753_549_904)
    /// The marker has been written in local time, so allow any time zone.
    private static let finderBusyTolerance: TimeInterval = 24 * 60 * 60

    /// Extensions browsers use while a download is in progress.
    private static let partialDownloadExtensions: Set<String> = [
        "crdownload", "part", "download", "partial", "opdownload",
    ]

    static func isBusy(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey]) else { return false }
        return isBusy(url, created: values.creationDate ?? .distantPast, size: values.fileSize ?? 0)
    }

    static func isBusy(_ url: URL, created: Date, size: Int) -> Bool {
        if abs(created.timeIntervalSince(finderBusyDate)) <= finderBusyTolerance { return true }
        if partialDownloadExtensions.contains(url.pathExtension.lowercased()) { return true }
        // Firefox reserves the final name with an empty file, downloads into
        // "<name>.part", then renames over it.
        if size == 0 {
            let part = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".part")
            if FileManager.default.fileExists(atPath: part.path) { return true }
        }
        return false
    }
}
