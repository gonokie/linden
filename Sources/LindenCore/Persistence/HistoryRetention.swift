// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// How long Linden remembers the changes it made. Older history is pruned,
/// whether or not it could still be undone, so file names don't linger.
public enum HistoryRetention: Hashable, Sendable {
    case days(Int)
    case forever

    public static let standard = HistoryRetention.days(90)
    /// What Settings offers.
    public static let choices: [HistoryRetention] = [.days(30), .standard, .days(365), .forever]

    /// Entries from before this date are removed; nil keeps everything.
    public func cutoff(now: Date) -> Date? {
        switch self {
        case .days(let days): now.addingTimeInterval(-Double(days) * 86_400)
        case .forever: nil
        }
    }

    public var displayName: String {
        switch self {
        case .days(365): "1 year"
        case .days(let days): "\(days) days"
        case .forever: "Forever"
        }
    }
}

/// Saved as a number of days, or the string "forever".
extension HistoryRetention: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let days = try? container.decode(Int.self) {
            guard days > 0 else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "history must be kept at least a day")
            }
            self = .days(days)
        } else if try container.decode(String.self) == "forever" {
            self = .forever
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "expected a number of days or \"forever\"")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .days(let days): try container.encode(days)
        case .forever: try container.encode("forever")
        }
    }
}
