// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation
import Observation

/// Lifecycle state of an optional downloaded model stored in Application Support.
public enum ModelDownloadState: Equatable, Sendable {
    case notInstalled
    case downloading(progress: Double, bytesWritten: Int64, totalBytes: Int64)
    case paused(progress: Double)
    case verifying
    case installed(URL)
    case failed(String)
}

/// Manages opt-in downloads, HTTP Range pause/resume, Ed25519 + SHA-256
/// verification, and deletion of optional on-device models (#61).
/// Never downloads automatically and never moves unverified files into place.
@MainActor
@Observable
public final class ModelDownloadManager {
    private nonisolated static let verifiedMarker = ".linden-verified.json"

    private(set) var states: [String: ModelDownloadState] = [:]

    private let modelsDirectory: URL
    private let allowedPrefixes: [String]
    private let session: URLSession
    @ObservationIgnored private var activeTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pausedProfiles: Set<String> = []

    public nonisolated static func defaultModelsDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Linden/Models", isDirectory: true)
    }

    nonisolated static func verifiedDirectory(
        for profileID: String,
        in modelsDirectory: URL = defaultModelsDirectory()
    ) -> URL? {
        let dir = modelsDirectory.appendingPathComponent(profileID, isDirectory: true)
        let marker = dir.appendingPathComponent(verifiedMarker)
        return FileManager.default.fileExists(atPath: marker.path) ? dir : nil
    }

    public init(modelsDirectory: URL = defaultModelsDirectory()) {
        self.modelsDirectory = modelsDirectory
        self.allowedPrefixes = ModelManifestVerifier.defaultAllowedPrefixes
        self.session = ReleaseSession.make(allowedHosts: ModelManifestVerifier.allowedRedirectHosts)
    }

    init(modelsDirectory: URL, allowedPrefixes: [String]) {
        self.modelsDirectory = modelsDirectory
        self.allowedPrefixes = allowedPrefixes
        var hosts = ModelManifestVerifier.allowedRedirectHosts
        for prefix in allowedPrefixes {
            if let host = URL(string: prefix)?.host { hosts.insert(host.lowercased()) }
        }
        self.session = ReleaseSession.make(allowedHosts: hosts)
    }

    public func state(for profileID: String) -> ModelDownloadState {
        states[profileID] ?? (installedDirectory(for: profileID).map { .installed($0) } ?? .notInstalled)
    }

    func installedDirectory(for profileID: String) -> URL? {
        let dir = finalDirectory(for: profileID)
        let marker = dir.appendingPathComponent(Self.verifiedMarker)
        return FileManager.default.fileExists(atPath: marker.path) ? dir : nil
    }

    public func refreshInstalledStates(profileIDs: [String]) {
        for id in profileIDs where activeTasks[id] == nil {
            if let dir = installedDirectory(for: id) {
                states[id] = .installed(dir)
            } else if case .installed = states[id] {
                states[id] = .notInstalled
            }
        }
    }

    public func pause(profileID: String) {
        guard let task = activeTasks.removeValue(forKey: profileID) else { return }
        pausedProfiles.insert(profileID)
        task.cancel()
        if case .downloading(let progress, _, _) = states[profileID] {
            states[profileID] = .paused(progress: progress)
        }
    }

    public func delete(profileID: String) throws {
        activeTasks.removeValue(forKey: profileID)?.cancel()
        pausedProfiles.remove(profileID)
        let fileManager = FileManager.default
        for url in [finalDirectory(for: profileID), stagingDirectory(for: profileID)]
        where fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        states[profileID] = .notInstalled
    }

    func download(manifest: ModelManifest, publicKey: Curve25519.Signing.PublicKey) async {
        activeTasks.removeValue(forKey: manifest.profileID)?.cancel()
        pausedProfiles.remove(manifest.profileID)
        let task = Task<Void, Never> { [weak self] in
            await self?.runDownload(manifest: manifest, publicKey: publicKey)
        }
        activeTasks[manifest.profileID] = task
        await task.value
        activeTasks.removeValue(forKey: manifest.profileID)
    }

    private func runDownload(manifest: ModelManifest, publicKey: Curve25519.Signing.PublicKey) async {
        let profileID = manifest.profileID
        do {
            let baseURL = try validateManifest(manifest, publicKey: publicKey)
            let staging = try prepareStagingDirectory(for: profileID)
            let totalBytes = max(1, manifest.totalSizeBytes)
            try await fetchArtifacts(manifest.artifacts, baseURL: baseURL, staging: staging,
                                     profileID: profileID, totalBytes: totalBytes)
            states[profileID] = .verifying
            try verifyAndInstall(manifest: manifest, staging: staging)
            states[profileID] = .installed(finalDirectory(for: profileID))
        } catch is CancellationError {
            if !pausedProfiles.contains(profileID) {
                states[profileID] = .notInstalled
            }
        } catch {
            try? FileManager.default.removeItem(at: stagingDirectory(for: profileID))
            states[profileID] = .failed(error.localizedDescription)
        }
    }

    private func validateManifest(
        _ manifest: ModelManifest,
        publicKey: Curve25519.Signing.PublicKey
    ) throws(ModelVerificationError) -> URL {
        let baseURL = try ModelManifestVerifier.validateReleaseURL(manifest.baseURL, allowedPrefixes: allowedPrefixes)
        guard !manifest.artifacts.isEmpty else {
            throw .downloadFailed("manifest contains no artifacts")
        }
        for artifact in manifest.artifacts {
            try ModelManifestVerifier.validateArtifactName(artifact.filename)
        }
        try ModelManifestVerifier.verifySignature(of: manifest, publicKey: publicKey)
        return baseURL
    }

    private func fetchArtifacts(
        _ artifacts: [ModelArtifact],
        baseURL: URL,
        staging: URL,
        profileID: String,
        totalBytes: Int64
    ) async throws {
        var completedPrior: Int64 = 0
        for artifact in artifacts {
            try Task.checkCancellation()
            let partURL = staging.appendingPathComponent(artifact.filename + ".part")
            let existingSize = fileSize(at: partURL)
            if existingSize < artifact.sizeBytes {
                try await streamArtifact(from: baseURL.appendingPathComponent(artifact.filename),
                                         to: partURL,
                                         resumeOffset: existingSize,
                                         onProgress: { [weak self] written in
                                             let totalDone = min(totalBytes, completedPrior + written)
                                             let ratio = Double(totalDone) / Double(totalBytes)
                                             self?.states[profileID] = .downloading(progress: ratio,
                                                                                    bytesWritten: totalDone,
                                                                                    totalBytes: totalBytes)
                                         })
            }
            completedPrior += artifact.sizeBytes
            states[profileID] = .downloading(progress: Double(min(completedPrior, totalBytes)) / Double(totalBytes),
                                             bytesWritten: min(completedPrior, totalBytes),
                                             totalBytes: totalBytes)
        }
    }

    private func streamArtifact(
        from url: URL,
        to partURL: URL,
        resumeOffset: Int64,
        onProgress: @MainActor (Int64) -> Void
    ) async throws {
        var request = URLRequest(url: url)
        if resumeOffset > 0 {
            request.setValue("bytes=\(resumeOffset)-", forHTTPHeaderField: "Range")
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 206 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw ModelVerificationError.downloadFailed("HTTP \(status) fetching \(url.lastPathComponent)")
        }
        let appending = http.statusCode == 206 && resumeOffset > 0
        let handle = try openPartHandle(at: partURL, append: appending)
        defer { try? handle.close() }
        var written: Int64 = appending ? resumeOffset : 0
        var buffer = Data()
        buffer.reserveCapacity(65_536)
        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                onProgress(written)
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            written += Int64(buffer.count)
            onProgress(written)
        }
    }

    private func verifyAndInstall(manifest: ModelManifest, staging: URL) throws {
        let fileManager = FileManager.default
        for artifact in manifest.artifacts {
            let partURL = staging.appendingPathComponent(artifact.filename + ".part")
            try ModelManifestVerifier.verifyFile(at: partURL, against: artifact)
            let finalArtifactURL = staging.appendingPathComponent(artifact.filename)
            if fileManager.fileExists(atPath: finalArtifactURL.path) { try fileManager.removeItem(at: finalArtifactURL) }
            try fileManager.moveItem(at: partURL, to: finalArtifactURL)
        }
        let markerData = try JSONEncoder().encode(manifest)
        try markerData.write(to: staging.appendingPathComponent(Self.verifiedMarker), options: .atomic)
        let target = finalDirectory(for: manifest.profileID)
        if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
        try fileManager.moveItem(at: staging, to: target)
    }

    private func prepareStagingDirectory(for profileID: String) throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        let staging = stagingDirectory(for: profileID)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        return staging
    }

    private func openPartHandle(at url: URL, append: Bool) throws -> FileHandle {
        let fileManager = FileManager.default
        if !append || !fileManager.fileExists(atPath: url.path) {
            fileManager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forWritingTo: url)
        if append { try handle.seekToEnd() }
        return handle
    }

    private func fileSize(at url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func finalDirectory(for profileID: String) -> URL {
        modelsDirectory.appendingPathComponent(profileID, isDirectory: true)
    }

    private func stagingDirectory(for profileID: String) -> URL {
        modelsDirectory.appendingPathComponent(".staging/\(profileID)", isDirectory: true)
    }
}

/// URLSession allowing redirects only to pinned release hosts (or loopback in tests).
private enum ReleaseSession {
    static func make(allowedHosts: Set<String>) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        return URLSession(configuration: config, delegate: ReleaseRedirectGuard(allowedHosts: allowedHosts), delegateQueue: nil)
    }
}

private final class ReleaseRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    private let allowedHosts: Set<String>

    init(allowedHosts: Set<String>) {
        self.allowedHosts = allowedHosts
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              let host = url.host?.lowercased(),
              allowedHosts.contains(host),
              url.scheme?.lowercased() == "https" || host == "127.0.0.1" || host == "localhost" else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
