import Foundation
import MailDomain
import HTMLSupport
import MailStore
import Outbox

/// Compose: reply/forward seeds, draft saving and send intents. Sending only enqueues; the
/// `Outbox` owns delivery (spec §4.10).
public struct ComposeScene: Sendable {
    private let store: MailStore
    private let outbox: Outbox

    public init(store: MailStore, outbox: Outbox) {
        self.store = store
        self.outbox = outbox
    }

    // MARK: - Recipient directory

    /// Bounds for the one-shot local read behind recipient autocomplete. Internal so
    /// tests can assert them; not part of the public contract.
    static let recipientDirectoryFolderLimit = 500
    static let recipientDirectoryTotalLimit = 5_000

    /// Reads the account's already-synced envelopes once and maps them into a
    /// `ContactDirectory`. Non-mail folders (Drafts/Deleted/Sent/Outbox) are skipped,
    /// Inbox-first store order is preserved, and any store failure degrades to an empty
    /// directory: autocomplete must never block composing or surface a storage error.
    public func recipientDirectory(account: AccountID) -> ContactDirectory {
        recipientDirectory(
            account: account,
            folderLimit: Self.recipientDirectoryFolderLimit,
            totalLimit: Self.recipientDirectoryTotalLimit
        )
    }

    /// Test seam for the same aggregation with small bounds. Behaviour is identical.
    func recipientDirectory(account: AccountID, folderLimit: Int, totalLimit: Int) -> ContactDirectory {
        do {
            let ownAddress = try store.accountStore.account(account)?.address
            let folders = try store.folderStore.folders(account: account)
            var envelopes: [ContactEnvelope] = []
            var total = 0

            for folder in folders {
                // 3 Drafts, 4 Deleted Items, 5 Sent Items, 6 Outbox.
                guard ![3, 4, 5, 6].contains(folder.type) else { continue }
                guard total < totalLimit else { break }
                let remaining = totalLimit - total
                let limit = min(folderLimit, remaining)
                guard limit > 0 else { break }
                let messages = try store.messages(
                    account: account,
                    folder: folder.serverID,
                    limit: limit
                )
                envelopes.append(contentsOf: messages.map {
                    ContactEnvelope(
                        sender: $0.sender,
                        recipients: $0.recipients,
                        cc: $0.cc,
                        receivedRaw: $0.receivedRaw
                    )
                })
                total += messages.count
            }

            return ContactDirectory(
                envelopes: envelopes,
                excluding: ownAddress.map { [$0] } ?? []
            )
        } catch {
            return ContactDirectory(envelopes: [], excluding: [])
        }
    }

    // MARK: - Seeds

    /// Reply seed: subject gets a `Re:` prefix (unless already present), the sender address
    /// becomes the recipient, and the original mail is appended at full width under a
    /// date/sender header. `quotedHeader` is formatted by Presentation; a missing one
    /// falls back to the neutral `原邮件` marker.
    public func replySeed(to message: Message, bodyHTML: String?, quotedHeader: String? = nil) -> Draft {
        let cleanSubject = Self.cleanSubject(message.subject)
        return Self.seed(
            to: Self.address(from: message.sender),
            cc: nil,
            subject: cleanSubject.lowercased().hasPrefix("re:") ? cleanSubject : "Re: \(cleanSubject)",
            header: quotedHeader ?? "原邮件",
            bodyHTML: bodyHTML
        )
    }

    /// Reply-all seed: the same subject and quote rules as `replySeed`, with the original
    /// sender and recipients merged into `to` and the original Cc kept in `cc`. Addresses
    /// are parsed and de-duplicated by `AddressList`, the current account is excluded, and
    /// Cc drops anything already in To. A missing or unreadable account only disables
    /// self-exclusion; it is not an error here.
    public func replyAllSeed(
        to message: Message,
        bodyHTML: String?,
        account: AccountID,
        quotedHeader: String? = nil
    ) -> Draft {
        let reply = replySeed(to: message, bodyHTML: bodyHTML, quotedHeader: quotedHeader)
        let ownAddress: String?
        do {
            ownAddress = try store.accountStore.account(account)?.address
        } catch {
            ownAddress = nil
        }

        let recipients = AddressList([message.sender, message.recipients]).removing(ownAddress)
        let cc = AddressList(message.cc).removing(ownAddress).subtracting(recipients)

        return Draft(
            to: recipients.text,
            cc: cc.isEmpty ? nil : cc.text,
            subject: reply.subject,
            body: reply.body,
            bodyHTML: reply.bodyHTML
        )
    }

    /// Forward seed: `Fwd:` subject prefix and the same full-width quoting layout.
    public func forwardSeed(
        from message: Message,
        bodyHTML: String?,
        quotedHeader: String? = nil
    ) -> Draft {
        let cleanSubject = Self.cleanSubject(message.subject)
        return Self.seed(
            to: "",
            cc: nil,
            subject: cleanSubject.lowercased().hasPrefix("fwd:") ? cleanSubject : "Fwd: \(cleanSubject)",
            header: quotedHeader ?? "---------- 转发邮件 ----------",
            bodyHTML: bodyHTML
        )
    }

