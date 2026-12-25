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
    /// The original folder is now a link, or resolves somewhere other than
    /// where the file came from, so moving back could send the file elsewhere.
    case originalFolderMoved
    /// A short prefix matched more than one entry or run.
    case ambiguous
    case io(String)
}

/// Outcome of undoing a whole run: which entries were reversed and which
/// could not be (kept applied, with the reason).
public struct RunUndoReport: Sendable, Hashable {
    public let runID: UUID?
    public let undone: [UUID]
    public let failed: [UUID: UndoError]
    public init(runID: UUID?, undone: [UUID], failed: [UUID: UndoError]) {
        self.runID = runID
        self.undone = undone
        self.failed = failed
    }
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

        let originalFolder = Self.realPath(step.source.deletingLastPathComponent())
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
            createdFolders: created.map(\.path), status: .applied, originalFolder: originalFolder)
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
        guard !PathConfinement.isPackage(base) else {
            throw .unsafeDestination("\"\(base.lastPathComponent)\" is not a real folder")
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
            try copyAndRemove(from: source, to: destination)
        default:
            throw .io(String(cString: strerror(code)))
        }
    }

    /// Cross-volume fallback: exclusive copy, verify size, then remove the
    /// original (cleaning up the copy if removal fails so no untracked
    /// duplicate is left behind).
    static func copyAndRemove(from source: URL, to destination: URL,
                              removeSource: (URL) -> Int32 = { unlink($0.path) == 0 ? 0 : errno }) throws(ExecutionFailureReason) {
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW)
        guard copyfile(source.path, destination.path, nil, flags) == 0 else {
            throw errno == EEXIST ? .destinationExists : .io(String(cString: strerror(errno)))
        }
        guard let copied = FileSnapshot.take(destination), let original = FileSnapshot.take(source),
              copied.size == original.size else {
            unlink(destination.path)
            throw .io("copy to the other volume was incomplete")
        }
        let removeError = removeSource(source)
        guard removeError == 0 else {
            unlink(destination.path)
            throw .io("could not remove the original: \(String(cString: strerror(removeError)))")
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
        try checkOriginalFolder(original.deletingLastPathComponent(), recorded: entry.originalFolder)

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

    /// The folder a file goes back to must still be the folder it came from:
    /// a real folder, not a link, that resolves to the path recorded when the
    /// change was made (older entries have none). Otherwise a folder swapped
    /// for a link since could send the file anywhere.
    private func checkOriginalFolder(_ folder: URL, recorded: String?) throws(UndoError) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw .originalFolderMissing }
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw .originalFolderMoved }
        if let recorded, Self.realPath(folder) != recorded { throw .originalFolderMoved }
    }

    /// The path with every link resolved, or nil if it doesn't exist.
    /// Unlike `resolvingSymlinksInPath`, this keeps `/private`, so it matches
    /// what the kernel sees.
    static func realPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Reverses one entry referenced by its full id or a short unique prefix.
    public func undo(_ reference: String) throws(UndoError) {
        let match: HistoryStore.HistoryReferenceMatch
        do {
            match = try history.entry(reference: reference)
        } catch {
            throw .io(String(describing: error))
        }
        switch match {
        case .found(let entry): try undo(entry.id)
        case .notFound: throw .notFound
        case .ambiguous: throw .ambiguous
        }
    }

    /// Reverses every still-applied entry in a run, referenced by the run's
    /// full id or a short unique prefix. Entries that can't be safely undone
    /// are reported in `failed` and left applied; the rest are undone.
    public func undoRun(_ reference: String) throws(UndoError) -> RunUndoReport {
        let match: HistoryStore.RunReferenceMatch
        do {
            match = try history.entries(runReference: reference)
        } catch {
            throw .io(String(describing: error))
        }
        switch match {
        case .notFound: throw .notFound
        case .ambiguous: throw .ambiguous
        case .found(let entries):
            var undone: [UUID] = []
            var failed: [UUID: UndoError] = [:]
            for entry in entries where entry.status == .applied {
                do throws(UndoError) {
                    try undo(entry.id)
                    undone.append(entry.id)
                } catch {
                    failed[entry.id] = error
                }
            }
            return RunUndoReport(runID: entries.first?.runID, undone: undone, failed: failed)
        }
    }
}
