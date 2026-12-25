// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// Plain-language wording shared by the app and the `linden` tool.

extension SkipReason {
    public var explanation: String {
        switch self {
        case .busy: "still being written"
        case .symbolicLink: "symbolic link"
        case .notARegularFile: "not a regular file"
        case .noMatchingRule: "no matching rule"
        case .alreadyInPlace: "already in place"
        case .invalidDestination(let detail): "invalid destination: \(detail)"
        case .unreadable(let detail): "couldn't read it: \(detail)"
        }
    }
}

extension ExecutionFailureReason {
    public var explanation: String {
        switch self {
        case .unverifiable: "couldn't verify the file"
        case .sourceChanged: "the file changed since it was planned"
        case .destinationExists: "something with that name already exists there"
        case .unsafeDestination(let detail): "unsafe destination: \(detail)"
        case .io(let detail): detail
        }
    }
}

extension UndoError {
    public var explanation: String {
        switch self {
        case .notFound: "no such history entry"
        case .notApplied: "already undone"
        case .fileMissing: "the file is no longer where Linden put it"
        case .fileChanged: "the file was changed since, so Linden won't move it back"
        case .originalOccupied: "something else now has the original name"
        case .originalFolderMissing: "the original folder no longer exists"
        case .originalFolderMoved: "the original folder was replaced by a link or now leads somewhere else"
        case .ambiguous: "more than one entry matches that prefix; use a longer prefix or the full id from `linden history`"
        case .io(let detail): detail
        }
    }
}
