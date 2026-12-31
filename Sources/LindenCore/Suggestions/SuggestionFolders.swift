// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// What `SuggestionEngine` knows about the folders and files in a watched folder.
extension SuggestionEngine {
    /// Files no rule matched that are safe to suggest for: regular, finished, verifiable.
    static func unmatchedFiles(root: URL, rules: [Rule], now: Date) throws -> [FileInfo] {
        try DryRun.plan(root: root, rules: rules, now: now).skipped
            .filter { $0.reason == .noMatchingRule }
            .compactMap { skip -> FileInfo? in
                guard let info = try? FileInfo.read(skip.url), info.type == .regularFile, !info.isBusy, info.snapshot != nil
                else { return nil }
                return info
            }
    }

    /// Most files read per folder for download sites; enough to see a pattern.
    static let siteSampleLimit = 200

    /// Real, visible folders directly inside the root, each with up to six
    /// visible names from inside it and where its files were downloaded
    /// from. Links, hidden folders and packages aren't offered.
    static func existingFolders(in root: URL) throws -> [FolderProfile] {
        try visibleNames(in: root)
            .filter { name in
                var info = stat()
                let url = root.appendingPathComponent(name)
                return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && !PathConfinement.isPackage(url)
            }
            .map { name in
                let folder = root.appendingPathComponent(name)
                let names = (try? visibleNames(in: folder)) ?? []
                var sites: [String: Int] = [:]
                for file in names.prefix(siteSampleLimit) {
                    if let site = DownloadSource.site(of: folder.appendingPathComponent(file)) { sites[site, default: 0] += 1 }
                }
                return FolderProfile(name: name, sampleNames: Array(names.prefix(6)), sites: sites)
            }
    }

