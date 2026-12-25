// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import LindenCore

@Suite("Explanations: user-facing wording for skips, failures, and undo errors")
struct ExplanationsTests {
    private struct Case {
        let explanation: String
        let raw: String          // String(describing:) of the value — the unreadable form
        let rawName: String      // case label, for diagnostics only
        let detail: String?
    }

    private func expectReadable(_ cases: [Case]) {
        for item in cases {
            #expect(
                !item.explanation.isEmpty,
                "explanation is empty for \(item.rawName)"
            )
            #expect(
                item.explanation != item.raw,
                "explanation for \(item.rawName) is the raw enum dump: \(item.raw)"
            )
            #expect(
                !item.explanation.contains("/"),
                "explanation shows a full path instead of a file name: \(item.explanation)"
            )
            if let detail = item.detail {
                #expect(
                    item.explanation.contains(detail),
                    "explanation for \(item.rawName) omits its detail: \(item.explanation)"
                )
            }
        }
    }

    @Test("Every SkipReason reads as a plain phrase, not a raw enum name")
    func skipReasons() {
        let invalidDestination = SkipReason
            .invalidDestination("the destination is outside the watched folder")
        let unreadable = SkipReason
            .unreadable("the file vanished between listing and planning")
        let cases: [Case] = [
            Case(
                explanation: SkipReason.busy.explanation,
                raw: String(describing: SkipReason.busy),
                rawName: "busy",
                detail: nil
            ),
            Case(
                explanation: SkipReason.symbolicLink.explanation,
                raw: String(describing: SkipReason.symbolicLink),
                rawName: "symbolicLink",
                detail: nil
            ),
            Case(
                explanation: SkipReason.notARegularFile.explanation,
                raw: String(describing: SkipReason.notARegularFile),
                rawName: "notARegularFile",
                detail: nil
            ),
            Case(
                explanation: SkipReason.noMatchingRule.explanation,
                raw: String(describing: SkipReason.noMatchingRule),
                rawName: "noMatchingRule",
                detail: nil
            ),
            Case(
                explanation: SkipReason.alreadyInPlace.explanation,
                raw: String(describing: SkipReason.alreadyInPlace),
                rawName: "alreadyInPlace",
                detail: nil
            ),
            Case(
                explanation: invalidDestination.explanation,
                raw: String(describing: invalidDestination),
                rawName: "invalidDestination",
                detail: "the destination is outside the watched folder"
            ),
            Case(
                explanation: unreadable.explanation,
                raw: String(describing: unreadable),
                rawName: "unreadable",
                detail: "the file vanished between listing and planning"
            ),
        ]
        expectReadable(cases)
    }

    @Test("Every ExecutionFailureReason reads as a plain phrase, not a raw enum name")
    func executionFailures() {
        let unsafeDestination = ExecutionFailureReason
            .unsafeDestination("the destination folder no longer exists")
        let io = ExecutionFailureReason.io("permission denied")
        let cases: [Case] = [
            Case(
                explanation: ExecutionFailureReason.unverifiable.explanation,
                raw: String(describing: ExecutionFailureReason.unverifiable),
                rawName: "unverifiable",
                detail: nil
            ),
            Case(
                explanation: ExecutionFailureReason.sourceChanged.explanation,
                raw: String(describing: ExecutionFailureReason.sourceChanged),
                rawName: "sourceChanged",
                detail: nil
            ),
            Case(
                explanation: ExecutionFailureReason.destinationExists.explanation,
                raw: String(describing: ExecutionFailureReason.destinationExists),
                rawName: "destinationExists",
                detail: nil
            ),
            Case(
                explanation: unsafeDestination.explanation,
                raw: String(describing: unsafeDestination),
                rawName: "unsafeDestination",
                detail: "the destination folder no longer exists"
            ),
            Case(
                explanation: io.explanation,
                raw: String(describing: io),
                rawName: "io",
                detail: "permission denied"
            ),
        ]
        expectReadable(cases)
    }

    @Test("Every UndoError reads as a plain phrase, not a raw enum name")
    func undoErrors() {
        let io = UndoError.io("the original folder could not be created")
        let cases: [Case] = [
            Case(
                explanation: UndoError.notFound.explanation,
                raw: String(describing: UndoError.notFound),
                rawName: "notFound",
                detail: nil
            ),
            Case(
                explanation: UndoError.notApplied.explanation,
                raw: String(describing: UndoError.notApplied),
                rawName: "notApplied",
                detail: nil
            ),
            Case(
                explanation: UndoError.fileMissing.explanation,
                raw: String(describing: UndoError.fileMissing),
                rawName: "fileMissing",
                detail: nil
            ),
            Case(
                explanation: UndoError.fileChanged.explanation,
                raw: String(describing: UndoError.fileChanged),
                rawName: "fileChanged",
                detail: nil
            ),
            Case(
                explanation: UndoError.originalOccupied.explanation,
                raw: String(describing: UndoError.originalOccupied),
                rawName: "originalOccupied",
                detail: nil
            ),
            Case(
                explanation: UndoError.originalFolderMissing.explanation,
                raw: String(describing: UndoError.originalFolderMissing),
                rawName: "originalFolderMissing",
                detail: nil
            ),
            Case(
                explanation: UndoError.originalFolderMoved.explanation,
                raw: String(describing: UndoError.originalFolderMoved),
                rawName: "originalFolderMoved",
                detail: nil
            ),
            Case(
                explanation: io.explanation,
                raw: String(describing: io),
                rawName: "io",
                detail: "the original folder could not be created"
            ),
        ]
        expectReadable(cases)
    }
}
