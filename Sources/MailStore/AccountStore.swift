import Foundation
import GRDB
import MailDomain

/// The `accounts` and `device_profiles` rows of the local mail database
/// (`CMP-ACCOUNT-STORE`, W-REFACTOR-02).
///
/// It shares `MailStore`'s `DatabaseQueue` and registers no migration: the schema is
/// created by `MailStoreMigrations`, and `MailStore` keeps the same public methods as a
/// thin facade so call sites and the `SyncStore` contract do not change. Splitting these
/// rows out keeps `CMP-STORE` inside its line budget without a second database or a
/// cross-component transaction.
public final class AccountStore: Sendable {
    let dbQueue: DatabaseQueue

    public init(queue: DatabaseQueue) {
        self.dbQueue = queue
    }

    // MARK: - Accounts

    @discardableResult
    public func createAccount(_ draft: NewAccount) throws -> AccountID {
        let id = AccountID(UUID().uuidString)
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO accounts (id, display_name, address, host, state, created_at)
                    VALUES (?, ?, ?, ?, 'draft', ?)
                    """,
                arguments: [id.raw, draft.displayName, draft.address, draft.host, Date().timeIntervalSince1970]
            )
        }
        return id
    }

    public func accounts() throws -> [AccountID] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM accounts ORDER BY created_at")
                .map(AccountID.init)
        }
    }

    /// The stored account as sending needs it: the address is the From header and the
    /// host is the Message-ID domain (never hardcoded by `Outbox`).
    public func account(_ id: AccountID) throws -> (displayName: String, address: String, host: String)? {
        try dbQueue.read { db in
            try Row.fetchOne(
                db,
                sql: "SELECT display_name, address, host FROM accounts WHERE id = ?",
                arguments: [id.raw]
            ).map { ($0["display_name"], $0["address"], $0["host"]) }
        }
    }

    /// Changes the From address of an existing account (REQ-0039). Setup and app startup
    /// call this when the stored `account@host` derivation is replaced by an explicit
    /// mailbox address; it is a data migration, not a schema change.
    public func updateAccountAddress(_ id: AccountID, address: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE accounts SET address = ? WHERE id = ?",
                arguments: [address, id.raw]
            )
            guard db.changesCount == 1 else {
                throw MailStoreError.accountNotFound(id)
            }
        }
    }

    /// Marks a provisioned account usable. Account setup calls this after folders land.
    public func markAccountReady(_ id: AccountID) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE accounts SET state = 'ready' WHERE id = ?",
                arguments: [id.raw]
            )
            guard db.changesCount == 1 else {
                throw MailStoreError.accountNotFound(id)
            }
        }
    }

    /// Failed-setup rollback: drops an account that never received mail. Refuses to
    /// cascade over messages, so a half-configured account cannot delete history.
    ///
    /// This is the one account operation that touches rows outside `accounts`/
    /// `device_profiles`: it reads `messages` to refuse the discard and clears the
    /// account's `sync_state` cursors, which have no owner once the account is gone.
    /// `folders` and `device_profiles` follow through the foreign-key cascade.
    public func discardAccount(_ id: AccountID) throws {
        try dbQueue.write { db in
            guard try exists(db, id) else {
                throw MailStoreError.accountNotFound(id)
            }
            let messageCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM messages WHERE account_id = ?",
                arguments: [id.raw]
            ) ?? 0
            guard messageCount == 0 else {
                throw MailStoreError.accountNotEmpty(id)
            }
            try db.execute(sql: "DELETE FROM sync_state WHERE account_id = ?", arguments: [id.raw])
            try delete(db, id)
        }
    }

    // MARK: - Caller-owned transaction helpers

    /// Account existence inside a transaction owned by `MailStore` (folder snapshots and
    /// account discard need the check and the rows to commit together).
    func exists(_ db: Database, _ id: AccountID) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM accounts WHERE id = ?)",
            arguments: [id.raw]
        ) == true
    }

    /// Drops the account row; `device_profiles` follows through the foreign key cascade.
    /// Callers delete `folders`/`sync_state` in the same transaction first.
    func delete(_ db: Database, _ id: AccountID) throws {
        try db.execute(sql: "DELETE FROM accounts WHERE id = ?", arguments: [id.raw])
    }
}
