import Foundation
import GRDB
import MailDomain
import SyncContract

/// The single writer for the local mail database (see `doc/design/components/CMP-STORE/spec.md`).
/// Owns messages, bodies, attachments, the search index and the sync cursors; account,
/// folder and outbox rows live behind their own store components on the same queue.
public final class MailStore: @unchecked Sendable {
    let dbQueue: DatabaseQueue

    /// The `outbox` table's row store (CMP-OUTBOX-STORE). It shares this store's
    /// `DatabaseQueue`; the table itself is created by `MailStoreMigrations`.
    public let outbox: OutboxStore

    /// Account/device-profile and folder rows (CMP-ACCOUNT-STORE); same queue.
    public let accountStore: AccountStore
    public let folderStore: FolderStore

    public init(path: String) throws {
        var configuration = Configuration()
        // WAL is persistent in the file and keeps readers from blocking on the writer at
        // the SQLite level. In-memory databases keep the default journal.
        if path != ":memory:" {
            configuration.journalMode = .wal
        }
        dbQueue = try DatabaseQueue(path: path, configuration: configuration)
        outbox = OutboxStore(queue: dbQueue)
        accountStore = AccountStore(queue: dbQueue)
        folderStore = FolderStore(queue: dbQueue)
        try migrate()
        // Best effort (REQ-0047): a failed compaction must not stop a working library
        // from opening; the next launch retries because nothing is marked done.
        try? runStorageMaintenance()
    }

    public static func inMemory() throws -> MailStore {
        let store = try MailStore(path: ":memory:")
        return store
    }

    private func migrate() throws {
        var migrator = DatabaseMigrator()
        MailStoreMigrations.register(on: &migrator)
        try migrator.migrate(dbQueue)
    }

    // MARK: - Messages

    /// Applies one Sync response: message upserts, preview storage, soft deletes and the
    /// new SyncKey all commit together. A throw leaves the old key in place.
    public func applySyncBatch(
        account id: AccountID,
        folder folderID: String,
        added: [MailMessage],
        changed: [MailMessage],
        removedServerIDs: [String],
        syncKey: String,
        meetings: [MeetingDeltaEntry] = []
    ) throws {
        let delta = MessageDelta(
            added: added,
            changed: changed,
            removedServerIDs: removedServerIDs,
            syncKey: syncKey,
            moreAvailable: false,
            meetings: meetings
        )
        try validateMessageIDs(delta)
        try dbQueue.write { db in
            try applyDelta(db, account: id, folder: folderID, delta: delta)
        }
    }

    // MARK: - Local write path

