import Foundation
import GRDB
import MailDomain

/// The `folders` rows of the local mail database (`CMP-ACCOUNT-STORE`, W-REFACTOR-02).
///
/// Same split rule as `AccountStore`: share `MailStore`'s `DatabaseQueue`, register no
/// migration, and own the folder transaction end to end. The folder sync key is written
/// through `MailStore.upsertSyncKey` in the same transaction, so a snapshot and its
/// cursor still commit atomically (the reason the split was blocked until now).
public final class FolderStore: Sendable {
    let dbQueue: DatabaseQueue

    public init(queue: DatabaseQueue) {
        self.dbQueue = queue
    }

    /// Mail-visible folders in mailbox order: system folders first, then user folders by
    /// name.
    public func folders(account id: AccountID) throws -> [StoredFolder] {
        try dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT server_id, parent_id, display_name, type
                    FROM folders
                    WHERE account_id = ? AND deleted_at IS NULL
                    ORDER BY CASE type WHEN 2 THEN 0 WHEN 3 THEN 1 WHEN 4 THEN 2 WHEN 5 THEN 3 ELSE 9 END,
                             display_name
                    """,
                arguments: [id.raw]
            ).map { row in
                StoredFolder(
                    serverID: row["server_id"],
                    parentID: row["parent_id"],
                    displayName: row["display_name"],
                    type: row["type"]
                )
            }
        }
    }

    /// Applies a folder snapshot in one transaction: upserts, soft-deletes the removed
    /// server ids, and advances the folder sync key. A throw rolls the whole batch back.
    ///
    /// The account check and the cursor write happen here as well: splitting the folder
    /// rows out must not split the `applyFolderSnapshot` invariant (folder rows + key in
    /// one transaction, unknown account rejected).
    public func applyFolderSnapshot(
        account id: AccountID,
        folders incoming: [MailFolder],
        removedServerIDs: [String] = [],
        syncKey: String
    ) throws {
        for folder in incoming where folder.serverID.isEmpty {
            throw MailStoreError.invalidFolder(reason: "empty serverID")
        }
        try dbQueue.write { db in
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM accounts WHERE id = ?)",
                arguments: [id.raw]
            ) == true else {
                throw MailStoreError.accountNotFound(id)
            }
            let now = Date().timeIntervalSince1970
            try applySnapshot(
                db,
                account: id,
                folders: incoming,
                removedServerIDs: removedServerIDs,
                now: now
            )
            try MailStore.upsertSyncKey(db, account: id, collection: "folders", key: syncKey, now: now)
        }
    }

    // MARK: - Private

    private func applySnapshot(
        _ db: Database,
        account id: AccountID,
        folders incoming: [MailFolder],
        removedServerIDs: [String],
        now: TimeInterval
    ) throws {
        for folder in incoming {
            try db.execute(
                sql: """
                    INSERT INTO folders (account_id, server_id, parent_id, display_name, type, deleted_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, NULL, ?)
                    ON CONFLICT(account_id, server_id) DO UPDATE SET
                        parent_id = excluded.parent_id,
                        display_name = excluded.display_name,
                        type = excluded.type,
                        deleted_at = NULL,
                        updated_at = excluded.updated_at
                    """,
                arguments: [id.raw, folder.serverID, folder.parentID, folder.displayName, folder.type, now]
            )
        }

        for serverID in removedServerIDs {
            try db.execute(
                sql: """
                    UPDATE folders SET deleted_at = ?, updated_at = ?
                    WHERE account_id = ? AND server_id = ? AND deleted_at IS NULL
                    """,
                arguments: [now, now, id.raw, serverID]
            )
        }
    }
}
