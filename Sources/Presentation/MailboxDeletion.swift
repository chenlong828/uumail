import Foundation
import Observation
import Scenes

/// Temporary hide set + single-flight + error text for keyboard deletion. The scene owns
/// the server calls; this only reflects them and restores rows on failure.
@MainActor
@Observable
final class MailboxDeletion {
    enum Outcome: Equatable {
        case deleted
        case failed(MessageRef)
        case ignored
    }

    private(set) var hidden: Set<MessageRef> = []
    private(set) var isDeleting = false
    private(set) var errorText: String?

    private let read: ReadScene

    init(read: ReadScene) {
        self.read = read
    }

    /// Immediately hides one row. Returns false when another delete is already in flight.
    func begin(_ ref: MessageRef) -> Bool {
        begin([ref])
    }

    /// Immediately hides the whole batch. Returns false when a delete is already in flight.
    func begin(_ refs: [MessageRef]) -> Bool {
        guard !isDeleting, !refs.isEmpty else { return false }
        hidden.formUnion(refs)
        isDeleting = true
        errorText = nil
        return true
    }

    /// Submits deletes one at a time in `refs` order and stops at the first failure. The
    /// successful refs stay hidden until the view model reloads and clears them; the failed
    /// ref and everything after it reappear on screen.
    func commit(_ refs: [MessageRef]) async -> Outcome {
        var pending = refs
        while let ref = pending.first {
            do {
                try await read.deleteMessage(ref)
                pending.removeFirst()
            } catch {
                errorText = ErrorText.text(for: error)
                isDeleting = false
                hidden.subtract(pending)
                return .failed(ref)
            }
        }
        isDeleting = false
        return .deleted
    }

    func clearHidden(_ ref: MessageRef) {
        hidden.remove(ref)
    }

    func clearHidden(_ refs: [MessageRef]) {
        hidden.subtract(refs)
    }

    /// A successful sync proves the account is reachable, so an old warning must not stay
    /// on the status bar until the next delete attempt.
    func clearErrorText() {
        errorText = nil
    }
}
