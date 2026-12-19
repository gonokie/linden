// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension LindenModel {
    /// Switches one rule on or off without opening its editor.
    public func setRuleEnabled(_ enabled: Bool, _ ruleID: Rule.ID, in folderID: WatchedFolder.ID) {
        update(folderID) { folder in
            guard let index = folder.rules.firstIndex(where: { $0.id == ruleID }) else { return }
            folder.rules[index].isEnabled = enabled
        }
    }

    /// Moves a dragged rule into the place of the rule it was dropped on.
    public func moveRule(_ ruleID: Rule.ID, onto targetID: Rule.ID, in folderID: WatchedFolder.ID) {
        guard let folder = folders.first(where: { $0.id == folderID }),
              let source = folder.rules.firstIndex(where: { $0.id == ruleID }),
              let target = folder.rules.firstIndex(where: { $0.id == targetID }),
              source != target else { return }
        moveRule(in: folderID, from: source, to: target)
    }
}
