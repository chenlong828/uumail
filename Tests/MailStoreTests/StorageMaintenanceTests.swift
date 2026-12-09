import Foundation
import GRDB
import MailDomain
import Testing
import SyncContract

@testable import MailStore

/// `SCN-0034` (REQ-0047): a re-sync must not orphan search rows, and opening the
/// database must reclaim what earlier versions left behind.
@Suite("Local store hygiene (REQ-0047 / SCN-0034)")
struct StorageMaintenanceTests {
    private let account = NewAccount(displayName: "工作", address: "jdoe@corp.test", host: "mail.corp.test")

    private func message(
        _ serverID: String,
        subject: String,
        preview: String? = nil,
        withAttachment: Bool = false
    ) -> MailMessage {
        MailMessage(
            serverID: serverID,
            subject: subject,
            sender: "sender@corp.test",
            recipients: "jdoe@corp.test",
            receivedRaw: "2026-12-09T02:00:00.000Z",
            bodyPreview: preview,
            attachments: withAttachment
                ? [MailAttachment(displayName: "report.pdf", fileReference: "ref-\(serverID)", size: 128)]
                : []
        )
    }

    private func seed(_ store: MailStore, folders: [MailFolder] = []) throws -> AccountID {
        let id = try store.accountStore.createAccount(account)
        try store.folderStore.applyFolderSnapshot(
            account: id,
            folders: folders.isEmpty
                ? [
                    MailFolder(serverID: "13", parentID: "0", displayName: "收件箱", type: 2),
                    MailFolder(serverID: "18", parentID: "0", displayName: "已发送邮件", type: 5),
                ]
                : folders,
            syncKey: "1"
        )
        return id
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("uumail-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func pageCount(_ store: MailStore) throws -> Int {
        try store.dbQueue.read { db in try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0 }
    }

    private func indexDocuments(_ store: MailStore) throws -> Int {
        try store.dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM messages_fts_docsize") ?? 0 }
    }

    // MARK: - T-SCN-0034-01

    @Test("a reset re-indexes nothing: the folder's search rows go with its messages")
    func resetDropsSearchRowsOfTheFolderOnly() throws {
        let store = try MailStore.inMemory()
        let id = try seed(store)
        try store.applySyncBatch(
            account: id, folder: "13",
            added: [
                message("a", subject: "季度评审通知", withAttachment: true),
                message("b", subject: "季度评审材料"),
            ],
            changed: [], removedServerIDs: [], syncKey: "2"
        )
        try store.applySyncBatch(
            account: id, folder: "18",
            added: [message("c", subject: "季度评审回执")],
            changed: [], removedServerIDs: [], syncKey: "2"
        )
        #expect(try store.searchLocal(account: id, query: "季度评审").count == 3)
        #expect(try indexDocuments(store) == 3)

        try store.resetCollection(account: id, folder: "13")

        // The reset folder leaves no trace in the index; the other folder's row survives.
        #expect(try store.searchLocal(account: id, query: "季度评审").map(\.serverID) == ["c"])
        #expect(try store.searchLocal(account: id, query: "评审通知").isEmpty)
        #expect(try indexDocuments(store) == 1)
        #expect(try store.messages(account: id, folder: "13").isEmpty)
        // Attachment cache rows stay so the re-sync can re-link the cached file.
        #expect(try store.attachments(account: id, folder: "13", messageID: "a").count == 1)
    }

    // MARK: - T-SCN-0034-02

    @Test("opening a legacy database drops orphan rows and keeps live mail searchable")
    func legacyOrphansAreDroppedOnOpen() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("mail.sqlite").path

        var first: MailStore? = try MailStore(path: path)
        let store = try #require(first)
        let id = try seed(store)
        try store.applySyncBatch(
            account: id, folder: "13",
            added: [
                message("keep", subject: "季度评审保留", withAttachment: true),
                message("orphan", subject: "季度评审孤儿", withAttachment: true),
            ],
            changed: [], removedServerIDs: [], syncKey: "2"
        )
        try store.applyBody(account: id, folder: "13", serverID: "orphan", html: "<p>孤儿正文</p>")
        // Reproduce the pre-REQ-0047 reset: the message row goes, the index/attachment
        // rows stay behind.
        try store.dbQueue.write { db in
            try db.execute(sql: "DELETE FROM messages WHERE server_id = 'orphan'")
        }
        // Search already joins `messages`, so the orphan is invisible to the user — it
        // only occupies the index until the next open cleans it.
        #expect(try store.searchLocal(account: id, query: "季度评审").map(\.serverID) == ["keep"])
        #expect(try indexDocuments(store) == 2)
        first = nil

        let reopened = try MailStore(path: path)
        #expect(try reopened.searchLocal(account: id, query: "季度评审").map(\.serverID) == ["keep"])
        #expect(try indexDocuments(reopened) == 1)
        #expect(try reopened.attachments(account: id, folder: "13", messageID: "orphan").isEmpty)
        #expect(try reopened.attachments(account: id, folder: "13", messageID: "keep").count == 1)
        #expect(try reopened.body(account: id, folder: "13", serverID: "orphan") == nil)
        #expect(try reopened.body(account: id, folder: "13", serverID: "keep") == nil)
    }

