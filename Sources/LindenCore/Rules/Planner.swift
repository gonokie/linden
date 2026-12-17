// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

public enum Operation: Hashable, Sendable {
    /// Move the file to exactly this URL (folder plus final, conflict-free name).
    case move(to: URL)
    case trash
}

public struct PlannedStep: Hashable, Sendable {
    public let source: URL
    public let ruleName: String
    public let operation: Operation
    /// The source as it was when planned; the runner refuses if it changed.
    public let sourceSnapshot: FileSnapshot?
    /// For moves: the folder the destination must stay inside (the watched
    /// folder, or the folder the user picked). Nothing below it may be a link.
    public let boundary: URL?

    public init(source: URL, ruleName: String, operation: Operation,
                sourceSnapshot: FileSnapshot?, boundary: URL?) {
        self.source = source
        self.ruleName = ruleName
        self.operation = operation
        self.sourceSnapshot = sourceSnapshot
        self.boundary = boundary
    }
}

public enum SkipReason: Error, Hashable, Sendable {
    case busy
    case symbolicLink
    case notARegularFile
    case noMatchingRule
    case alreadyInPlace
    case invalidDestination(String)
    /// The entry vanished or couldn't be read between listing and planning.
    case unreadable(String)
}

public struct Skip: Hashable, Sendable {
    public let url: URL
    public let reason: SkipReason
}

public struct Plan: Hashable, Sendable {
    public var steps: [PlannedStep]
    public var skipped: [Skip]

    public init(steps: [PlannedStep] = [], skipped: [Skip] = []) {
        self.steps = steps
        self.skipped = skipped
    }
}

/// Decides what would happen to each file. Never touches the file system,
/// except through `itemExists`, which tests replace. Dry Run, Run Now, and
/// the folder watcher will all go through this one planner, so the preview
/// always matches what runs.
struct Planner: Sendable {
    var now: Date
    var calendar: Calendar
    var itemExists: @Sendable (URL) -> Bool
    var destinationProblem: @Sendable (URL, URL) -> String?

    /// Gives up numbering clashes after this many tries.
    static let maxConflictSuffix = 999
    /// POSIX / APFS single-component filename limit in UTF-8 bytes.
    static let maxNameBytes = 255

    init(now: Date = Date(), calendar: Calendar = .current,
         itemExists: @escaping @Sendable (URL) -> Bool = Self.entryExists,
         destinationProblem: @escaping @Sendable (URL, URL) -> String? = { _, _ in nil }) {
        self.now = now
        self.calendar = calendar
        self.itemExists = itemExists
        self.destinationProblem = destinationProblem
    }

    /// True when anything exists at `url`, including a dangling symbolic link.
    static func entryExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// True when two URLs refer to the same directory, accounting for symbolic
    /// links and case-insensitive volumes when both exist on disk.
    static func sameFolder(_ first: URL, _ second: URL) -> Bool {
        if first.path == second.path { return true }
        var firstStat = stat()
        var secondStat = stat()
        guard stat(first.path, &firstStat) == 0, stat(second.path, &secondStat) == 0 else { return false }
        return firstStat.st_dev == secondStat.st_dev && firstStat.st_ino == secondStat.st_ino
    }

