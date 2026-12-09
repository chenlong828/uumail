import Foundation
import MailDomain
import Scenes

/// Keyboard delete lives in its own file so the mailbox state machine stays under the
/// component line budget.
extension MailboxViewModel {

    /// Backspace/Delete: hide every selected row immediately, advance the selection, then
    /// let the scene confirm one message at a time. On the first failure the already
    /// deleted rows stay deleted and the failed row plus everything after it reappear and
    /// stay selected for a retry (REQ-0046 / SCN-0033).
    public func deleteSelected() async {
        guard !isDeleteInFlight else { return }
        normalizePrimarySelection()

        let order = visibleMessages
        let selected = order.filter { selectedListKeys.contains(Self.listKey(for: $0)) }
        guard !selected.isEmpty else { return }
        let refs = selected.compactMap(ref(for:))
        guard refs.count == selected.count else { return }

        let folderID = selection.folderID
        let query = selection.searchQuery
        let lastIndex = order.firstIndex { Self.listKey(for: $0) == Self.listKey(for: selected[selected.count - 1]) }
            ?? order.count - 1
        let next = nextSelection(after: lastIndex, in: order, selected: Set(selected.map(Self.listKey(for:))))
        let nextKey = next.map(Self.listKey(for:))

        guard deletion.begin(refs) else { return }
        isDeleteInFlight = true
        defer { isDeleteInFlight = false }
        dwell.cancel()

        selectionAnchorKey = nextKey
        applySelection(nextKey.map { [$0] } ?? [], primary: nextKey, open: true)

        let outcome = await deletion.commit(refs)
        let stillOnNext = selection.folderID == folderID
            && selection.searchQuery == query
            && selectedListKey == nextKey

        switch outcome {
        case .deleted:
            finishDeleted(refs)
        case .failed(let failedRef):
            finishFailed(refs: refs, failedRef: failedRef, stillOnNext: stillOnNext)
        case .ignored:
            break
        }
    }

    /// Compatibility for callers that only set the primary through the internal setter.
    private func normalizePrimarySelection() {
        if let key = selectedListKey, !selectedListKeys.contains(key),
           visibleMessage(for: key) != nil {
            selectedListKeys.insert(key)
            selectionAnchorKey = key
        }
    }

    private func finishDeleted(_ refs: [MessageRef]) {
        try? reloadCurrentList(autoSelect: false)
        deletion.clearHidden(refs)
        refreshDwell()
    }

    /// Keeps the successfully deleted rows deleted, restores the failed row and everything
    /// after it, and leaves them selected for a retry when the user is still on the
    /// advanced selection.
    private func finishFailed(refs: [MessageRef], failedRef: MessageRef, stillOnNext: Bool) {
        try? reloadCurrentList(autoSelect: false)
        deletion.clearHidden(refs)
        guard stillOnNext,
              let failedIndex = refs.firstIndex(of: failedRef),
              let failedMessage = messages.first(where: { ref(for: $0) == failedRef })
        else {
            refreshDwell()
            return
        }

        let failedKey = Self.listKey(for: failedMessage)
        var restored: Set<String> = []
        for ref in refs[failedIndex...] {
            if let message = messages.first(where: { self.ref(for: $0) == ref }) {
                restored.insert(Self.listKey(for: message))
            }
        }
        restored.formIntersection(Set(visibleMessages.map(Self.listKey(for:))))
        selectionAnchorKey = failedKey
        applySelection(restored, primary: failedKey, open: true)
        refreshDwell()
    }

    /// First surviving row after the deleted block, else the last surviving row before it.
    private func nextSelection(
        after lastIndex: Int,
        in order: [Message],
        selected: Set<String>
    ) -> Message? {
        if lastIndex + 1 < order.count {
            for candidate in order[(lastIndex + 1)...] where !selected.contains(Self.listKey(for: candidate)) {
                return candidate
            }
        }
        if lastIndex > 0 {
            for candidate in order[..<lastIndex].reversed() where !selected.contains(Self.listKey(for: candidate)) {
                return candidate
            }
        }
        return nil
    }
}
