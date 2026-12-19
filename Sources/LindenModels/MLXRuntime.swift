// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import MLX

/// Finds MLX's GPU shader library (a `.metallib`) and points MLX at it. MLX
/// stops the whole app when it can't find one, so Linden checks first and
/// reports its own models as unavailable instead.
enum MLXRuntime {
    enum Status: Equatable, Sendable {
        case available
        case unavailable(String)
    }

    /// Checked once per process, before anything uses MLX.
    static let prepared: Status = prepare()

    private static func prepare() -> Status {
        #if arch(arm64)
        let directories = ([Bundle.main] + Bundle.allBundles).compactMap(\.resourceURL)
        guard let library = firstExisting(candidates(environment: ProcessInfo.processInfo.environment,
                                                     resourceDirectories: directories)) else {
            return .unavailable("This copy of Linden is missing the GPU files its own models need. "
                                + "Choose another model in Settings.")
        }
        GPU.metallib = library
        return .available
        #else
        return .unavailable("Linden's own models need a Mac with Apple silicon.")
        #endif
    }

    /// Where to look, in order: an override for development and CI, the
    /// app's Resources, then where a SwiftPM or Xcode build puts MLX's bundle.
    static func candidates(environment: [String: String], resourceDirectories: [URL]) -> [URL] {
        let override = environment["LINDEN_MLX_METALLIB"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let bundled = resourceDirectories.flatMap { directory in
            [directory.appendingPathComponent("mlx.metallib"),
             directory.appendingPathComponent("mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib")]
        }
        return (override.map { [$0] } ?? []) + bundled
    }

    static func firstExisting(_ candidates: [URL]) -> URL? {
        candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
