// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// The site a file was downloaded from, as recorded by the browser in the
/// same extended attribute Spotlight indexes (kMDItemWhereFroms). Read
/// directly, so it works on folders Spotlight skips and is testable.
///
/// The record is untrusted: size-capped, parsed as a property list, reduced
/// to a validated domain name, and only ever used as a hint.
enum DownloadSource {
    static let attributeName = "com.apple.metadata:kMDItemWhereFroms"
    static let maxRecordSize = 16 * 1024

    /// Second-level labels under which the registrable domain has three
    /// parts (example.co.uk, x.ac.uk). Not a full public-suffix list; a miss
    /// only makes the site slightly broader.
    private static let secondLevel: Set<String> = ["co", "ac", "com", "gov", "edu", "org", "net", "ltd", "plc", "nhs", "sch"]

    /// The registrable site (e.g. "dcu.ie") the file came from, if known.
    static func site(of url: URL) -> String? {
        guard let data = readRecord(url),
              let urls = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any] else { return nil }
        for case let text as String in urls.prefix(4) {
            guard let parsed = URL(string: text), let scheme = parsed.scheme?.lowercased(),
                  scheme == "https" || scheme == "http", let host = parsed.host() else { continue }
            if let site = site(forHost: host) { return site }
        }
        return nil
    }

    static func site(forHost host: String) -> String? {
        let host = host.lowercased()
        guard host.count <= 253,
              host.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "." })
        else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-") }),
              let tld = labels.last, tld.contains(where: \.isLetter), !tld.allSatisfy(\.isNumber)
        else { return nil }
        let count = labels.count >= 3 && tld.count == 2 && secondLevel.contains(labels[labels.count - 2]) ? 3 : 2
        return labels.suffix(count).joined(separator: ".")
    }

    private static func readRecord(_ url: URL) -> Data? {
        let path = url.path
        let size = getxattr(path, attributeName, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size <= maxRecordSize else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, attributeName, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read == size ? data : nil
    }
}
