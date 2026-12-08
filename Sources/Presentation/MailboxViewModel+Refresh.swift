import Foundation
import MailDomain
import Scenes

/// Refresh cadence and result painting (REQ-0045 split: keeps `MailboxViewModel.swift`
/// inside its size budget).
extension MailboxViewModel {
    // MARK: - Refresh

    /// Shows the local store immediately, then starts the scene's auto-refresh cadence.
    /// The loop itself lives in `SyncScene`; this only reflects each outcome.
    public func startAutoRefresh(every: Duration = .seconds(300)) {
        guard autoRefreshTask == nil else { return }
        loadCached()
        autoRefreshTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.syncScene.startAutoRefresh(every: every)
            for await outcome in stream {
                self.apply(outcome)
                if Task.isCancelled { break }
            }
            if !Task.isCancelled {
                self.autoRefreshTask = nil
            }
        }
    }

    public func stopAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        Task { await self.syncScene.stopAutoRefresh() }
    }

    /// Manual refresh (toolbar). The sync result is reflected in `sync`; the lists are
    /// re-read from the local store so a failure keeps whatever was on screen.
    public func refresh() async {
        sync.phase = .syncing
        let outcome = await syncScene.refresh()
        apply(outcome)
    }

    /// Refreshes the Sent Items collection only (REQ-0038). `apply` re-reads folders and
    /// the visible list; switching to Sent after a first folder sync is handled by the
    /// caller (`selectSent`).
    public func refreshSent() async {
        sync.phase = .syncing
        let outcome = await syncScene.refreshSent()
        apply(outcome)
        if let id = sentFolderID, selection.folderID != id {
            select(folderID: id)
        }
    }

    /// Paints cached folders and messages without touching the network.
    public func loadCached() {
        try? reloadFolders()
        try? reloadCurrentList(autoSelect: true)
        refreshDwell()
    }

    private func apply(_ outcome: RefreshOutcome) {
        do {
            try reloadFolders()
            try reloadCurrentList(autoSelect: true)
        } catch {
            sync.phase = .failed(ErrorText.text(for: error))
            return
        }
        if outcome.report != nil {
            sync.lastSyncedAt = outcome.at
            sync.phase = .idle
            // The status bar shows one problem at a time; a healthy sync retires the old one.
            deletion.clearErrorText()
            markReadErrorText = nil
            credentialFailureText = nil
            credentialSubmissionError = nil
        } else if let error = outcome.error {
            sync.phase = .failed(ErrorText.text(for: error))
            if error == .authFailed {
                credentialFailureText = ErrorText.text(for: .authFailed)
                presentCredentialPromptIfNeeded()
            }
        } else {
            sync.phase = .idle
        }
        refreshDwell()
    }

}
