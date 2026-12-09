import Foundation
import GRDB

extension MailStore {
    /// Free pages SQLite keeps in the file for reuse; above this the file is compacted.
    /// 4 MB is an order of magnitude above what a routine re-sync releases (one folder's
    /// rows ≈ a few hundred KB), so a healthy library never pays a `VACUUM`.
    public static let defaultVacuumThresholdBytes: Int64 = 4_000_000

    /// Cold-path storage hygiene (REQ-0047 / SCN-0034), run when the database is opened:
    /// drop rows whose message no longer exists (search index, attachment metadata,
    /// fetched bodies), merge the search index so the released pages really become free,
    /// then hand those pages back to the disk. Idempotent; never touches a live row.
    public func runStorageMaintenance(
        vacuumThresholdBytes: Int64 = MailStore.defaultVacuumThresholdBytes
    ) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM messages_fts WHERE rowid NOT IN (SELECT rowid FROM messages)")
            try db.execute(sql: """
                DELETE FROM attachments
                WHERE NOT EXISTS (
                    SELECT 1 FROM messages m
                    WHERE m.account_id = attachments.account_id
                      AND m.folder_id = attachments.folder_id
                      AND m.server_id = attachments.message_id
                )
                """)
            try db.execute(sql: """
                DELETE FROM message_bodies
                WHERE NOT EXISTS (
                    SELECT 1 FROM messages m
                    WHERE m.account_id = message_bodies.account_id
                      AND m.folder_id = message_bodies.folder_id
                      AND m.server_id = message_bodies.server_id
                )
                """)
            // Merge search segments *before* compacting: a plain VACUUM over unmerged
            // segments grows the file instead of shrinking it (measured 2026-12-09).
            try db.execute(sql: "INSERT INTO messages_fts(messages_fts) VALUES('optimize')")
        }
        if try freePageBytes() > vacuumThresholdBytes {
            try dbQueue.vacuum()
        }
    }

    /// Bytes SQLite is holding for reuse after deletes — the part a `VACUUM` returns to
    /// the file system.
    func freePageBytes() throws -> Int64 {
        try dbQueue.read { db in
            try Int64.fetchOne(
                db,
                sql: "SELECT freelist_count * page_size FROM pragma_freelist_count, pragma_page_size"
            ) ?? 0
        }
    }
}
