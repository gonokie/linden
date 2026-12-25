// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A folder Linden watches, with its rules in order.
public struct WatchedFolder: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var url: URL
    public var rules: [Rule]
    public var isEnabled: Bool
    /// Finds the folder again if it's renamed or moved (see `FolderAvailability`).
    public var bookmark: Data?

    public init(id: UUID = UUID(), url: URL, rules: [Rule], isEnabled: Bool = true, bookmark: Data? = nil) {
        self.id = id
        self.url = url
        self.rules = rules
        self.isEnabled = isEnabled
        self.bookmark = bookmark
    }

    /// True when an enabled rule can start matching just because time passed,
    /// so the folder needs a periodic check even when nothing in it changes.
    var needsPeriodicCheck: Bool {
        rules.contains { rule in rule.isEnabled && rule.conditions.contains(where: \.isTimeBased) }
    }
}

/// Remembers when each file was last seen changing. A file counts as settled
/// once the same snapshot has been seen for `delay` seconds: a cheap way to
/// wait out writers that don't use any of the "busy" conventions.
struct SettleTracker: Sendable {
    let delay: TimeInterval
    private var seen: [String: (snapshot: FileSnapshot, since: Date)] = [:]

    init(delay: TimeInterval) { self.delay = delay }

    var trackedCount: Int { seen.count }

    mutating func isSettled(path: String, snapshot: FileSnapshot, now: Date) -> Bool {
        if let previous = seen[path], previous.snapshot == snapshot {
            return now.timeIntervalSince(previous.since) >= delay
        }
        seen[path] = (snapshot, now)
        return false
    }

    mutating func forget(allExcept keep: Set<String>) {
        seen = seen.filter { keep.contains($0.key) }
    }
}

/// Decides when to run each watched folder's rules. Time is passed in, so
/// tests drive it without waiting; `AutomationService` supplies real time
/// and real file-system events. Not thread-safe: use from one queue.
///
/// Rules apply to everything at the top level of the folder, like Dry Run
/// shows, and every run goes through the same planner and runner.
final class FolderAutomation {
    private let runner: PlanRunner
    private let settleDelay: TimeInterval
    private let periodicInterval: TimeInterval
    private var folders: [String: WatchedFolder] = [:]   // by canonical path
    private var dirty: Set<String> = []
    private var trackers: [String: SettleTracker] = [:]
    private var lastPeriodicCheck: Date?

    init(runner: PlanRunner, settleDelay: TimeInterval = 2, periodicInterval: TimeInterval = 3_600) {
        self.runner = runner
        self.settleDelay = settleDelay
        self.periodicInterval = periodicInterval
    }

    var hasPendingWork: Bool { !dirty.isEmpty }

    static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    func setFolders(_ newFolders: [WatchedFolder]) {
        folders = Dictionary(newFolders.filter(\.isEnabled).map { (Self.canonicalPath($0.url), $0) },
                             uniquingKeysWith: { first, _ in first })
        dirty.formIntersection(folders.keys)
        trackers = trackers.filter { folders.keys.contains($0.key) }
    }

    /// Something changed at `url`: the folder itself or anything inside it.
    func markChanged(_ url: URL) {
        let changed = URL(fileURLWithPath: Self.canonicalPath(url))
        for root in folders.keys {
            let rootURL = URL(fileURLWithPath: root)
            if changed.path == root || PathConfinement.isInside(changed, root: rootURL) {
                dirty.insert(root)
            }
        }
    }

    /// Marks folders whose rules can match on time alone as changed, so the
    /// normal settle-and-run path acts on files that just became old enough.
    /// Returns whether anything was marked. A folder without such rules is
    /// never woken, so a quiet folder costs nothing.
    @discardableResult
    func markPeriodicCheck(now: Date) -> Bool {
        guard lastPeriodicCheck.map({ now.timeIntervalSince($0) >= periodicInterval }) ?? true else { return false }
        lastPeriodicCheck = now
        var marked = false
        for (root, folder) in folders where folder.needsPeriodicCheck {
            dirty.insert(root)
            marked = true
        }
        return marked
    }

    /// Runs rules on settled files in changed folders. A folder stays pending
    /// while it still has planned files that haven't settled.
    func process(now: Date) -> [RunReport] {
        var reports: [RunReport] = []
        for root in dirty.sorted() {
            guard let folder = folders[root],
                  let plan = try? DryRun.plan(root: URL(fileURLWithPath: root), rules: folder.rules, now: now) else {
                dirty.remove(root)
                continue
            }
            var tracker = trackers[root] ?? SettleTracker(delay: settleDelay)
            let ready = plan.steps.filter { step in
                guard let snapshot = step.sourceSnapshot else { return false }
                return tracker.isSettled(path: step.source.path, snapshot: snapshot, now: now)
            }
            let readyPaths = Set(ready.map(\.source.path))
            tracker.forget(allExcept: Set(plan.steps.map(\.source.path)).subtracting(readyPaths))
            trackers[root] = tracker

            if !ready.isEmpty {
                reports.append(runner.execute(Plan(steps: ready)))
            }
            if ready.count == plan.steps.count {
                dirty.remove(root)
            }
        }
        return reports
    }
}