    /// Checks existing segments of `folder` inside `base` on disk so Preview
    /// rejects missing folders, packages, and links just like `PlanRunner`.
    static func diskDestinationProblem(_ folder: URL, inside base: URL) -> String? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: base.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return "\(base.path) does not exist"
        }
        guard !PathConfinement.isPackage(base) else {
            return "\"\(base.lastPathComponent)\" is not a real folder"
        }
        let baseParts = base.standardizedFileURL.pathComponents
        let parts = folder.standardizedFileURL.pathComponents
        guard parts.count >= baseParts.count, Array(parts.prefix(baseParts.count)) == baseParts else {
            return "outside its folder"
        }
        var current = base.standardizedFileURL
        for name in parts.dropFirst(baseParts.count) {
            current.appendPathComponent(name, isDirectory: true)
            var info = stat()
            if lstat(current.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR, !PathConfinement.isPackage(current) else {
                    return "\"\(name)\" is not a real folder"
                }
            } else {
                break
            }
        }
        return nil
    }

    func plan(root: URL, files: [FileInfo], rules: [Rule]) -> Plan {
        var plan = Plan()
        var claimed = Set<String>()   // destinations already used by earlier steps
        let enabled = rules.filter(\.isEnabled)

        // Hidden files and folders are left alone without a word: listing
        // every subfolder as "skipped" would bury what will actually move.
        for file in files where !file.isHidden && file.type != .directory {
            if let reason = unsafeReason(file) {
                plan.skipped.append(Skip(url: file.url, reason: reason))
                continue
            }
            guard let rule = enabled.first(where: { $0.matches(file, now: now) }) else {
                plan.skipped.append(Skip(url: file.url, reason: .noMatchingRule))
                continue
            }
            switch operation(for: rule.action, file: file, root: root, claimed: &claimed) {
            case .success(let (operation, boundary)):
                plan.steps.append(PlannedStep(source: file.url, ruleName: rule.name, operation: operation,
                                              sourceSnapshot: file.snapshot, boundary: boundary))
            case .failure(let reason):
                plan.skipped.append(Skip(url: file.url, reason: reason))
            }
        }
        return plan
    }

    private func unsafeReason(_ file: FileInfo) -> SkipReason? {
        switch file.type {
        case .symbolicLink: return .symbolicLink
        case .directory, .other: return .notARegularFile   // folders never get here
        case .regularFile: return file.isBusy ? .busy : nil
        }
    }

    private func operation(for action: Action, file: FileInfo, root: URL,
                           claimed: inout Set<String>) -> Result<(Operation, URL?), SkipReason> {
        let folder: URL
        let base: URL
        switch action {
        case .trash:
            return .success((.trash, nil))
        case .moveToSubfolder(let template):
            base = root.standardizedFileURL
            do {
                folder = try appending(PathTemplate.expand(template, for: file, calendar: calendar), to: base)
                guard PathConfinement.isInside(folder, root: base) else {
                    return .failure(.invalidDestination("leaves the watched folder"))
                }
            } catch {
                return .failure(.invalidDestination(String(describing: error)))
            }
        case .moveToFolder(let path, let template):
            let expanded = (path as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else {
                return .failure(.invalidDestination("\"\(path)\" is not a full path"))
            }
            base = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            do {
                let segments = try template.map { try PathTemplate.expand($0, for: file, calendar: calendar) } ?? []
                folder = appending(segments, to: base)
            } catch {
                return .failure(.invalidDestination(String(describing: error)))
            }
        }

        if Self.sameFolder(file.url.deletingLastPathComponent().standardizedFileURL, folder) {
            return .failure(.alreadyInPlace)
        }
        if let problem = destinationProblem(folder, base) {
            return .failure(.invalidDestination(problem))
        }
        guard let target = freeName(for: file, in: folder, claimed: claimed) else {
            return .failure(.invalidDestination("too many files named \(file.name)"))
        }
        claimed.insert(target.path)
        return .success((.move(to: target), base))
    }

    private func appending(_ segments: [String], to base: URL) -> URL {
        segments.reduce(base) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    private func freeName(for file: FileInfo, in folder: URL, claimed: Set<String>) -> URL? {
        Self.freeName(file.name, in: folder, claimed: claimed, itemExists: itemExists)
    }

    /// "a.pdf", then "a 2.pdf", "a 3.pdf", … like Finder. Never overwrites.
    static func freeName(_ fileName: String, in folder: URL, claimed: Set<String>, itemExists: (URL) -> Bool) -> URL? {
        let ext = (fileName as NSString).pathExtension
        let base = (fileName as NSString).deletingPathExtension
        for number in 1...maxConflictSuffix {
            guard let name = numberedName(fileName: fileName, base: base, ext: ext, number: number) else { return nil }
            let candidate = folder.appendingPathComponent(name, isDirectory: false)
            if !claimed.contains(candidate.path) && !itemExists(candidate) { return candidate }
        }
        return nil
    }

    private static func numberedName(fileName: String, base: String, ext: String, number: Int) -> String? {
        if number == 1 { return fileName }
        let suffix = ext.isEmpty ? " \(number)" : " \(number).\(ext)"
        let budget = maxNameBytes - suffix.utf8.count
        guard budget > 0 else { return nil }
        var stem = base
        while stem.utf8.count > budget, !stem.isEmpty { stem.removeLast() }
        guard !stem.isEmpty else { return nil }
        return stem + suffix
    }
}

/// Plans a real folder: scans its top level and runs the planner.
/// Changes nothing on disk.
public enum DryRun {
    public static func plan(root: URL, rules: [Rule], now: Date = Date(), calendar: Calendar = .current) throws -> Plan {
        try plan(root: root, rules: rules, now: now, calendar: calendar, read: FileInfo.read)
    }

    /// `read` is replaceable so tests can make one entry fail.
    static func plan(root: URL, rules: [Rule], now: Date, calendar: Calendar,
                     read: (URL) throws -> FileInfo) throws -> Plan {
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedRoot.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PathConfinementError.rootUnavailable
        }
        let entries = try FileManager.default.contentsOfDirectory(
            at: resolvedRoot, includingPropertiesForKeys: nil, options: [])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        // One entry that vanished or can't be read must not stop the others.
        var files: [FileInfo] = []
        var unreadable: [Skip] = []
        for entry in entries {
            do {
                files.append(try read(entry))
            } catch {
                unreadable.append(Skip(url: entry, reason: .unreadable(error.localizedDescription)))
            }
        }
        var plan = Planner(now: now, calendar: calendar, destinationProblem: Planner.diskDestinationProblem)
            .plan(root: resolvedRoot, files: files, rules: rules)
        plan.skipped += unreadable
        return plan
    }
}
