import Foundation
import MailDomain

/// Multi-selection state machine (REQ-0046 / SCN-0033). Kept out of the main file so
/// `MailboxViewModel.swift` stays inside its line budget. No new dependencies: every
/// operation is pure view state over `visibleMessages`.
extension MailboxViewModel {

    /// View-facing selection by composite identity: replaces the whole selection.
    public func select(listKey: String) {
        guard visibleMessage(for: listKey) != nil else { return }
        guard selectedListKeys != [listKey] || selectedListKey != listKey else { return }
        selectionAnchorKey = listKey
        applySelection([listKey], primary: listKey, open: true)
    }

    /// Replaces the selection with exactly `keys` (native List binding, keyboard and
    /// accessibility path). Keys that are no longer visible are dropped.
    public func setSelection(_ keys: Set<String>) {
        let order = visibleMessages.map(Self.listKey(for:))
        let filtered = keys.intersection(order)
        guard filtered != selectedListKeys else { return }
        let primary: String?
        if let current = selectedListKey, filtered.contains(current) {
            primary = current
        } else {
            primary = order.first(where: filtered.contains)
        }
        selectionAnchorKey = primary
        applySelection(filtered, primary: primary, open: true)
    }

    /// ⌘-click: adds or removes one row. Adding moves the primary to the clicked row;
    /// removing the primary hands it to the nearest remaining selection.
    public func toggleSelection(listKey: String) {
        guard visibleMessage(for: listKey) != nil else { return }
        var keys = selectedListKeys
        let adding = !keys.contains(listKey)
        if adding {
            keys.insert(listKey)
        } else {
            keys.remove(listKey)
        }

        let primary: String?
        if adding {
            primary = listKey
            selectionAnchorKey = listKey
        } else {
            primary = selectedListKey == listKey
                ? nearestSelection(after: listKey, keys: keys)
                : selectedListKey
            if selectionAnchorKey == listKey {
                selectionAnchorKey = primary
            }
        }
        applySelection(keys, primary: primary, open: true)
    }

    /// ⇧-click: replaces the selection with the contiguous visible range from the anchor
    /// to `listKey`. The primary becomes the clicked row; the anchor stays put.
    public func extendSelection(to listKey: String) {
        let order = visibleMessages.map(Self.listKey(for:))
        guard let target = order.firstIndex(of: listKey) else { return }
        let anchorKey = selectionAnchorKey.flatMap { order.contains($0) ? $0 : nil }
            ?? selectedListKey.flatMap { order.contains($0) ? $0 : nil }
            ?? listKey
        guard let anchor = order.firstIndex(of: anchorKey) else { return }
        let range = order[min(anchor, target)...max(anchor, target)]
        applySelection(Set(range), primary: listKey, open: true)
    }

    /// Keeps the selection consistent after a reload (sync, search, folder change):
    /// drops vanished rows, keeps the primary when it survives, otherwise falls back to
    /// the first surviving row or `autoSelect`.
    func pruneSelection(autoSelect: Bool) {
        let order = visibleMessages
        let visibleKeys = Set(order.map(Self.listKey(for:)))
        var keys = selectedListKeys.intersection(visibleKeys)
        if keys.isEmpty,
           let id = selection.messageID,
           let message = order.first(where: { $0.serverID == id }) {
            // Compatibility for callers/tests that only set `selection.messageID`.
            keys = [Self.listKey(for: message)]
        }
        guard !keys.isEmpty else {
            if autoSelect, let first = order.first {
                select(first, open: true)
            } else {
                clearSelection()
            }
            return
        }

        let primary: String
        if let current = selectedListKey, keys.contains(current) {
            primary = current
        } else if let id = selection.messageID,
                  let message = order.first(where: { $0.serverID == id && keys.contains(Self.listKey(for: $0)) }) {
            primary = Self.listKey(for: message)
        } else if let first = order.first(where: { keys.contains(Self.listKey(for: $0)) }) {
            primary = Self.listKey(for: first)
        } else {
            clearSelection()
            return
        }
        if let anchor = selectionAnchorKey {
            if !visibleKeys.contains(anchor) { selectionAnchorKey = primary }
        } else {
            selectionAnchorKey = primary
        }
        applySelection(keys, primary: primary, open: true)
    }

    func visibleMessage(for listKey: String) -> Message? {
        visibleMessages.first { Self.listKey(for: $0) == listKey }
    }

    /// Single write point for the selection trio (`selectedListKeys`, `selectedListKey`,
    /// `selection.messageID`) plus the reading-pane side effects of a primary change.
    func applySelection(_ keys: Set<String>, primary: String?, open: Bool) {
        guard let primary, let message = visibleMessage(for: primary) else {
            selectedListKeys = []
            selectedListKey = nil
            selection.messageID = nil
            meetingInvite = nil
            clearBody()
            dwell.cancel()
            return
        }

        let primaryChanged = selectedListKey != primary
        selectedListKeys = keys
        selectedListKey = primary
        selection.messageID = message.serverID
        refreshSelectedMeeting()
        refreshDwell()
        if !open {
            clearBody()
        } else if primaryChanged || body == .none {
            // List reloads (sync/search/mark-read) must not retry a failed body.
            startBodyLoad()
        }
    }

    /// Nearest selected row to `key` in visible order, preferring the row below.
    private func nearestSelection(after key: String, keys: Set<String>) -> String? {
        let order = visibleMessages.map(Self.listKey(for:))
        guard let index = order.firstIndex(of: key) else {
            return order.first(where: keys.contains)
        }
        if index + 1 < order.count {
            for candidate in order[(index + 1)...] where keys.contains(candidate) {
                return candidate
            }
        }
        if index > 0 {
            for candidate in order[..<index].reversed() where keys.contains(candidate) {
                return candidate
            }
        }
        return nil
    }
}
