// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation
import Testing
@testable import LindenCore
@testable import LindenModels

@Suite("ModelManifest and ModelDownloadManager: signed, checksum-verified downloads")
struct ModelDownloadManagerTests {
    private static func signedManifest(profileID: String = "linden-balanced",
                                       modelID: String = "mlx-community/Ministral-3-3B-Instruct-2512-4bit",
                                       releaseTag: String = "models-v1",
                                       baseURL: String,
                                       artifacts: [ModelArtifact],
                                       key: Curve25519.Signing.PrivateKey) throws -> ModelManifest {
        let unsigned = ModelManifest(profileID: profileID,
                                     modelID: modelID,
                                     releaseTag: releaseTag,
                                     baseURL: baseURL,
                                     artifacts: artifacts,
                                     signatureBase64: "")
        let sig = try key.signature(for: unsigned.canonicalSigningData())
        return ModelManifest(profileID: profileID,
                             modelID: modelID,
                             releaseTag: releaseTag,
                             baseURL: baseURL,
                             artifacts: artifacts,
                             signatureBase64: sig.base64EncodedString())
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test("Release URL validation restricts downloads to pinned GitHub Releases over HTTPS")
    func validatesPinnedReleaseURLs() throws {
        let valid = try ModelManifestVerifier.validateReleaseURL(
            "https://github.com/gonokie/linden/releases/download/models-v1"
        )
        #expect(valid.host == "github.com")

        #expect(throws: ModelVerificationError.self) {
            _ = try ModelManifestVerifier.validateReleaseURL("http://github.com/gonokie/linden/releases/download/models-v1")
        }
        #expect(throws: ModelVerificationError.self) {
            _ = try ModelManifestVerifier.validateReleaseURL("https://evil.example/releases/download/models-v1")
        }
        #expect(throws: ModelVerificationError.self) {
            _ = try ModelManifestVerifier.validateReleaseURL("https://user:pass@github.com/gonokie/linden/releases/download/v1")
        }
    }

    @Test("Artifact filename validation blocks path traversal and hidden files")
    func rejectsHostileArtifactNames() throws {
        try ModelManifestVerifier.validateArtifactName("model.safetensors")
        try ModelManifestVerifier.validateArtifactName("config.json")
        for hostile in ["", "../escape.bin", "sub/file.bin", ".hidden", "a\\b", "bad\u{0000}name"] {
            #expect(throws: ModelVerificationError.self) {
                try ModelManifestVerifier.validateArtifactName(hostile)
            }
        }
    }

    @Test("Refuses tampered manifests before opening any network request")
    @MainActor
    func refusesTamperedSignatureBeforeDownloading() async throws {
        let tmp = try TempDir()
        let key = Curve25519.Signing.PrivateKey()
        let wrongKey = Curve25519.Signing.PrivateKey()
        let hits = LockedCounter()
        let server = try LoopbackTestServer { _ in
            hits.increment()
            return .text("should never be fetched", status: 200)
        }
        defer { server.stop() }

        let data = Data("weights".utf8)
        let manifest = try Self.signedManifest(
            baseURL: server.baseURL,
            artifacts: [ModelArtifact(filename: "weights.bin", sha256: Self.sha256(data), sizeBytes: Int64(data.count))],
            key: wrongKey
        )
        let manager = ModelDownloadManager(modelsDirectory: tmp.url, allowedPrefixes: [server.baseURL])
        await manager.download(manifest: manifest, publicKey: key.publicKey)

        #expect(hits.value == 0)
        #expect(manager.installedDirectory(for: manifest.profileID) == nil)
        guard case .failed(let message) = manager.state(for: manifest.profileID) else {
            Issue.record("Expected failed state, got \(manager.state(for: manifest.profileID))")
            return
        }
        #expect(message.lowercased().contains("signature"))
    }

    @Test("Downloads, verifies Ed25519 + SHA-256, installs atomically, and deletes cleanly")
    @MainActor
    func downloadsVerifiesInstallsAndDeletes() async throws {
        let tmp = try TempDir()
        let key = Curve25519.Signing.PrivateKey()
        let configBytes = Data(#"{"model_type":"gemma4"}"#.utf8)
        let weightBytes = Data(repeating: 0xAB, count: 65_536)
        let files: [String: Data] = [
            "/config.json": configBytes,
            "/model.safetensors": weightBytes,
        ]
        let server = try LoopbackTestServer { req in
            if let body = files[req.path] {
                return LoopbackTestServer.Response(status: 200, headers: [:], body: body)
            }
            return .text("not found", status: 404)
        }
        defer { server.stop() }

        let manifest = try Self.signedManifest(
            baseURL: server.baseURL,
            artifacts: [
                ModelArtifact(filename: "config.json", sha256: Self.sha256(configBytes), sizeBytes: Int64(configBytes.count)),
                ModelArtifact(filename: "model.safetensors", sha256: Self.sha256(weightBytes), sizeBytes: Int64(weightBytes.count)),
            ],
            key: key
        )
        let manager = ModelDownloadManager(modelsDirectory: tmp.url, allowedPrefixes: [server.baseURL])
        #expect(manager.state(for: manifest.profileID) == .notInstalled)

        await manager.download(manifest: manifest, publicKey: key.publicKey)

        guard case .installed(let dir) = manager.state(for: manifest.profileID) else {
            Issue.record("Expected installed state, got \(manager.state(for: manifest.profileID))")
            return
        }
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("model.safetensors").path))
        #expect(manager.installedDirectory(for: manifest.profileID) == dir)

        // Fresh manager instance discovers existing verified installation on disk.
        let reloaded = ModelDownloadManager(modelsDirectory: tmp.url, allowedPrefixes: [server.baseURL])
        reloaded.refreshInstalledStates(profileIDs: [manifest.profileID])
        #expect(reloaded.installedDirectory(for: manifest.profileID) == dir)

        // Delete removes weights cleanly.
        try reloaded.delete(profileID: manifest.profileID)
        #expect(reloaded.state(for: manifest.profileID) == .notInstalled)
        #expect(reloaded.installedDirectory(for: manifest.profileID) == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test("Rejects corrupted bytes on SHA-256 mismatch and leaves nothing installed")
    @MainActor
    func rejectsChecksumMismatch() async throws {
        let tmp = try TempDir()
        let key = Curve25519.Signing.PrivateKey()
        let expectedBytes = Data("clean model bytes".utf8)
        let tamperedBytes = Data("TAMPERED model xx".utf8)
        let server = try LoopbackTestServer { _ in
            LoopbackTestServer.Response(status: 200, headers: [:], body: tamperedBytes)
        }
        defer { server.stop() }

        let manifest = try Self.signedManifest(
            baseURL: server.baseURL,
            artifacts: [
                ModelArtifact(filename: "model.bin", sha256: Self.sha256(expectedBytes), sizeBytes: Int64(expectedBytes.count)),
            ],
            key: key
        )
        let manager = ModelDownloadManager(modelsDirectory: tmp.url, allowedPrefixes: [server.baseURL])
        await manager.download(manifest: manifest, publicKey: key.publicKey)

        #expect(manager.installedDirectory(for: manifest.profileID) == nil)
        guard case .failed(let message) = manager.state(for: manifest.profileID) else {
            Issue.record("Expected failed state on checksum mismatch")
            return
        }
        #expect(message.lowercased().contains("checksum"))
    }

    @Test("Resumes partial staging downloads using HTTP Range requests")
    @MainActor
    func resumesPartialDownloadWithRangeHeader() async throws {
        let tmp = try TempDir()
        let key = Curve25519.Signing.PrivateKey()
        let fullBytes = Data((0..<1024).map { UInt8($0 % 251) })
        let sawRange = LockedCounter()
        let server = try LoopbackTestServer { req in
            if let rangeHeader = req.headers["range"], rangeHeader.hasPrefix("bytes=") {
                let startText = rangeHeader.dropFirst("bytes=".count).split(separator: "-").first ?? "0"
                let offset = Int(startText) ?? 0
                if offset > 0 && offset < fullBytes.count {
                    sawRange.increment()
                    let slice = Data(fullBytes[offset...])
                    return LoopbackTestServer.Response(status: 206, headers: [:], body: slice)
                }
            }
            return LoopbackTestServer.Response(status: 200, headers: [:], body: fullBytes)
        }
        defer { server.stop() }

        let manifest = try Self.signedManifest(
            baseURL: server.baseURL,
            artifacts: [
                ModelArtifact(filename: "weights.bin", sha256: Self.sha256(fullBytes), sizeBytes: Int64(fullBytes.count)),
            ],
            key: key
        )
        // Simulate a previously paused download with the first 400 bytes in staging.
        let stagingDir = tmp.url.appendingPathComponent(".staging/\(manifest.profileID)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try Data(fullBytes[..<400]).write(to: stagingDir.appendingPathComponent("weights.bin.part"))

        let manager = ModelDownloadManager(modelsDirectory: tmp.url, allowedPrefixes: [server.baseURL])
        await manager.download(manifest: manifest, publicKey: key.publicKey)

        #expect(sawRange.value == 1)
        guard case .installed(let dir) = manager.state(for: manifest.profileID) else {
            Issue.record("Expected installed after resume, got \(manager.state(for: manifest.profileID))")
            return
        }
        let installedBytes = try Data(contentsOf: dir.appendingPathComponent("weights.bin"))
        #expect(installedBytes == fullBytes)
    }

    @Test("Blocks redirects to untrusted hosts")
    @MainActor
    func blocksUntrustedRedirectHost() async throws {
        let tmp = try TempDir()
        let key = Curve25519.Signing.PrivateKey()
        let bytes = Data("hello".utf8)
        let server = try LoopbackTestServer { _ in
            .text("", status: 302, headers: ["Location": "https://evil.example/payload.bin"])
        }
        defer { server.stop() }

        let manifest = try Self.signedManifest(
            baseURL: server.baseURL,
            artifacts: [ModelArtifact(filename: "payload.bin", sha256: Self.sha256(bytes), sizeBytes: Int64(bytes.count))],
            key: key
        )
        let manager = ModelDownloadManager(modelsDirectory: tmp.url, allowedPrefixes: [server.baseURL])
        await manager.download(manifest: manifest, publicKey: key.publicKey)

        #expect(manager.installedDirectory(for: manifest.profileID) == nil)
        guard case .failed = manager.state(for: manifest.profileID) else {
            Issue.record("Expected failure on untrusted redirect")
            return
        }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
