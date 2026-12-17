// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Why a local model server URL was refused.
public enum LoopbackURLError: Error, Equatable, Sendable, LocalizedError {
    case invalidURL
    case unsupportedScheme(String)
    case userinfoNotAllowed
    case nonLoopbackHost(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            "Enter a valid local server address such as http://127.0.0.1:11434."
        case .unsupportedScheme(let scheme):
            "Only http and https are allowed for local servers (got \"\(scheme)\")."
        case .userinfoNotAllowed:
            "Server addresses cannot contain a username or password."
        case .nonLoopbackHost(let host):
            "Only local-machine addresses (127.0.0.1, ::1, localhost) are allowed; refused \"\(host)\"."
        }
    }
}

/// Enforces the on-device privacy boundary for local model servers (#60):
/// every URL must point at the local Mac itself (127.0.0.1, ::1, or localhost),
/// with no userinfo, no system proxy routing, and all HTTP redirects blocked.
public enum LoopbackURL {
    private static let allowedHosts: Set<String> = ["127.0.0.1", "::1", "localhost"]

    public static func validate(_ raw: String) throws(LoopbackURLError) -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed) else {
            throw .invalidURL
        }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw .unsupportedScheme(components.scheme ?? "")
        }
        guard components.user == nil && components.password == nil else {
            throw .userinfoNotAllowed
        }
        guard let rawHost = components.host, !rawHost.isEmpty else {
            throw .invalidURL
        }
        let normalized = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard allowedHosts.contains(normalized) else {
            throw .nonLoopbackHost(rawHost)
        }
        components.query = nil
        components.fragment = nil
        while components.path.hasSuffix("/") { components.path.removeLast() }
        guard let url = components.url else { throw .invalidURL }
        return url
    }
}

/// Refuses all HTTP redirects so a local server can never forward file text
/// to a remote host.
final class LoopbackRedirectBlocker: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum LoopbackSession {
    static func make(timeout: TimeInterval = 60) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout * 2, 120)
        return URLSession(configuration: config, delegate: LoopbackRedirectBlocker(), delegateQueue: nil)
    }
}
