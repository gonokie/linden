// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Minimal HTTP/1.1 test server bound strictly to 127.0.0.1 on an ephemeral port.
/// Used to exercise real `URLSession` loopback calls, headers, JSON payloads,
/// HTTP status codes, and redirect blocking without touching the internet.
final class LoopbackTestServer: @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        let headers: [String: String]
        let body: Data
    }

    struct Response: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        static func json(_ object: Any, status: Int = 200) -> Response {
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            return Response(status: status, headers: ["Content-Type": "application/json"], body: data)
        }

        static func text(_ string: String, status: Int = 200, headers: [String: String] = [:]) -> Response {
            Response(status: status, headers: headers, body: Data(string.utf8))
        }
    }

    let port: UInt16
    var baseURL: String { "http://127.0.0.1:\(port)" }

    private let listenFD: Int32
    private let handler: @Sendable (Request) -> Response
    private let queue = DispatchQueue(label: "dev.gonokie.linden.test-server")
    private let lock = NSLock()
    private var stopped = false

    init(handler: @escaping @Sendable (Request) -> Response) throws {
        self.handler = handler
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { throw POSIXError(.EIO) }
        var reuse: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(sock, 16) == 0 else {
            close(sock)
            throw POSIXError(.EADDRINUSE)
        }

        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let gotName = withUnsafeMutablePointer(to: &assigned) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &length) }
        }
        guard gotName == 0 else {
            close(sock)
            throw POSIXError(.EIO)
        }
        port = UInt16(bigEndian: assigned.sin_port)
        listenFD = sock
        queue.async { [weak self] in self?.acceptLoop() }
    }

    deinit { stop() }

    func stop() {
        let shouldClose = lock.withLock { () -> Bool in
            guard !stopped else { return false }
            stopped = true
            return true
        }
        if shouldClose {
            shutdown(listenFD, SHUT_RDWR)
            close(listenFD)
        }
    }

    private func acceptLoop() {
        while true {
            let clientFD = accept(listenFD, nil, nil)
            if clientFD < 0 { break }
            handle(clientFD)
            close(clientFD)
        }
    }

    private func handle(_ clientFD: Int32) {
        guard let request = readRequest(clientFD) else { return }
        let response = handler(request)
        var head = "HTTP/1.1 \(response.status) OK\r\nContent-Length: \(response.body.count)\r\nConnection: close\r\n"
        for (key, value) in response.headers { head += "\(key): \(value)\r\n" }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(response.body)
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < payload.count {
                let written = write(clientFD, base.advanced(by: sent), payload.count - sent)
                if written <= 0 { break }
                sent += written
            }
        }
    }

    private func readRequest(_ clientFD: Int32) -> Request? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let separator = Data("\r\n\r\n".utf8)
        var headerEnd: Range<Data.Index>?
        var contentLength = 0
        while true {
            let count = read(clientFD, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(chunk, count: count)
            if headerEnd == nil, let range = buffer.range(of: separator) {
                headerEnd = range
                let headerText = String(data: buffer[..<range.lowerBound], encoding: .utf8) ?? ""
                for line in headerText.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("content-length:") {
                    contentLength = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
                }
            }
            if let range = headerEnd, buffer.count >= range.upperBound + contentLength { break }
        }
        guard let range = headerEnd else { return nil }
        let headerText = String(data: buffer[..<range.lowerBound], encoding: .utf8) ?? ""
        let headerLines = headerText.components(separatedBy: "\r\n")
        let firstLine = headerLines.first ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in headerLines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }
        let body = Data(buffer[range.upperBound..<min(buffer.count, range.upperBound + contentLength)])
        return Request(path: String(parts[1]), headers: headers, body: body)
    }
}
