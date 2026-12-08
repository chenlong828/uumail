import Foundation
import MailDomain
import Scenes

/// Search, dwell and foreground rules (split out of `MailboxViewModel.swift`).
extension MailboxViewModel {
    // MARK: - Search

    /// Local FTS search; an empty query restores the selected folder's list. Search mode
    /// never feeds the dwell timer, whether entering or staying in results.
    public func search(_ query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        selection.searchQuery = trimmed
        do {
            try reloadCurrentList(autoSelect: trimmed.isEmpty)
        } catch {
            messages = []
            sync.phase = .failed(ErrorText.text(for: error))
        }
        refreshDwell()
    }

    // MARK: - Dwell

    func refreshDwell() {
        guard let message = selectedMessage, let ref = ref(for: message) else {
            dwell.cancel()
            return
        }
        let inSearch = !selection.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        dwell.update(target: ref, isUnread: !message.isRead, isActive: isApplicationActive && !inSearch)
    }

    func ref(for message: Message) -> MessageRef? {
        guard let folder = message.folderID ?? selection.folderID else { return nil }
        return MessageRef(folderID: folder, serverID: message.serverID)
    }

    /// Foreground/background forwarding from the view. The view model owns the timer rule.
    public func setApplicationActive(_ active: Bool) {
        isApplicationActive = active
        refreshDwell()
    }

    // MARK: - Local reads

    /// Surfaces a local list reload failure from extensions in other files (the setter of
    /// `sync` is private to this file).
    func presentLocalListFailure(_ error: Error) {
        sync.phase = .failed(ErrorText.text(for: error))
    }
}
