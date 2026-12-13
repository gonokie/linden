// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

public enum ExecutionFailureReason: Error, Hashable, Sendable {
    /// The step has no snapshot, so there's no way to tell whether the file changed.
    case unverifiable
    /// The file was edited, replaced, removed, or is being written again.
    case sourceChanged
    /// Something now exists at the destination; Linden never overwrites.
    case destinationExists
    /// The destination folder is missing, outside its boundary, or goes through a link.
    case unsafeDestination(String)
    case io(String)
}

public struct ExecutionFailure: Hashable, Sendable {
    public let source: URL
    public let reason: ExecutionFailureReason
}

public struct RunReport: Sendable {
    public let applied: [HistoryEntry]
    public let failures: [ExecutionFailure]
}

public enum UndoError: Error, Hashable, Sendable {
    case notFound
    case notApplied
    case fileMissing
    case fileChanged
    case originalOccupied
    case originalFolderMissing
    case io(String)
}

/// Carries out a `Plan` and reverses past changes. Every step re-checks the
/// file right before acting; moves never overwrite (`RENAME_EXCL`); every
/// change is recorded so it can be undone.
public final class PlanRunner {
    public typealias Trash = (URL) throws -> URL

    private let history: HistoryStore
    private let trash: Trash
    private let now: () -> Date

    /// `trash` is replaceable so tests never touch the user's real Trash.
    public init(history: HistoryStore, now: @escaping () -> Date = Date.init, trash: @escaping Trash = PlanRunner.systemTrash) {
        self.history = history
        self.now = now
        self.trash = trash
    }

    public static func systemTrash(_ url: URL) throws -> URL {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        guard let trashed = result as URL? else { throw ExecutionFailureReason.io("the Trash did not report where the file went") }
        return trashed
    }

    // MARK: - Running

    public func execute(_ plan: Plan) -> RunReport {
        let runID = UUID()
        var applied: [HistoryEntry] = []
        var failures: [ExecutionFailure] = []

        for step in plan.steps {
            do throws(ExecutionFailureReason) {
                applied.append(try perform(step, runID: runID))
            } catch {
                failures.append(ExecutionFailure(source: step.source, reason: error))
            }
        }
        return RunReport(applied: applied, failures: failures)
    }

    private func perform(_ step: PlannedStep, runID: UUID) throws(ExecutionFailureReason) -> HistoryEntry {
        guard let expected = step.sourceSnapshot else { throw .unverifiable }
        guard FileSnapshot.take(step.source) == expected, !FileReadiness.isBusy(step.source) else { throw .sourceChanged }

        let result: URL
        let kind: HistoryEntry.Kind
        var created: [URL] = []
        switch step.operation {
        case .trash:
            kind = .trash
            do {
                result = try trash(step.source)
            } catch {
                throw .io("could not move to the Trash: \(error.localizedDescription)")
            }
        case .move(let target):
            kind = .move
            guard let boundary = step.boundary else { throw .unsafeDestination("no boundary for this move") }
            created = try prepareFolder(target.deletingLastPathComponent(), inside: boundary)
            do throws(ExecutionFailureReason) {
                try Self.moveExclusive(from: step.source, to: target)
            } catch {
                Self.removeEmptyFolders(created)
                throw error
            }
            result = target
        }

        let entry = HistoryEntry(
            id: UUID(), runID: runID, date: now(), ruleName: step.ruleName, kind: kind,
            originalPath: step.source.path, resultPath: result.path,
            snapshot: FileSnapshot.take(result) ?? expected,
            createdFolders: created.map(\.path), status: .applied)
        do {
            try history.record(entry)
        } catch {
            // A change without a history entry can't be undone: put it back.
            try? Self.moveExclusive(from: result, to: step.source)
            Self.removeEmptyFolders(created)
            throw .io("could not record history, change reverted: \(error)")
        }
        return entry
    }

    /// Creates the missing folders from `boundary` down to `folder`. Every
    /// existing folder below the boundary must be a real folder, not a link,
    /// so a link swapped in after planning can't redirect the move.
    /// Returns the folders it created, outermost first.
    private func prepareFolder(_ folder: URL, inside boundary: URL) throws(ExecutionFailureReason) -> [URL] {
        let base = boundary.standardizedFileURL
        let baseParts = base.pathComponents
        let parts = folder.standardizedFileURL.pathComponents
        guard parts.count >= baseParts.count, Array(parts.prefix(baseParts.count)) == baseParts else {
            throw .unsafeDestination("outside its folder")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: base.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw .unsafeDestination("\(base.path) does not exist")
        }

        var current = base
        var created: [URL] = []
        for name in parts.dropFirst(baseParts.count) {
            current.appendPathComponent(name, isDirectory: true)
            var info = stat()
            if lstat(current.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR, !PathConfinement.isPackage(current) else {
                    Self.removeEmptyFolders(created)
                    throw .unsafeDestination("\"\(name)\" is not a real folder")
                }
            } else if mkdir(current.path, 0o755) == 0 {
                created.append(current)
            } else {
                let message = String(cString: strerror(errno))
                Self.removeEmptyFolders(created)
                throw .io("could not create \(current.path): \(message)")
            }
        }
        return created
    }

    /// Moves without ever replacing an existing item. Same volume: an atomic
    /// rename that fails if the destination exists. Across volumes: an
    /// exclusive copy, a size check, then removal of the original.
    static func moveExclusive(from source: URL, to destination: URL) throws(ExecutionFailureReason) {
        if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        switch code {
        case EEXIST:
            throw .destinationExists
        case EXDEV:
            let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW)
            guard copyfile(source.path, destination.path, nil, flags) == 0 else {
                throw errno == EEXIST ? .destinationExists : .io(String(cString: strerror(errno)))
            }
            guard let copied = FileSnapshot.take(destination), let original = FileSnapshot.take(source),
                  copied.size == original.size else {
                unlink(destination.path)
                throw .io("copy to the other volume was incomplete")
            }
            guard unlink(source.path) == 0 else {
                throw .io("copied, but could not remove the original: \(String(cString: strerror(errno)))")
            }
        default:
            throw .io(String(cString: strerror(code)))
        }
    }

    /// Removes the given folders innermost first, only if they are empty.
    static func removeEmptyFolders(_ folders: [URL]) {
        for folder in folders.reversed() { rmdir(folder.path) }
    }

    // MARK: - Undo

    /// Reverses one history entry, only if that is still safe: the file must
    /// be exactly as Linden left it and its original spot must be free.
    public func undo(_ id: UUID) throws(UndoError) {
        let found: HistoryEntry?
        do {
            found = try history.entry(id: id)
        } catch {
            throw .io(String(describing: error))
        }
        guard let entry = found else { throw .notFound }
        guard entry.status == .applied else { throw .notApplied }

        let result = URL(fileURLWithPath: entry.resultPath)
        let original = URL(fileURLWithPath: entry.originalPath)
        guard let current = FileSnapshot.take(result) else { throw .fileMissing }
        guard current == entry.snapshot else { throw .fileChanged }

        var info = stat()
        guard lstat(original.path, &info) != 0 else { throw .originalOccupied }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: original.deletingLastPathComponent().path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw .originalFolderMissing }

        do throws(ExecutionFailureReason) {
            try Self.moveExclusive(from: result, to: original)
        } catch .destinationExists {
            throw .originalOccupied
        } catch {
            throw .io(String(describing: error))
        }
        Self.removeEmptyFolders(entry.createdFolders.map { URL(fileURLWithPath: $0) })

        do {
            try history.markUndone(id: id)
        } catch {
            throw .io("file restored, but history could not be updated: \(error)")
        }
    }
}
