// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Which file this is (device + inode) and what state it was in (size and
/// modification time to the nanosecond). Taken when planning and compared
/// right before acting, and again before Undo, so Linden never acts on a file
/// that changed or was swapped in the meantime.
public struct FileSnapshot: Hashable, Sendable, Codable {
    public let device: UInt64
    public let inode: UInt64
    public let size: Int64
    public let modifiedNanoseconds: Int64

    public init(device: UInt64, inode: UInt64, size: Int64, modifiedNanoseconds: Int64) {
        self.device = device
        self.inode = inode
        self.size = size
        self.modifiedNanoseconds = modifiedNanoseconds
    }

    /// The snapshot of a regular file, without following symbolic links.
    /// Nil for anything else, including a missing file or a link.
    public static func take(_ url: URL) -> FileSnapshot? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return FileSnapshot(
            device: UInt64(UInt32(bitPattern: info.st_dev)),
            inode: info.st_ino,
            size: info.st_size,
            modifiedNanoseconds: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        )
    }
}
