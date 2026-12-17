// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import NaturalLanguage

/// Picks the few existing folders worth offering the model for one file.
///
/// The on-device model reads about 8,000 tokens per question, and a
/// Downloads folder with dozens of subfolders doesn't fit; a long list also
/// makes a small model's choice worse. Folders are ranked by the words they
/// share with the file (rare words count more) plus how close their
/// descriptions are in Apple's on-device sentence embedding. Nothing leaves
/// the Mac.
enum FolderShortlist {
    /// The single best-matching folder, scoring even small folder lists.
    static func best(_ sample: FileSample, among profiles: [FolderProfile]) -> FolderProfile? {
        rank(sample, among: profiles, limit: 1).first
    }

    /// The best `limit` folders, best first; ties keep the given order.
    static func rank(_ sample: FileSample, among profiles: [FolderProfile], limit: Int) -> [FolderProfile] {
        guard profiles.count > limit else { return profiles }
        let fileText = describe(sample)
        let fileWords = Set(words(in: fileText))
        let folderWords = profiles.map { profile in
            (name: Set(words(in: profile.name)),
             rest: Set((profile.sampleNames + profile.contentHints).flatMap { words(in: $0) }))
        }
        var frequency: [String: Int] = [:]
        for entry in folderWords {
            for word in entry.name.union(entry.rest) { frequency[word, default: 0] += 1 }
        }
        let embedding = NLEmbedding.sentenceEmbedding(for: .english)
        let scored = profiles.enumerated().map { index, profile in
            var score = 0.0
            for word in fileWords {
                guard let count = frequency[word] else { continue }
                let rarity = log(1 + Double(profiles.count) / Double(count))
                if folderWords[index].name.contains(word) {
                    score += 3 * rarity
                } else if folderWords[index].rest.contains(word) {
                    score += rarity
                }
            }
            if let embedding {
                let distance = embedding.distance(between: fileText, and: describe(profile))   // cosine, 0...2
                if distance.isFinite { score += max(0, 1 - distance) }
            }
            return (index: index, score: score)
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .prefix(limit).map { profiles[$0.index] }
    }

    private static func describe(_ sample: FileSample) -> String {
        ([sample.name] + sample.relatedNames.prefix(4) + [String((sample.excerpt ?? "").prefix(600))])
            .map(spaced).joined(separator: ". ")
    }

    private static func describe(_ profile: FolderProfile) -> String {
        ([profile.name] + profile.sampleNames.prefix(6) + profile.contentHints).map(spaced).joined(separator: ". ")
    }

    /// "Tutorial3_SQL-joins.pdf" reads as "Tutorial3 SQL joins pdf".
    private static func spaced(_ text: String) -> String {
        text.replacingOccurrences(of: "[_\\-.]+", with: " ", options: .regularExpression)
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "from", "this", "that", "your", "you", "are", "was", "pdf", "docx", "doc", "txt",
        "png", "jpg", "jpeg", "zip", "csv", "xlsx", "copy", "final", "new", "file", "files", "text", "picture", "shows",
    ]

    /// Lowercased words of three or more letters, numbers dropped, a plural "s" trimmed.
    static func words(in text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.letters.inverted).compactMap { word in
            guard word.count >= 3, !stopWords.contains(word) else { return nil }
            return word.count > 4 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
        }
    }
}