    private static func visibleNames(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The folder holding most files from `site`: at least two, and at least
    /// 80% of all files from that site. A site spread across folders (a mail
    /// or file-sharing service) says nothing about the topic.
    static func siteVote(_ site: String, among profiles: [FolderProfile]) -> FolderProfile? {
        let counts = profiles.compactMap { profile in profile.sites[site].map { (profile, $0) } }
        let total = counts.reduce(0) { $0 + $1.1 }
        guard let best = counts.max(by: { $0.1 < $1.1 }), best.1 >= 2, Double(best.1) >= 0.8 * Double(total) else { return nil }
        return best.0
    }

    /// Characters of each folder content preview.
    static let hintLength = 120

    /// Adds previews of the first three readable files in each folder.
    func withContentHints(_ profiles: [FolderProfile], root: URL) async -> [FolderProfile] {
        var result: [FolderProfile] = []
        for profile in profiles {
            let folder = root.appendingPathComponent(profile.name, isDirectory: true)
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                .filter { !$0.hasPrefix(".") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .prefix(12)
                .compactMap { try? FileInfo.read(folder.appendingPathComponent($0)) }
                .filter { $0.type == .regularFile }
            var hints: [String] = []
            for info in files where hints.count < 3 {
                guard let text = await contentCache.read(info) else { continue }
                let flat = text.replacingOccurrences(of: "\n", with: " ")
                hints.append(String(flat.prefix(Self.hintLength)).trimmingCharacters(in: .whitespaces))
            }
            result.append(FolderProfile(name: profile.name, sampleNames: profile.sampleNames, sites: profile.sites,
                                        contentHints: hints))
        }
        return result
    }

    /// The one folder a file names. Any folder in the file name counts
    /// (any case, as a whole word, three characters or more); in the file's
    /// text only distinctive names count, written the same way, such as
    /// "DCU" or "BAA1112": ordinary words like "sql" or "research" in a CV say
    /// nothing about where it belongs. Nil if none or several are named.
    static func mentionedFolder(name: String, text: String, among profiles: [FolderProfile]) -> FolderProfile? {
        mention(name: name, text: text, among: profiles)?.folder
    }

    static func mention(name: String, text: String, among profiles: [FolderProfile]) -> (folder: FolderProfile, inName: Bool)? {
        let inName = profiles.filter { $0.name.count >= 3 && contains(name, word: $0.name, ignoringCase: true) }
        if !inName.isEmpty { return inName.count == 1 ? (inName[0], true) : nil }
        let inText = profiles.filter { isDistinctive($0.name) && contains(text, word: $0.name, ignoringCase: false) }
        return inText.count == 1 ? (inText[0], false) : nil
    }

    private static func contains(_ text: String, word: String, ignoringCase: Bool) -> Bool {
        let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: word) + "(?![\\p{L}\\p{N}])"
        return text.range(of: pattern, options: ignoringCase ? [.regularExpression, .caseInsensitive] : .regularExpression) != nil
    }

    /// A code or acronym: it has a digit ("BAA1112") or a word in capitals
    /// ("DCU"), not just title case ("Business Analytics").
    private static func isDistinctive(_ name: String) -> Bool {
        guard name.count >= 3 else { return false }
        if name.contains(where: \.isNumber) { return true }
        return name.split { !$0.isLetter }.contains { word in word.count >= 2 && word.allSatisfy(\.isUppercase) }
    }

    /// The existing folder a proposed name is a near-duplicate of, such as
    /// "files_extraction_new" or "Files Extraction" for "files_extraction".
    static func snap(_ proposed: String, to existing: [String]) -> String? {
        func squash(_ text: String) -> String {
            text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
        }
        let candidate = squash(proposed)
        return existing.first { name in
            let current = squash(name)
            guard min(current.count, candidate.count) >= 3 else { return current == candidate }
            if current == candidate { return true }
            let (short, long) = current.count < candidate.count ? (current, candidate) : (candidate, current)
            return (long.hasPrefix(short) && long.count - short.count <= 4) || abbreviates(name, proposed)
        }
    }

    /// "corpStrat" for "Corporate Strategy" or "Corporate Strategy & AI
    /// Integration": each word of the existing name (two or more, three
    /// letters or more) starts the proposal's word in the same place.
    private static func abbreviates(_ existing: String, _ proposed: String) -> Bool {
        let short = nameWords(existing)
        let long = nameWords(proposed)
        guard short.count >= 2, long.count >= short.count, short.allSatisfy({ $0.count >= 3 }) else { return false }
        return zip(short, long).allSatisfy { $1.hasPrefix($0) }
    }

    /// Lowercased words, also split where a lowercase letter meets a capital.
    private static func nameWords(_ name: String) -> [String] {
        name.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            .lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The folder most files from the same site are in, if the check agrees
    /// (or can't check, then medium). Nil if there's no clear folder.
    func siteDecision(_ sample: FileSample, profiles: [FolderProfile]) async throws -> Decision? {
        guard let site = sample.source, let voted = Self.siteVote(site, among: profiles) else { return nil }
        let reason = "Downloaded from \(site), like \(voted.sites[site] ?? 0) files already in \(voted.name)."
        switch try await confirmOrNil(sample, belongsIn: voted) {
        case true?: return Decision(folderName: voted.name, isNew: false, confidence: .high, reason: reason)
        case nil: return Decision(folderName: voted.name, isNew: false, confidence: .medium, reason: reason)
        case false?: return nil
        }
    }

    /// The folder named for a kind that keeps together: an existing one
    /// with that name (or a near-duplicate), otherwise a new one.
    static func kindFolder(_ kind: DocumentKind, names: [String]) -> Decision? {
        guard let name = kind.folderName else { return nil }
        let existing = names.first { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            ?? snap(name, to: names)
        let folder = existing ?? name
        return Decision(folderName: folder, isNew: existing == nil, confidence: .medium,
                        reason: "A \(kind.rawValue); Linden keeps these together in \(folder).", kind: kind)
    }

    /// The folder the file name names, high if the check agrees; nil otherwise.
    func nameMentionDecision(_ sample: FileSample, folder: FolderProfile) async throws -> Decision? {
        guard try await confirmOrNil(sample, belongsIn: folder) == true else { return nil }
        return Decision(folderName: folder.name, isNew: false, confidence: .high,
                        reason: "The file name mentions \(folder.name), and Linden's check agrees it belongs there.")
    }

    /// The folder the file's text names (a code or acronym such as "DCU"):
    /// medium if the check agrees or can't check, and still offered at low
    /// if it disagrees, since a folder the file names beats a made-up one.
    func textMentionDecision(_ sample: FileSample, folder: FolderProfile, kind: DocumentKind?) async throws -> Decision {
        let agrees = try await confirmOrNil(sample, belongsIn: folder)
        return agrees == false
            ? Decision(folderName: folder.name, isNew: false, confidence: .low,
                       reason: "The file mentions \(folder.name), but Linden's check doubts it fits with the files there.", kind: kind)
            : Decision(folderName: folder.name, isNew: false, confidence: .medium,
                       reason: "The file mentions \(folder.name), and Linden's check agrees it belongs there.", kind: kind)
    }

    /// Folders on disk, plus new folders suggested earlier (this run or a
    /// remembered one), so similar files are offered the same new folder.
    struct RunFolders {
        var profiles: [FolderProfile]
        var proposedNew: Set<String>
        /// Where the first file of each personal kind (CV, invoice…) went.
        var kindFolders: [DocumentKind: String] = [:]

        /// Folders that exist, not ones suggested earlier.
        var onDisk: [FolderProfile] { profiles.filter { !proposedNew.contains($0.name) } }

        /// The folder an earlier file of this personal kind got, if any.
        func sameKind(as kind: DocumentKind?) -> Decision? {
            guard let kind, kind.keepsTogether, let folder = kindFolders[kind] else { return nil }
            return Decision(folderName: folder, isNew: proposedNew.contains(folder), confidence: .medium,
                            reason: "Like the other \(kind.rawValue) files, which Linden suggested for \(folder).", kind: kind)
        }

        /// A folder proposed earlier is still new, so at most medium.
        func adjust(_ decision: Decision) -> Decision {
            guard proposedNew.contains(decision.folderName) else { return decision }
            return Decision(folderName: decision.folderName, isNew: true, confidence: min(decision.confidence, .medium),
                            reason: decision.reason, fresh: decision.fresh, kind: decision.kind)
        }

        mutating func remember(_ decision: Decision, files names: [String]) {
            if let kind = decision.kind, kind.gathers(in: decision.folderName), kindFolders[kind] == nil {
                kindFolders[kind] = decision.folderName
            }
            guard decision.isNew else { return }
            if let index = profiles.firstIndex(where: { $0.name == decision.folderName }) {
                guard proposedNew.contains(decision.folderName) else { return }
                let merged = profiles[index].sampleNames + names.filter { !profiles[index].sampleNames.contains($0) }
                profiles[index] = FolderProfile(name: decision.folderName, sampleNames: Array(merged.prefix(6)))
            } else {
                profiles.append(FolderProfile(name: decision.folderName, sampleNames: Array(names.prefix(6))))
                proposedNew.insert(decision.folderName)
            }
        }
    }
}