    // MARK: - T-SCN-0034-03

    @Test("maintenance returns freed pages to the file")
    func maintenanceCompactsTheFile() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("mail.sqlite").path
        let store = try MailStore(path: path)
        let id = try seed(store)

        let body = String(repeating: "季度评审材料正文", count: 2_000)
        let messages = (0..<40).map { index in
            message("m\(index)", subject: "季度评审第\(index)封", preview: body)
        }
        try store.applySyncBatch(
            account: id, folder: "13", added: messages,
            changed: [], removedServerIDs: [], syncKey: "2"
        )
        // The same residue a pre-fix re-sync left: messages gone, index rows kept.
        try store.dbQueue.write { db in
            try db.execute(sql: "DELETE FROM messages")
        }
        let fragmented = try pageCount(store)
        #expect(try indexDocuments(store) == 40)

        try store.runStorageMaintenance(vacuumThresholdBytes: 0)

        #expect(try indexDocuments(store) == 0)
        #expect(try pageCount(store) < fragmented)
        #expect(try store.freePageBytes() < MailStore.defaultVacuumThresholdBytes)
        let integrity = try store.dbQueue.read { db in try String.fetchOne(db, sql: "PRAGMA integrity_check") }
        #expect(integrity == "ok")
    }

    // MARK: - T-SCN-0034-04 (negative)

    @Test("a healthy library is not vacuumed and keeps its live rows")
    func healthyLibraryIsLeftAlone() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("mail.sqlite").path
        let store = try MailStore(path: path)
        let id = try seed(store)
        try store.applySyncBatch(
            account: id, folder: "13",
            added: [
                message("a", subject: "季度评审通知", withAttachment: true),
                message("b", subject: "季度评审材料", withAttachment: true),
            ],
            changed: [], removedServerIDs: [], syncKey: "2"
        )
        try store.applyBody(account: id, folder: "13", serverID: "b", html: "<p>完整正文</p>")
        let pagesBefore = try pageCount(store)

        // Default threshold: a library without garbage must not pay a VACUUM.
        try store.runStorageMaintenance()

        #expect(try pageCount(store) == pagesBefore)
        #expect(try store.freePageBytes() < MailStore.defaultVacuumThresholdBytes)
        #expect(try store.searchLocal(account: id, query: "季度评审").count == 2)
        #expect(try store.attachments(account: id, folder: "13", messageID: "a").count == 1)
        #expect(try store.body(account: id, folder: "13", serverID: "b")?.text == "<p>完整正文</p>")
    }
}
