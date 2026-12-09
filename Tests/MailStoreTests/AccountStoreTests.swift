import Foundation
import MailDomain
import Testing
import SyncContract

@testable import MailStore

/// The split-out account/folder store (`CMP-ACCOUNT-STORE`, W-REFACTOR-02). The
/// `MailStore` facade is covered by `MailStoreTests`; these cases exercise the new
/// component's own entry points.
@Suite("Account store (CMP-ACCOUNT-STORE)")
struct AccountStoreTests {
    private let draft = NewAccount(displayName: "工作", address: "jdoe@corp.test", host: "mail.corp.test")

    @Test("account rows round-trip through the store")
    func accountRoundTrip() throws {
        let store = try MailStore.inMemory()
        let id = try store.accountStore.createAccount(draft)
        #expect(try store.accountStore.accounts() == [id])

        let stored = try #require(try store.accountStore.account(id))
        #expect(stored.displayName == "工作")
        #expect(stored.address == "jdoe@corp.test")

        try store.accountStore.updateAccountAddress(id, address: "jdoe@mail.corp.test")
        #expect(try store.accountStore.account(id)?.address == "jdoe@mail.corp.test")

        try store.accountStore.markAccountReady(id)
        #expect(try store.accountStore.account(AccountID("missing")) == nil)
    }

    @Test("updating a missing account reports accountNotFound")
    func missingAccountIsReported() throws {
        let store = try MailStore.inMemory()
        #expect(throws: MailStoreError.accountNotFound(AccountID("missing"))) {
            try store.accountStore.updateAccountAddress(AccountID("missing"), address: "x@corp.test")
        }
    }

    @Test("discarding removes the account, its folders and its sync cursors")
    func discardRemovesEverything() throws {
        let store = try MailStore.inMemory()
        let id = try store.accountStore.createAccount(draft)
        try store.folderStore.applyFolderSnapshot(
            account: id,
            folders: [MailFolder(serverID: "8", parentID: "0", displayName: "Inbox", type: 2)],
            syncKey: "1"
        )
        try store.accountStore.discardAccount(id)
        #expect(try store.accountStore.accounts().isEmpty)
        #expect(try store.folderStore.folders(account: id).isEmpty)
        #expect(try store.syncKey(account: id, collection: "folders") == nil)
    }

    @Test("folder rows are read back through the folder store")
    func foldersAreReadBack() throws {
        let store = try MailStore.inMemory()
        let id = try store.accountStore.createAccount(draft)
        try store.folderStore.applyFolderSnapshot(
            account: id,
            folders: [
                MailFolder(serverID: "18", parentID: "0", displayName: "已发送邮件", type: 5),
                MailFolder(serverID: "13", parentID: "0", displayName: "收件箱", type: 2),
            ],
            syncKey: "1"
        )
        // System folders come first, then user folders by name.
        #expect(try store.folderStore.folders(account: id).map(\.serverID) == ["13", "18"])
        #expect(try store.folderStore.folders(account: AccountID("missing")).isEmpty)
    }
}
