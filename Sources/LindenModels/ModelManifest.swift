// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

/// One file inside a signed model release (weights, config, or tokenizer).
struct ModelArtifact: Codable, Equatable, Hashable, Sendable {
    let filename: String
    let sha256: String
    let sizeBytes: Int64
}

/// Signed release manifest describing every file needed for one optional model
/// tier (#61). Verified with Ed25519 before downloading and SHA-256 after.
struct ModelManifest: Codable, Equatable, Hashable, Sendable {
    let profileID: String
    let modelID: String
    let releaseTag: String
    let baseURL: String
    let artifacts: [ModelArtifact]
    let signatureBase64: String

    var totalSizeBytes: Int64 {
        artifacts.reduce(0) { $0 + $1.sizeBytes }
    }

    /// Deterministic UTF-8 JSON bytes covered by the Ed25519 signature.
    func canonicalSigningData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(SigningPayload(manifest: self))
    }
}

/// Every manifest field except the signature itself.
private struct SigningPayload: Encodable {
    let manifest: ModelManifest

    private enum CodingKeys: String, CodingKey {
        case profileID, modelID, releaseTag, baseURL, artifacts
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(manifest.profileID, forKey: .profileID)
        try container.encode(manifest.modelID, forKey: .modelID)
        try container.encode(manifest.releaseTag, forKey: .releaseTag)
        try container.encode(manifest.baseURL, forKey: .baseURL)
        try container.encode(manifest.artifacts, forKey: .artifacts)
    }
}

/// Failures validating or downloading a signed model release.
enum ModelVerificationError: Error, Equatable, Sendable, LocalizedError {
    case untrustedURL(String)
    case invalidArtifactName(String)
    case invalidSignature
    case sizeMismatch(filename: String, expected: Int64, actual: Int64)
    case checksumMismatch(filename: String, expected: String, actual: String)
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .untrustedURL(let detail):
            "Untrusted model download address: \(detail)"
        case .invalidArtifactName(let name):
            "Invalid artifact filename in manifest: \(name)"
        case .invalidSignature:
            "Model manifest signature verification failed."
        case .sizeMismatch(let filename, let expected, let actual):
            "Downloaded \(filename) size mismatch (expected \(expected) bytes, got \(actual))."
        case .checksumMismatch(let filename, _, _):
            "SHA-256 checksum mismatch for \(filename); download discarded."
        case .downloadFailed(let detail):
            "Model download failed: \(detail)"
        }
    }
}

/// Validates pinned GitHub Releases URLs, artifact names, Ed25519 manifest
/// signatures, and streaming SHA-256 checksums.
enum ModelManifestVerifier {
    static let defaultAllowedPrefixes = [
        "https://github.com/gonokie/linden/releases/download/",
    ]

    static let allowedRedirectHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    static func validateReleaseURL(
        _ raw: String,
        allowedPrefixes: [String] = defaultAllowedPrefixes
    ) throws(ModelVerificationError) -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.user == nil,
              components.password == nil,
              let url = components.url else {
            throw .untrustedURL("malformed URL or embedded credentials")
        }
        guard allowedPrefixes.contains(where: { trimmed.hasPrefix($0) }) else {
            throw .untrustedURL("must start with a pinned release prefix")
        }
        if allowedPrefixes == defaultAllowedPrefixes && components.scheme?.lowercased() != "https" {
            throw .untrustedURL("HTTPS is required")
        }
        return url
    }

    static func validateArtifactName(_ name: String) throws(ModelVerificationError) {
        guard !name.isEmpty,
              !name.hasPrefix("."),
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains(".."),
              !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw .invalidArtifactName(name)
        }
    }

    static func verifySignature(
        of manifest: ModelManifest,
        publicKey: Curve25519.Signing.PublicKey
    ) throws(ModelVerificationError) {
        guard let signatureData = Data(base64Encoded: manifest.signatureBase64),
              let canonical = try? manifest.canonicalSigningData(),
              publicKey.isValidSignature(signatureData, for: canonical) else {
            throw .invalidSignature
        }
    }

    /// Computes a file's SHA-256 hex digest in 1 MB streaming chunks so multi-GB
    /// weight files verify with minimal memory overhead.
    static func sha256Hex(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verifyFile(at url: URL, against artifact: ModelArtifact) throws(ModelVerificationError) {
        let actualSize: Int64
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? -1
        } catch {
            throw .downloadFailed(error.localizedDescription)
        }
        guard actualSize == artifact.sizeBytes else {
            throw .sizeMismatch(filename: artifact.filename, expected: artifact.sizeBytes, actual: actualSize)
        }
        let actualHash: String
        do {
            actualHash = try sha256Hex(ofFile: url)
        } catch {
            throw .downloadFailed(error.localizedDescription)
        }
        let expected = artifact.sha256.lowercased()
        guard actualHash == expected else {
            throw .checksumMismatch(filename: artifact.filename, expected: expected, actual: actualHash)
        }
    }
}