    // MARK: - Drafts and sending

    /// Locally saved drafts, newest first (REQ-0043). Local only: the Drafts folder is
    /// not synced with the server.
    public func drafts(account: AccountID) throws -> [DraftRecord] {
        do {
            return try store.outbox.drafts(account: account)
        } catch {
            throw Self.classify(error)
        }
    }

    /// Stores a local draft row, or updates `draftID` in place when the editor was opened
    /// from the drafts list. A draft is not queued and is never delivered.
    public func saveDraft(
        _ draft: Draft,
        account: AccountID,
        draftID: OutboxID? = nil
    ) throws -> OutboxID {
        var stored = draft
        stored.isDraft = true
        do {
            if let draftID,
               try store.outbox.updateDraft(account: account, draftID: draftID.raw, draft: stored) {
                return draftID
            }
            return OutboxID(try store.outbox.saveDraft(account: account, draft: stored))
        } catch {
            throw Self.classify(error)
        }
    }

    /// Removes a local draft row; when it is bound to a server copy the delete is also
    /// queued as a tombstone and reaches the server on the next draft sync (REQ-0044).
    public func deleteDraft(_ id: OutboxID, account: AccountID) throws {
        do {
            _ = try store.outbox.deleteDraft(account: account, draftID: id.raw)
        } catch {
            throw Self.classify(error)
        }
    }

    /// Validates and enqueues. No network here: the row is committed and the id returned;
    /// delivery happens later in `Outbox`. When the editor came from the drafts list,
    /// `draftID` turns that same row into the queued one (one row, same `ClientId`), so a
    /// sent draft can never be both delivered and still listed.
    public func send(
        _ draft: Draft,
        account: AccountID,
        draftID: OutboxID? = nil
    ) async throws -> OutboxID {
        var normalized = draft
        normalized.to = draft.to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.to.isEmpty else {
            throw MailError.invalidInput(reason: "recipient is empty")
        }
        do {
            if let draftID,
               try store.outbox.sendDraft(
                   account: account, draftID: draftID.raw, draft: normalized
               ) {
                return draftID
            }
            return try await outbox.enqueue(normalized, account: account)
        } catch {
            throw Self.classify(error)
        }
    }

    public func pending(account: AccountID) async throws -> [OutboxItem] {
        do {
            return try await outbox.pending(account: account)
        } catch {
            throw Self.classify(error)
        }
    }

    public func retry(_ id: OutboxID, account: AccountID) async throws {
        do {
            try await outbox.retry(id, account: account)
        } catch {
            throw Self.classify(error)
        }
    }

    /// Puts back every message the gateway rejected for bad credentials (REQ-0045), so a
    /// successful re-authentication resends them once. Other permanent failures and
    /// retryable rows are left alone: their cause is not the password.
    @discardableResult
    public func retryCredentialFailures(account: AccountID) async -> Int {
        guard let items = try? await outbox.pending(account: account) else { return 0 }
        let authCode = String(describing: MailError.authFailed)
        var retried = 0
        for item in items
        where item.state == OutboundState.failedPermanent.rawValue && item.lastError == authCode {
            do {
                try await outbox.retry(OutboxID(item.id), account: account)
                retried += 1
            } catch {
                continue
            }
        }
        return retried
    }

    public func cancel(_ id: OutboxID, account: AccountID) async throws {
        do {
            try await outbox.cancel(id, account: account)
        } catch {
            throw Self.classify(error)
        }
    }

    // MARK: - Quoting rules (moved from ComposeModel, behaviour unchanged)

    private static func cleanSubject(_ subject: String?) -> String {
        guard let subject, !subject.isEmpty else { return "(无主题)" }
        return subject
    }

    /// `"张三" <z@corp.com>` / `z@corp.com` → `z@corp.com`.
    private static func address(from sender: String?) -> String {
        guard let sender, !sender.isEmpty else { return "" }
        if let open = sender.firstIndex(of: "<"), let close = sender.firstIndex(of: ">"), open < close {
            return String(sender[sender.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
        }
        return sender.trimmingCharacters(in: .whitespaces)
    }

    /// Builds the HTML document and its plain-text alternative from the same quoted
    /// content, so the two MIME parts never disagree about what was included.
    private static func seed(to: String, cc: String?, subject: String, header: String, bodyHTML: String?) -> Draft {
        let html = HTMLText.quotedEmail(header: header, originalHTML: bodyHTML)
        return Draft(
            to: to,
            cc: cc,
            subject: subject,
            body: HTMLText.plainText(from: html),
            bodyHTML: html
        )
    }

    private static func classify(_ error: Error) -> MailError {
        (error as? MailError) ?? .storage(reason: String(describing: error))
    }
}
