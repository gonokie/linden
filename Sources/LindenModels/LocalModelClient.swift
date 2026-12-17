// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import LindenCore

/// One model reported by a running local server (Ollama, LM Studio, etc.).
public struct LocalModelInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
}

/// Errors talking to a local model server on loopback.
enum LocalModelClientError: Error, Equatable, Sendable, LocalizedError {
    case invalidURL(LoopbackURLError)
    case serverUnreachable(String)
    case badResponse(Int)
    case malformedJSON

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let error):
            error.errorDescription
        case .serverUnreachable(let detail):
            "Couldn't reach the local model server: \(detail)"
        case .badResponse(let status):
            "The local model server returned HTTP \(status)."
        case .malformedJSON:
            "The local model server returned an unreadable answer."
        }
    }
}

/// Minimal HTTP client restricted strictly to loopback addresses.
public struct LocalModelClient: Sendable {
    private let session: URLSession

    public init(timeout: TimeInterval = 60) {
        session = LoopbackSession.make(timeout: timeout)
    }

    /// Lists models installed on a running local server.
    public func listModels(serverKind: LocalServerKind, baseURL: String) async throws -> [LocalModelInfo] {
        let base: URL
        do {
            base = try LoopbackURL.validate(baseURL)
        } catch {
            throw LocalModelClientError.invalidURL(error)
        }
        let endpoint = switch serverKind {
        case .ollama: base.appendingPathComponent("api/tags")
        case .openAICompatible: base.appendingPathComponent("v1/models")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        let data = try await send(request)
        switch serverKind {
        case .ollama:
            guard let response = try? JSONDecoder().decode(OllamaTagsResponse.self, from: data) else {
                throw LocalModelClientError.malformedJSON
            }
            return uniqueSorted(response.models.map(\.name))
        case .openAICompatible:
            guard let response = try? JSONDecoder().decode(OpenAIModelsResponse.self, from: data) else {
                throw LocalModelClientError.malformedJSON
            }
            return uniqueSorted(response.data.map(\.id))
        }
    }

    func postJSON(to endpoint: URL, body: Data) async throws -> Data {
        do {
            _ = try LoopbackURL.validate(endpoint.absoluteString)
        } catch {
            throw LocalModelClientError.invalidURL(error)
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw LocalModelClientError.serverUnreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw LocalModelClientError.serverUnreachable("unexpected response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LocalModelClientError.badResponse(http.statusCode)
        }
        return data
    }

    private func uniqueSorted(_ names: [String]) -> [LocalModelInfo] {
        var seen = Set<String>()
        return names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { LocalModelInfo(id: $0, name: $0) }
    }
}

private struct OllamaTagsResponse: Decodable {
    struct Model: Decodable { let name: String }
    let models: [Model]
}

private struct OpenAIModelsResponse: Decodable {
    struct Model: Decodable { let id: String }
    let data: [Model]
}
