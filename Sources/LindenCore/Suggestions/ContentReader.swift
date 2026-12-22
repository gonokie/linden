// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import UniformTypeIdentifiers
import Vision

/// Remembers what files say, in memory only, keyed by path and snapshot, so
/// folder previews and repeated runs don't read or recognize files again.
public final class ContentCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (snapshot: FileSnapshot, text: String?)] = [:]
    private let capacity: Int

    public init(capacity: Int = 5_000) {
        self.capacity = capacity
    }

    public func read(_ info: FileInfo) async -> String? {
        guard let snapshot = info.snapshot else { return await ContentReader.read(info.url) }
        let path = info.url.path
        if let cached = lock.withLock({ entries[path] }), cached.snapshot == snapshot { return cached.text }
        let text = await ContentReader.read(info.url)
        lock.withLock {
            if entries.count >= capacity { entries.removeAll(keepingCapacity: true) }
            entries[path] = (snapshot, text)
        }
        return text
    }
}

/// What a file is about, for the on-device model: text from text files and
/// PDFs (`ContentExtractor`), and for pictures and scanned PDFs, text
/// recognized with Apple's on-device Vision framework plus labels for what a
/// picture shows. Nothing leaves the Mac; the result is cleaned and capped
/// like any excerpt and is never stored.
enum ContentReader {
    /// Pictures larger than this aren't read.
    static let maxImageBytes: Int64 = 40 * 1024 * 1024
    /// Recognized text shorter than this is too little to go on, so labels are added.
    static let littleText = 40
    static let minimumLabelConfidence: Float = 0.3

    static func read(_ url: URL, limit: Int = ContentExtractor.defaultLimit) async -> String? {
        if let excerpt = ContentExtractor.excerpt(of: url, limit: limit) { return excerpt }
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        let described: String?
        if type.conforms(to: .image) {
            described = await readImage(url)
        } else if type.conforms(to: .pdf) {
            described = await readScannedPDF(url)
        } else {
            described = nil
        }
        guard let described else { return nil }
        let cleaned = ContentExtractor.clean(described, limit: limit)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Recognized text, then labels when there's little text; nil if neither.
    static func describe(text: String, labels: [String]) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if !text.isEmpty { parts.append("Text in the picture: " + text) }
        if text.count < littleText, !labels.isEmpty { parts.append("The picture shows: " + labels.joined(separator: ", ") + ".") }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private static func readImage(_ url: URL) async -> String? {
        guard let info = try? FileInfo.read(url), info.type == .regularFile, info.size <= maxImageBytes else { return nil }
        let text = await recognizeText { try await RecognizeTextRequest().perform(on: url) }
        let labels = text.count < littleText ? await classify { try await ClassifyImageRequest().perform(on: url) } : []
        return describe(text: text, labels: labels)
    }

    /// PDFs with no text layer: render the first page and read it like a picture.
    private static func readScannedPDF(_ url: URL) async -> String? {
        guard ContentExtractor.isSmallEnough(url, limit: ContentExtractor.maxPDFBytes),
              let document = CGPDFDocument(url as CFURL), !document.isEncrypted,
              let page = document.page(at: 1), let image = render(page) else { return nil }
        let text = await recognizeText { try await RecognizeTextRequest().perform(on: image) }
        return describe(text: text, labels: [])
    }

    /// The page as it's shown: its crop box, turned by its rotation.
    private static func render(_ page: CGPDFPage) -> CGImage? {
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let turned = page.rotationAngle % 180 != 0
        let shown = turned ? CGSize(width: box.height, height: box.width) : box.size
        let scale = min(2.0, 2_000 / max(shown.width, shown.height))
        let width = Int(shown.width * scale), height = Int(shown.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        // At the page's own size the transform only moves and turns it, never scales it.
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: shown),
                                                     rotate: 0, preserveAspectRatio: true))
        context.clip(to: box)
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private static func recognizeText(_ request: () async throws -> [RecognizedTextObservation]) async -> String {
        ((try? await request()) ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private static func classify(_ request: () async throws -> [ClassificationObservation]) async -> [String] {
        ((try? await request()) ?? [])
            .filter { $0.confidence >= minimumLabelConfidence }
            .sorted { $0.confidence > $1.confidence }
            .prefix(5)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }
}