    /// Local half of the two-phase read marker. Only the target row changes; no key,
    /// body, attachment or FTS row is touched. Returns whether this was a real 0→1.
    @discardableResult
    public func markRead(account id: AccountID, folder folderID: String, serverID: String) throws -> Bool {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    UPDATE messages SET is_read = 1, updated_at = ?
                    WHERE account_id = ? AND folder_id = ? AND server_id = ?
                      AND is_read = 0 AND deleted_at IS NULL
                    """,
                arguments: [Date().timeIntervalSince1970, id.raw, folderID, serverID]
            )
            return db.changesCount == 1
        }
    }

    /// Server-confirmed read marker: response delta + local `is_read=1` + new key commit
    /// together. The target's partial echo is skipped; the local effect is authoritative.
    public func commitMarkRead(account id: AccountID, folder folderID: String, serverID: String, delta: MessageDelta) throws {
        try commit(account: id, folder: folderID, serverID: serverID, delta: delta, effect: .markRead)
    }

    /// Server-confirmed delete: response delta + local soft delete + new key commit together.
    public func commitDelete(account id: AccountID, folder folderID: String, serverID: String, delta: MessageDelta) throws {
        try commit(account: id, folder: folderID, serverID: serverID, delta: delta, effect: .delete)
    }

    private enum CommitEffect { case none, markRead, delete }

    private func validateMessageIDs(_ delta: MessageDelta) throws {
        if (delta.added + delta.changed).contains(where: { $0.serverID.isEmpty }) {
            throw MailStoreError.invalidFolder(reason: "empty message serverID")
        }
    }

    private func commit(
        account id: AccountID, folder folderID: String, serverID: String,
        delta: MessageDelta, effect: CommitEffect
    ) throws {
        try validateMessageIDs(delta)
        try dbQueue.write { db in
            try applyDelta(
                db, account: id, folder: folderID, delta: delta,
                protectedServerID: serverID, effect: effect
            )
        }
    }

    /// Shared batch core for normal sync and server-confirmed writes. `protectedServerID`
    /// skips the write target's partial echo so nil fields cannot wipe its envelope.
    private func applyDelta(
        _ db: Database, account id: AccountID, folder folderID: String, delta: MessageDelta,
        protectedServerID: String? = nil, effect: CommitEffect = .none
    ) throws {
        guard try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM folders WHERE account_id = ? AND server_id = ? AND deleted_at IS NULL)",
            arguments: [id.raw, folderID]
        ) == true else {
            throw MailStoreError.folderNotFound(account: id, folder: folderID)
        }
        let now = Date().timeIntervalSince1970
        for message in (delta.added + delta.changed).filter({ $0.serverID != protectedServerID }) {
            try db.execute(
                sql: """
                    INSERT INTO messages
                        (account_id, folder_id, server_id, subject, sender, recipients, cc,
                         received_raw, is_read, importance, preview, deleted_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?)
                    ON CONFLICT(account_id, folder_id, server_id) DO UPDATE SET
                        subject = COALESCE(excluded.subject, messages.subject),
                        sender = COALESCE(excluded.sender, messages.sender),
                        recipients = COALESCE(excluded.recipients, messages.recipients),
                        cc = COALESCE(excluded.cc, messages.cc),
                        received_raw = COALESCE(excluded.received_raw, messages.received_raw),
                        is_read = excluded.is_read,
                        importance = excluded.importance,
                        preview = COALESCE(excluded.preview, messages.preview),
                        deleted_at = NULL,
                        updated_at = excluded.updated_at
                    """,
                arguments: [
                    id.raw, folderID, message.serverID, message.subject, message.sender,
                    message.recipients, message.cc, message.receivedRaw, message.isRead ? 1 : 0,
                    message.importance, message.bodyPreview, now,
                ]
            )
            for attachment in message.attachments {
                try db.execute(
                    sql: """
                        INSERT INTO attachments
                            (account_id, folder_id, message_id, file_reference, display_name, size, content_id, cache_path, downloaded_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, NULL, NULL)
                        ON CONFLICT(account_id, folder_id, message_id, file_reference) DO UPDATE SET
                            display_name = excluded.display_name,
                            size = excluded.size,
                            content_id = COALESCE(excluded.content_id, attachments.content_id)
                        """,
                    arguments: [
                        id.raw, folderID, message.serverID, attachment.fileReference,
                        attachment.displayName, attachment.size, attachment.contentID,
                    ]
                )
            }
            try Self.reindexMessage(db, account: id, folder: folderID, serverID: message.serverID)
        }

        for entry in delta.meetings {
            try upsertMeeting(
                db, account: id, folder: folderID,
                serverID: entry.serverID, subject: entry.subject, invite: entry.invite, now: now
            )
        }

        for serverID in delta.removedServerIDs {
            try db.execute(
                sql: """
                    UPDATE messages SET deleted_at = ?, updated_at = ?
                    WHERE account_id = ? AND folder_id = ? AND server_id = ? AND deleted_at IS NULL
                    """,
                arguments: [now, now, id.raw, folderID, serverID]
            )
        }
        try deleteMeetings(db, account: id, folder: folderID, serverIDs: delta.removedServerIDs)

        switch effect {
        case .none:
            break
        case .markRead:
            try db.execute(
                sql: "UPDATE messages SET is_read = 1, updated_at = ? WHERE account_id = ? AND folder_id = ? AND server_id = ?",
                arguments: [now, id.raw, folderID, protectedServerID ?? ""]
            )
        case .delete:
            try db.execute(
                sql: """
                    UPDATE messages SET deleted_at = ?, updated_at = ?
                    WHERE account_id = ? AND folder_id = ? AND server_id = ? AND deleted_at IS NULL
                    """,
                arguments: [now, now, id.raw, folderID, protectedServerID ?? ""]
            )
        }

        try Self.upsertSyncKey(db, account: id, collection: folderID, key: delta.syncKey, now: now)
    }

    public func messages(account id: AccountID, folder folderID: String, limit: Int = 50) throws -> [StoredMessage] {
        try dbQueue.read { db in
            var page = try Row.fetchAll(
                db,
                sql: """
                    SELECT m.server_id, m.folder_id, m.subject, m.sender, m.recipients, m.cc,
                           m.received_raw, m.is_read, m.preview
                    FROM messages m
                    WHERE m.account_id = ? AND m.folder_id = ? AND m.deleted_at IS NULL
                    ORDER BY m.received_raw DESC, m.server_id DESC
                    LIMIT ?
                    """,
                arguments: [id.raw, folderID, limit]
            ).map { row in
                StoredMessage(
                    serverID: row["server_id"],
                    subject: row["subject"],
                    sender: row["sender"],
                    recipients: row["recipients"],
                    receivedRaw: row["received_raw"],
                    isRead: (row["is_read"] as Int) == 1,
                    bodyPreview: row["preview"],
                    folderID: row["folder_id"],
                    cc: row["cc"]
                )
            }
            return page
        }
    }

    /// Stores a fetched body. The body table is separate from the envelope so list
    /// queries never touch it.
    public func applyBody(
        account id: AccountID,
        folder folderID: String,
        serverID: String,
        html: String
    ) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO message_bodies (account_id, folder_id, server_id, text, fetched_at, is_html)
                    VALUES (?, ?, ?, ?, ?, 1)
                    ON CONFLICT(account_id, folder_id, server_id) DO UPDATE SET
                        text = excluded.text,
                        fetched_at = excluded.fetched_at,
                        is_html = 1
                    """,
                arguments: [id.raw, folderID, serverID, html, Date().timeIntervalSince1970]
            )
            try Self.reindexMessage(db, account: id, folder: folderID, serverID: serverID)
        }
    }

    public func body(account id: AccountID, folder folderID: String, serverID: String) throws -> (text: String, isHTML: Bool)? {
        try dbQueue.read { db in
            try Row.fetchOne(
                db,
                sql: "SELECT text, is_html FROM message_bodies WHERE account_id = ? AND folder_id = ? AND server_id = ?",
                arguments: [id.raw, folderID, serverID]
            ).flatMap { row in
                guard let text: String = row["text"] else { return nil }
                return (text, (row["is_html"] as Int) == 1)
            }
        }
    }

    public func attachments(account id: AccountID, folder folderID: String, messageID: String) throws -> [StoredAttachment] {
        try dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT message_id, display_name, file_reference, size, cache_path, content_id
                    FROM attachments WHERE account_id = ? AND folder_id = ? AND message_id = ?
                    ORDER BY display_name
                    """,
                arguments: [id.raw, folderID, messageID]
            ).map { row in
                StoredAttachment(
                    messageID: row["message_id"],
                    displayName: row["display_name"],
                    fileReference: row["file_reference"],
                    size: row["size"],
                    cachePath: row["cache_path"],
                    contentID: row["content_id"]
                )
            }
        }
    }

    public func markAttachmentCached(account id: AccountID, folder folderID: String, messageID: String, fileReference: String, cachePath: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    UPDATE attachments SET cache_path = ?, downloaded_at = ?
                    WHERE account_id = ? AND folder_id = ? AND message_id = ? AND file_reference = ?
                    """,
                arguments: [cachePath, Date().timeIntervalSince1970, id.raw, folderID, messageID, fileReference]
            )
        }
    }

    /// Drops one collection's local mirror (messages, previews, search rows and cursor) so
    /// a full re-sync can rebuild it. Used when the server answers Sync status 3/4.
    ///
    /// Search index rows go too: `messages_fts` is keyed by `messages.rowid`, so leaving
    /// them orphans one index copy per re-sync (REQ-0047). Attachment rows stay so a
    /// cached file keeps its `cache_path` when the re-sync re-adds the message.
    public func resetCollection(account id: AccountID, folder: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "DELETE FROM message_bodies WHERE account_id = ? AND folder_id = ?",
                arguments: [id.raw, folder]
            )
            try db.execute(
                sql: """
                    DELETE FROM messages_fts WHERE rowid IN (
                        SELECT rowid FROM messages WHERE account_id = ? AND folder_id = ?
                    )
                    """,
                arguments: [id.raw, folder]
            )
            try db.execute(
                sql: "DELETE FROM messages WHERE account_id = ? AND folder_id = ?",
                arguments: [id.raw, folder]
            )
            try db.execute(
                sql: "DELETE FROM sync_state WHERE account_id = ? AND collection = ?",
                arguments: [id.raw, folder]
            )
        }
    }

    public func searchLocal(account id: AccountID, query: String, limit: Int = 50) throws -> [StoredMessage] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        // FTS5 trigram needs at least three characters; short CJK queries fall back to LIKE.
        if trimmed.count < 3 {
            return try dbQueue.read { db in
                let page = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT m.server_id, m.folder_id, m.subject, m.sender, m.recipients, m.cc,
                               m.received_raw, m.is_read,
                               COALESCE(NULLIF(b.text, ''), m.preview) AS preview
                        FROM messages m
                        LEFT JOIN message_bodies b
                            ON b.account_id = m.account_id AND b.folder_id = m.folder_id AND b.server_id = m.server_id
                        WHERE m.account_id = ? AND m.deleted_at IS NULL
                          AND (m.subject LIKE ? OR m.sender LIKE ? OR b.text LIKE ? OR m.preview LIKE ?)
                        ORDER BY m.received_raw DESC
                        LIMIT ?
                        """,
                    arguments: [id.raw, "%\(trimmed)%", "%\(trimmed)%", "%\(trimmed)%", "%\(trimmed)%", limit]
                ).map { row in
                    StoredMessage(
                        serverID: row["server_id"], subject: row["subject"], sender: row["sender"],
                        recipients: row["recipients"], receivedRaw: row["received_raw"],
                        isRead: (row["is_read"] as Int) == 1,
                        bodyPreview: row["preview"], folderID: row["folder_id"], cc: row["cc"]
                    )
                }
                return page
            }
        }
        return try dbQueue.read { db in
            let page = try Row.fetchAll(
                db,
                sql: """
                    SELECT m.server_id, m.folder_id, m.subject, m.sender, m.recipients, m.cc,
                           m.received_raw, m.is_read,
                           COALESCE(NULLIF(b.text, ''), m.preview) AS preview
                    FROM messages_fts f
                    JOIN messages m ON m.rowid = f.rowid
                    LEFT JOIN message_bodies b
                        ON b.account_id = m.account_id AND b.folder_id = m.folder_id AND b.server_id = m.server_id
                    WHERE messages_fts MATCH ? AND m.account_id = ? AND m.deleted_at IS NULL
                    ORDER BY m.received_raw DESC
                    LIMIT ?
                    """,
                arguments: [trimmed, id.raw, limit]
            ).map { row in
                StoredMessage(
                    serverID: row["server_id"], subject: row["subject"], sender: row["sender"],
                    recipients: row["recipients"], receivedRaw: row["received_raw"],
                    isRead: (row["is_read"] as Int) == 1,
                    bodyPreview: row["preview"], folderID: row["folder_id"], cc: row["cc"]
                )
            }
            return page
        }
    }

    private static func reindexMessage(_ db: Database, account id: AccountID, folder: String, serverID: String) throws {
        guard let rowid = try Int64.fetchOne(
            db,
            sql: "SELECT rowid FROM messages WHERE account_id = ? AND folder_id = ? AND server_id = ?",
            arguments: [id.raw, folder, serverID]
        ) else { return }
        let subject = try String.fetchOne(db, sql: "SELECT subject FROM messages WHERE rowid = ?", arguments: [rowid])
        let sender = try String.fetchOne(db, sql: "SELECT sender FROM messages WHERE rowid = ?", arguments: [rowid])
        let body = try String.fetchOne(
            db,
            sql: """
                SELECT COALESCE(NULLIF(b.text, ''), m.preview)
                FROM messages m
                LEFT JOIN message_bodies b
                    ON b.account_id = m.account_id AND b.folder_id = m.folder_id AND b.server_id = m.server_id
                WHERE m.rowid = ?
                """,
            arguments: [rowid]
        )
        try db.execute(sql: "DELETE FROM messages_fts WHERE rowid = ?", arguments: [rowid])
        try db.execute(
            sql: "INSERT INTO messages_fts(rowid, subject, sender, body) VALUES (?, ?, ?, ?)",
            arguments: [rowid, subject ?? "", sender ?? "", body ?? ""]
        )
    }

    // MARK: - Sync state

    /// Cursor write for a batch or folder snapshot: the key advances and `last_error`
    /// clears inside the caller's transaction.
    static func upsertSyncKey(
        _ db: Database, account id: AccountID, collection: String, key: String, now: TimeInterval
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO sync_state (account_id, collection, sync_key, last_sync_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(account_id, collection) DO UPDATE SET
                    sync_key = excluded.sync_key,
                    last_sync_at = excluded.last_sync_at,
                    last_error = NULL
                """,
            arguments: [id.raw, collection, key, now]
        )
    }

    /// Writes the collection key without touching messages (draft sync uses its own
    /// collection and never stores those items in `messages`).
    public func setSyncKey(account id: AccountID, collection: String, key: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO sync_state (account_id, collection, sync_key)
                    VALUES (?, ?, ?)
                    ON CONFLICT(account_id, collection) DO UPDATE SET sync_key = excluded.sync_key
                    """,
                arguments: [id.raw, collection, key]
            )
        }
    }

    public func syncKey(account id: AccountID, collection: String) throws -> String? {
        try dbQueue.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT sync_key FROM sync_state WHERE account_id = ? AND collection = ?",
                arguments: [id.raw, collection]
            )
        }
    }
}
