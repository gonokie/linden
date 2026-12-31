// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreServices
import Foundation

/// Watches folders with FSEvents and reports which watched folder changed.
/// All callbacks arrive on the given queue.
final class FSEventsWatcher: @unchecked Sendable {   // confined to `queue`
    private let queue: DispatchQueue
    private let onChange: (URL) -> Void
    private var stream: FSEventStreamRef?
    /// FSEvents reports real paths (/private/var/…), so each root is matched
    /// by its real path and reported by the URL it was configured with.
    private var roots: [(realPath: String, url: URL)] = []
    /// How many streams were started; each restart can miss events.
    private(set) var starts = 0

    init(queue: DispatchQueue, onChange: @escaping (URL) -> Void) {
        self.queue = queue
        self.onChange = onChange
    }

    deinit { stop() }

    /// Watches exactly `urls` (those that exist). A stream already watching
    /// the same folders is kept: restarting it would miss events in between.
    func watch(_ urls: [URL]) {
        let next: [(realPath: String, url: URL)] = urls.compactMap { url in
            guard let real = realpath(url.path, nil) else { return nil }
            defer { free(real) }
            return (String(cString: real), url)
        }
        if stream != nil, next.map(\.realPath) == roots.map(\.realPath) {
            roots = next
            return
        }
        stop()
        roots = next
        guard !roots.isEmpty else { return }

        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.handle(changed)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                                             | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        guard let created = FSEventStreamCreate(nil, callback, &context, roots.map(\.realPath) as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2, flags) else { return }
        stream = created
        starts += 1
        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func handle(_ paths: [String]) {
        var reported = Set<String>()
        for path in paths {
            for root in roots where !reported.contains(root.realPath)
                && (path == root.realPath || path.hasPrefix(root.realPath + "/")) {
                reported.insert(root.realPath)
                onChange(root.url)
            }
        }
    }
}

/// Runs rules automatically: FSEvents marks folders as changed, and a timer
/// processes them once their files have settled. Everything runs on one
/// private serial queue, which is what makes the unchecked Sendable safe.
public final class AutomationService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "linden.automation")
    private let automation: FolderAutomation
    private let runner: PlanRunner
    private let tickInterval: TimeInterval
    private let periodicInterval: TimeInterval
    private let onReport: @Sendable (RunReport) -> Void
    private let onChange: @Sendable (URL) -> Void
    private var watcher: FSEventsWatcher?
    private var periodicTimer: DispatchSourceTimer?
    private var folders: [WatchedFolder] = []
    private var isRunning = false
    private var tickScheduled = false

    /// `onChange` gets the watched folder's URL whenever something in it
    /// changes, matched or not (used to prepare AI suggestions).
    /// `periodicInterval` is how often folders with time-based rules are
    /// re-checked when nothing in them changes.
    public init(runner: PlanRunner, settleDelay: TimeInterval = 2, periodicInterval: TimeInterval = 3_600,
                onChange: @escaping @Sendable (URL) -> Void = { _ in },
                onReport: @escaping @Sendable (RunReport) -> Void = { _ in }) {
        self.runner = runner
        self.onChange = onChange
        automation = FolderAutomation(runner: runner, settleDelay: settleDelay, periodicInterval: periodicInterval)
        tickInterval = max(0.1, settleDelay / 2)
        self.periodicInterval = periodicInterval
        self.onReport = onReport
    }

    public func setFolders(_ newFolders: [WatchedFolder]) {
        queue.async { [self] in
            let wasEnabled = Set(folders.filter(\.isEnabled).map(\.id))
            folders = newFolders
            automation.setFolders(newFolders)
            guard isRunning else { return }
            watchEnabledFolders()
            // A folder just added or turned on may already hold files.
            catchUp(newFolders.filter { $0.isEnabled && !wasEnabled.contains($0.id) })
        }
    }

    public func start() {
        queue.async { [self] in
            guard !isRunning else { return }
            isRunning = true
            watcher = FSEventsWatcher(queue: queue) { [weak self] root in self?.changed(root) }
            watchEnabledFolders()
            startPeriodicChecks()
            // FSEvents only reports changes from now on: look at what
            // arrived while Linden wasn't watching.
            catchUp(folders.filter(\.isEnabled))
        }
    }

    /// How many times an FSEvents stream was started, for tests.
    var watcherStarts: Int { queue.sync { watcher?.starts ?? 0 } }

    /// Stops watching and waits for any run in progress to finish.
    public func stop() {
        queue.sync {
            isRunning = false
            watcher?.stop()
            watcher = nil
            periodicTimer?.cancel()
            periodicTimer = nil
        }
    }

    /// Runs `work` on the automation queue, so manual runs and Undo never
    /// touch files at the same time as the watcher.
    public func perform<T: Sendable>(_ work: @escaping @Sendable (PlanRunner) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: work(runner)) }
        }
    }

    private func watchEnabledFolders() {
        watcher?.watch(folders.filter(\.isEnabled).map(\.url))
    }

    /// Treats each folder as changed, so its settled files are organized on
    /// the next checks. The settle delay still applies.
    private func catchUp(_ folders: [WatchedFolder]) {
        guard !folders.isEmpty else { return }
        for folder in folders { automation.markChanged(folder.url) }
        scheduleTick()
    }

    /// Re-checks folders whose rules can match just because time passed: a file
    /// that becomes old enough is organized even though nothing happened in
    /// the folder. A timer that was due while the Mac slept fires once on
    /// wake, so a long gap is checked straight away.
    private func startPeriodicChecks() {
        guard periodicTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(wallDeadline: .now() + periodicInterval, repeating: periodicInterval, leeway: .seconds(60))
        timer.setEventHandler { [weak self] in
            guard let self, isRunning else { return }
            if automation.markPeriodicCheck(now: Date()) { scheduleTick() }
        }
        timer.resume()
        periodicTimer = timer
    }

    private func changed(_ root: URL) {
        onChange(root)
        automation.markChanged(root)
        scheduleTick()
    }

    private func scheduleTick() {
        guard isRunning, !tickScheduled else { return }
        tickScheduled = true
        queue.asyncAfter(deadline: .now() + tickInterval) { [weak self] in
            guard let self else { return }
            // Cleared first, even when stopped: otherwise a restart would
            // find a check "already scheduled" and never run one again.
            tickScheduled = false
            guard isRunning else { return }
            for report in automation.process(now: Date()) { onReport(report) }
            if automation.hasPendingWork { scheduleTick() }
        }
    }
}
