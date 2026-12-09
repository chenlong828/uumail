import Foundation
import MailDomain
import Scenes
import SyncContract
import Testing

@testable import Presentation

/// Write double for batch deletion: records every call in order and can fail one server id.
actor MultiSelectWriteGateway: MailWriteGateway {
    struct Delete: Equatable {
        let folderID: String
        let serverID: String
    }

    private(set) var deletes: [Delete] = []
    private var failOn: String?
    private var nextKey = 3
    private var gate: WriteGate?

    init(failOn: String? = nil, gate: WriteGate? = nil) {
        self.failOn = failOn
        self.gate = gate
    }

    func setFailOn(_ serverID: String?) {
        failOn = serverID
    }

    func markRead(collectionID: String, serverID: String, syncKey: String) async throws -> MessageDelta {
        throw MailError.unsupported
    }

    func delete(collectionID: String, serverID: String, syncKey: String) async throws -> MessageDelta {
        deletes.append(Delete(folderID: collectionID, serverID: serverID))
        await gate?.wait()
        if serverID == failOn { throw MailError.offline }
        nextKey += 1
        return MessageDelta(
            added: [],
            changed: [],
            removedServerIDs: [serverID],
            syncKey: "\(nextKey)",
            moreAvailable: false
        )
    }
}

@Suite("MailboxViewModel multi-select")
@MainActor
struct MailboxMultiSelectTests {
    private func key(_ fixture: MailboxFixture, _ serverID: String, folderID: String = "13") throws -> String {
        let message = try #require(
            fixture.viewModel.messages.first { $0.serverID == serverID && $0.folderID == folderID }
        )
        return MailboxViewModel.listKey(for: message)
    }

    private func waitForBody(_ fixture: MailboxFixture, html: String) async throws {
        for _ in 0..<200 {
            if case .loaded(let loaded, _) = fixture.viewModel.body, loaded == html { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("body did not load: expected \(html), got \(fixture.viewModel.body)")
    }

    @Test("T-SCN-0033-01: ⌘ click toggles rows and moves the primary and reading pane")
    func commandClickTogglesAndMovesPrimary() async throws {
        let fixture = try makeMailboxFixture(messages: ["13": [
            presentationMessage("1", subject: "A", receivedRaw: "2026-12-09T09:00:00Z"),
            presentationMessage("2", subject: "B", receivedRaw: "2026-12-09T08:00:00Z"),
            presentationMessage("3", subject: "C", receivedRaw: "2026-12-09T07:00:00Z"),
        ]])
        try fixture.store.applyBody(account: fixture.account, folder: "13", serverID: "1", html: "<p>A</p>")
        try fixture.store.applyBody(account: fixture.account, folder: "13", serverID: "2", html: "<p>B</p>")
        fixture.viewModel.loadCached()
        try await waitForBody(fixture, html: "<p>A</p>")

        let keyA = try key(fixture, "1")
        let keyB = try key(fixture, "2")
        #expect(fixture.viewModel.selectedListKeys == [keyA])

        fixture.viewModel.toggleSelection(listKey: keyB)
        #expect(fixture.viewModel.selectedListKeys == [keyA, keyB])
        #expect(fixture.viewModel.selectedListKey == keyB)
        #expect(fixture.viewModel.selection.messageID == "2")
        try await waitForBody(fixture, html: "<p>B</p>")

        // Removing a non-primary row leaves the primary and the body alone.
        fixture.viewModel.toggleSelection(listKey: keyA)
        #expect(fixture.viewModel.selectedListKeys == [keyB])
        #expect(fixture.viewModel.selectedListKey == keyB)
        #expect(fixture.viewModel.body == .loaded(html: "<p>B</p>", truncated: false))

        // Removing the primary clears the selection and the body.
        fixture.viewModel.toggleSelection(listKey: keyB)
        #expect(fixture.viewModel.selectedListKeys.isEmpty)
        #expect(fixture.viewModel.selectedListKey == nil)
        #expect(fixture.viewModel.selection.messageID == nil)
        #expect(fixture.viewModel.body == .none)
    }

    @Test("T-SCN-0033-01: ⇧ click extends from the anchor; removing the anchor re-anchors")
    func shiftClickExtendsFromAnchor() async throws {
        let fixture = try makeMailboxFixture(messages: ["13": [
            presentationMessage("1", receivedRaw: "2026-12-09T09:00:00Z"),
            presentationMessage("2", receivedRaw: "2026-12-09T08:00:00Z"),
            presentationMessage("3", receivedRaw: "2026-12-09T07:00:00Z"),
            presentationMessage("4", receivedRaw: "2026-12-09T06:00:00Z"),
        ]])
        fixture.viewModel.loadCached()
        let keyA = try key(fixture, "1")
        let keyB = try key(fixture, "2")
        let keyC = try key(fixture, "3")
        let keyD = try key(fixture, "4")

        fixture.viewModel.select(listKey: keyA)
        fixture.viewModel.extendSelection(to: keyC)
        #expect(fixture.viewModel.selectedListKeys == [keyA, keyB, keyC])
        #expect(fixture.viewModel.selectedListKey == keyC)

        // ⌘ removes the anchor A; the anchor becomes the primary C.
        fixture.viewModel.toggleSelection(listKey: keyA)
        #expect(fixture.viewModel.selectedListKeys == [keyB, keyC])
        #expect(fixture.viewModel.selectedListKey == keyC)

        fixture.viewModel.extendSelection(to: keyD)
        #expect(fixture.viewModel.selectedListKeys == [keyC, keyD])
        #expect(fixture.viewModel.selectedListKey == keyD)
    }

    @Test("T-SCN-0033-01: the native Set binding keeps its primary and prunes off-list keys")
    func setSelectionKeepsPrimaryAndDropsUnknownKeys() async throws {
        let fixture = try makeMailboxFixture(messages: ["13": [
            presentationMessage("1", receivedRaw: "2026-12-09T09:00:00Z"),
            presentationMessage("2", receivedRaw: "2026-12-09T08:00:00Z"),
            presentationMessage("3", receivedRaw: "2026-12-09T07:00:00Z"),
        ]])
        fixture.viewModel.loadCached()
        let keyA = try key(fixture, "1")
        let keyB = try key(fixture, "2")
        let keyC = try key(fixture, "3")

        fixture.viewModel.setSelection([keyB, keyC, "13\u{1F}999"])
        #expect(fixture.viewModel.selectedListKeys == [keyB, keyC])
        #expect(fixture.viewModel.selectedListKey == keyB)
        #expect(fixture.viewModel.selection.messageID == "2")

        // Keeping the primary while the set changes is the keyboard/accessibility path.
        fixture.viewModel.select(listKey: keyA)
        fixture.viewModel.setSelection([keyA, keyC])
        #expect(fixture.viewModel.selectedListKeys == [keyA, keyC])
        #expect(fixture.viewModel.selectedListKey == keyA)

        fixture.viewModel.setSelection([])
        #expect(fixture.viewModel.selectedListKeys.isEmpty)
        #expect(fixture.viewModel.selectedListKey == nil)
        #expect(fixture.viewModel.body == .none)
    }

    @Test("a list reload does not retry a failed body")
    func reloadDoesNotRetryFailedBody() async throws {
        let gateway = PresentationFakeGateway(
            folders: FolderListing(folders: [presentationInbox], syncKey: "7"),
            body: .failure(.offline)
        )
        let fixture = try makeMailboxFixture(
            gateway: gateway,
            messages: ["13": [presentationMessage("1")]]
        )
        fixture.viewModel.loadCached()
        await fixture.viewModel.openSelected()
        #expect(fixture.viewModel.body == .failed(text: ErrorText.text(for: .offline)))
        let calls = gateway.bodyCalls

        fixture.viewModel.loadCached()
        try await Task.sleep(for: .milliseconds(30))

        #expect(gateway.bodyCalls == calls, "sync/search reloads must not auto-retry a failed body")
    }

    @Test("T-SCN-0033-02: multi delete hides the batch, deletes in list order and advances")
    func multiDeleteDeletesInListOrderAndAdvances() async throws {
        let gate = WriteGate()
        let write = MultiSelectWriteGateway(gate: gate)
        let fixture = try makeMailboxFixture(
            messages: ["13": [
                presentationMessage("1", subject: "A", receivedRaw: "2026-12-09T09:00:00Z"),
                presentationMessage("2", subject: "B", receivedRaw: "2026-12-09T08:00:00Z"),
                presentationMessage("3", subject: "C", receivedRaw: "2026-12-09T07:00:00Z"),
                presentationMessage("4", subject: "D", receivedRaw: "2026-12-09T06:00:00Z"),
            ]],
            write: write
        )
        try fixture.store.applyBody(account: fixture.account, folder: "13", serverID: "4", html: "<p>D</p>")
        fixture.viewModel.loadCached()
        let keyB = try key(fixture, "2")
        let keyC = try key(fixture, "3")
        let keyD = try key(fixture, "4")
        fixture.viewModel.select(listKey: keyB)
        fixture.viewModel.toggleSelection(listKey: keyC)

        let task = Task { await fixture.viewModel.deleteSelected() }
        await gate.waitUntilWaiting()

        // Rows disappear before the server answers; the selection already moved past the block.
        #expect(fixture.viewModel.visibleMessages.map(\.serverID) == ["1", "4"])
        #expect(fixture.viewModel.selectedListKeys == [keyD])
        #expect(fixture.viewModel.selectedListKey == keyD)

        await gate.open()
        await task.value

        #expect(await write.deletes == [
            .init(folderID: "13", serverID: "2"),
            .init(folderID: "13", serverID: "3"),
        ])
        #expect(try fixture.store.messages(account: fixture.account, folder: "13").map(\.serverID) == ["1", "4"])
        #expect(fixture.viewModel.selectedListKeys == [keyD])
        #expect(fixture.viewModel.deleteErrorText == nil)
        try await waitForBody(fixture, html: "<p>D</p>")
    }

    @Test("T-SCN-0033-02: deleting the tail block selects the previous row; deleting all clears")
    func multiDeleteTailAndAll() async throws {
        let write = MultiSelectWriteGateway()
        let fixture = try makeMailboxFixture(
            messages: ["13": [
                presentationMessage("1", subject: "A", receivedRaw: "2026-12-09T09:00:00Z"),
                presentationMessage("2", subject: "B", receivedRaw: "2026-12-09T08:00:00Z"),
                presentationMessage("3", subject: "C", receivedRaw: "2026-12-09T07:00:00Z"),
                presentationMessage("4", subject: "D", receivedRaw: "2026-12-09T06:00:00Z"),
            ]],
            write: write
        )
        fixture.viewModel.loadCached()
        let keyB = try key(fixture, "2")
        let keyC = try key(fixture, "3")
        let keyD = try key(fixture, "4")

        fixture.viewModel.select(listKey: keyC)
        fixture.viewModel.extendSelection(to: keyD)
        await fixture.viewModel.deleteSelected()

        #expect(fixture.viewModel.visibleMessages.map(\.serverID) == ["1", "2"])
        #expect(fixture.viewModel.selectedListKeys == [keyB])
        #expect(fixture.viewModel.selectedListKey == keyB)

        fixture.viewModel.select(listKey: try key(fixture, "1"))
        fixture.viewModel.extendSelection(to: try key(fixture, "2"))
        await fixture.viewModel.deleteSelected()

        #expect(fixture.viewModel.visibleMessages.isEmpty)
        #expect(fixture.viewModel.selectedListKeys.isEmpty)
        #expect(fixture.viewModel.selectedListKey == nil)
        #expect(fixture.viewModel.body == .none)
        #expect(await write.deletes.map(\.serverID) == ["3", "4", "1", "2"])
    }

    @Test("T-SCN-0033-02: cross-folder search results delete each row from its own folder")
    func multiDeleteAcrossFoldersUsesEachFolder() async throws {
        let write = MultiSelectWriteGateway()
        let fixture = try makeMailboxFixture(
            folders: [presentationInbox, presentationDrafts],
            messages: [
                "13": [presentationMessage("1", subject: "周报", folderID: "13")],
                "4": [presentationMessage("1", subject: "周报", folderID: "4")],
            ],
            write: write
        )
        fixture.viewModel.loadCached()
        await fixture.viewModel.search("周报")
        #expect(fixture.viewModel.visibleMessages.count == 2)

        let inboxKey = try key(fixture, "1", folderID: "13")
        let draftKey = try key(fixture, "1", folderID: "4")
        fixture.viewModel.select(listKey: inboxKey)
        fixture.viewModel.toggleSelection(listKey: draftKey)
        await fixture.viewModel.deleteSelected()

        #expect(Set(await write.deletes.map(\.folderID)) == ["13", "4"])
        #expect(try fixture.store.messages(account: fixture.account, folder: "13").isEmpty)
        #expect(try fixture.store.messages(account: fixture.account, folder: "4").isEmpty)
        #expect(fixture.viewModel.visibleMessages.isEmpty)
        #expect(fixture.viewModel.selection.searchQuery == "周报")
    }

    @Test("T-SCN-0033-03: a mid-batch failure stops, keeps deleted rows and restores the rest")
    func partialFailureStopsAndRestoresRemaining() async throws {
        let write = MultiSelectWriteGateway(failOn: "2")
        let fixture = try makeMailboxFixture(
            messages: ["13": [
                presentationMessage("1", subject: "A", receivedRaw: "2026-12-09T09:00:00Z"),
                presentationMessage("2", subject: "B", receivedRaw: "2026-12-09T08:00:00Z"),
                presentationMessage("3", subject: "C", receivedRaw: "2026-12-09T07:00:00Z"),
            ]],
            write: write
        )
        try fixture.store.applyBody(account: fixture.account, folder: "13", serverID: "2", html: "<p>B</p>")
        fixture.viewModel.loadCached()
        let keyA = try key(fixture, "1")
        let keyB = try key(fixture, "2")
        let keyC = try key(fixture, "3")
        fixture.viewModel.select(listKey: keyA)
        fixture.viewModel.extendSelection(to: keyC)

        await fixture.viewModel.deleteSelected()

        // The stop happened before C was ever submitted.
        #expect(await write.deletes.map(\.serverID) == ["1", "2"])
        #expect(try fixture.store.messages(account: fixture.account, folder: "13").map(\.serverID) == ["2", "3"])
        #expect(fixture.viewModel.visibleMessages.map(\.serverID) == ["2", "3"])
        #expect(fixture.viewModel.selectedListKeys == [keyB, keyC])
        #expect(fixture.viewModel.selectedListKey == keyB)
        #expect(fixture.viewModel.selection.messageID == "2")
        #expect(fixture.viewModel.deleteErrorText?.contains("网络") == true)
        try await waitForBody(fixture, html: "<p>B</p>")

        // The restored rows stay selected, so Backspace retries exactly them.
        await write.setFailOn(nil)
        await fixture.viewModel.deleteSelected()

        #expect(await write.deletes.map(\.serverID) == ["1", "2", "2", "3"])
        #expect(try fixture.store.messages(account: fixture.account, folder: "13").isEmpty)
        #expect(fixture.viewModel.visibleMessages.isEmpty)
        #expect(fixture.viewModel.selectedListKeys.isEmpty)
        #expect(fixture.viewModel.deleteErrorText == nil)
    }

    @Test("T-SCN-0033-04: no selection means no delete and no network")
    func deleteWithoutSelectionDoesNothing() async throws {
        let write = MultiSelectWriteGateway()
        let fixture = try makeMailboxFixture(
            folders: [presentationInbox, presentationDrafts],
            messages: ["13": [presentationMessage("1")]],
            write: write
        )
        fixture.viewModel.loadCached()
        fixture.viewModel.select(folderID: "4")
        #expect(fixture.viewModel.selectedListKeys.isEmpty)

        await fixture.viewModel.deleteSelected()

        #expect(await write.deletes.isEmpty)
    }

    @Test("T-SCN-0033-04: a second Backspace during the in-flight delete is ignored")
    func deleteDuringFlightIsIgnored() async throws {
        let gate = WriteGate()
        let write = MultiSelectWriteGateway(gate: gate)
        let fixture = try makeMailboxFixture(
            messages: ["13": [
                presentationMessage("1", receivedRaw: "2026-12-09T09:00:00Z"),
                presentationMessage("2", receivedRaw: "2026-12-09T08:00:00Z"),
            ]],
            write: write
        )
        fixture.viewModel.loadCached()
        fixture.viewModel.select(listKey: try key(fixture, "1"))
        fixture.viewModel.toggleSelection(listKey: try key(fixture, "2"))

        let first = Task { await fixture.viewModel.deleteSelected() }
        await gate.waitUntilWaiting()
        await fixture.viewModel.deleteSelected()
        await gate.open()
        await first.value

        #expect(await write.deletes.map(\.serverID) == ["1", "2"])
    }

    @Test("T-SCN-0033-04: switching folders during delete does not restore the old selection")
    func switchFolderDuringDeleteDoesNotRestore() async throws {
        let gate = WriteGate()
        let write = MultiSelectWriteGateway(gate: gate)
        let fixture = try makeMailboxFixture(
            folders: [presentationInbox, presentationDrafts],
            messages: ["13": [presentationMessage("1"), presentationMessage("2")]],
            write: write
        )
        fixture.viewModel.loadCached()
        fixture.viewModel.select(listKey: try key(fixture, "1"))
        fixture.viewModel.toggleSelection(listKey: try key(fixture, "2"))

        let task = Task { await fixture.viewModel.deleteSelected() }
        await gate.waitUntilWaiting()
        fixture.viewModel.select(folderID: "4")
        await gate.open()
        await task.value

        #expect(fixture.viewModel.selection.folderID == "4")
        #expect(fixture.viewModel.selectedListKeys.isEmpty)
        #expect(fixture.viewModel.selectedListKey == nil)
        #expect(fixture.viewModel.visibleMessages.isEmpty)
        #expect(try fixture.store.messages(account: fixture.account, folder: "13").isEmpty)
    }
}
