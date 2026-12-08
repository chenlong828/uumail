import Foundation
import MailDomain
import Outbox
import Presentation
import Testing

/// T-SCN-0032: password change recovery (REQ-0045). The view model owns the prompt state
/// and the recovery actions; the composition root validates and stores the password.
@Suite("MailboxViewModel credential recovery")
@MainActor
struct CredentialRecoveryTests {
    private actor PasswordRecorder {
        private(set) var passwords: [String] = []
        func record(_ password: String) { passwords.append(password) }
    }

    private func authFailingFixture(
        reauthenticate: (@Sendable (String) async -> ReauthOutcome)? = nil
    ) throws -> (MailboxFixture, PresentationFakeGateway) {
        let gateway = PresentationFakeGateway(
            folders: FolderListing(folders: [presentationInbox], syncKey: "7")
        )
        gateway.folderError = .authFailed
        let fixture = try makeMailboxFixture(gateway: gateway, reauthenticate: reauthenticate)
        return (fixture, gateway)
    }

    @Test("T-SCN-0032-01: an auth failure opens the prompt once with read-only account facts")
    func authFailureOpensPrompt() async throws {
        let (fixture, _) = try authFailingFixture()

        await fixture.viewModel.refresh()

        #expect(fixture.viewModel.credentialPromptIsPresented)
        #expect(fixture.viewModel.credentialFailureText == ErrorText.text(for: .authFailed))
        #expect(fixture.viewModel.credentialIdentity == CredentialIdentity(
            host: "mail.corp.test", account: "jdoe", deviceID: "DEV"
        ))
        #expect(fixture.viewModel.sync.phase == .failed(ErrorText.text(for: .authFailed)))
    }

    @Test("T-SCN-0032-02: a dismissal stops the automatic prompt for this run but keeps an entry")
    func dismissalSuppressesAutomaticPrompt() async throws {
        let (fixture, _) = try authFailingFixture()
        await fixture.viewModel.refresh()

        fixture.viewModel.dismissCredentialPrompt()
        await fixture.viewModel.refresh()

        #expect(fixture.viewModel.credentialPromptIsPresented == false)
        #expect(fixture.viewModel.credentialFailureText == ErrorText.text(for: .authFailed), "the status bar keeps the entry")

        fixture.viewModel.presentCredentialPrompt()
        #expect(fixture.viewModel.credentialPromptIsPresented)
    }

    @Test("T-SCN-0032-05: a device rejection does not open the password prompt")
    func deviceRejectionDoesNotPrompt() async throws {
        let gateway = PresentationFakeGateway(
            folders: FolderListing(folders: [presentationInbox], syncKey: "7")
        )
        gateway.folderError = .deviceNotRegistered
        let fixture = try makeMailboxFixture(gateway: gateway)

        await fixture.viewModel.refresh()

        #expect(fixture.viewModel.credentialPromptIsPresented == false)
        #expect(fixture.viewModel.credentialFailureText == nil)
        #expect(fixture.viewModel.sync.phase == .failed(ErrorText.text(for: .deviceNotRegistered)))
    }

    @Test("T-SCN-0032-01: a verified password closes the prompt and asks for exactly that value")
    func successfulSubmission() async throws {
        let recorder = PasswordRecorder()
        let (fixture, gateway) = try authFailingFixture { password in
            await recorder.record(password)
            return .success(dotenvStaleNotice: false)
        }
        await fixture.viewModel.refresh()
        gateway.folderError = nil

        await fixture.viewModel.submitPassword("new-secret")

        #expect(await recorder.passwords == ["new-secret"])
        #expect(fixture.viewModel.credentialPromptIsPresented == false)
        #expect(fixture.viewModel.credentialFailureText == nil)
        #expect(fixture.viewModel.credentialSubmissionError == nil)
        #expect(fixture.viewModel.credentialHint == nil)
        fixture.viewModel.stopAutoRefresh()
    }

    @Test("T-SCN-0032-04: a rejected password stays in the sheet and keeps the failure")
    func rejectedPassword() async throws {
        let recorder = PasswordRecorder()
        let (fixture, _) = try authFailingFixture { password in
            await recorder.record(password)
            return .failure(.authFailed)
        }
        await fixture.viewModel.refresh()

        await fixture.viewModel.submitPassword("wrong")

        #expect(await recorder.passwords == ["wrong"])
        #expect(fixture.viewModel.credentialPromptIsPresented)
        #expect(fixture.viewModel.credentialSubmissionError == "密码不正确，请重新输入")
        #expect(fixture.viewModel.credentialFailureText == ErrorText.text(for: .authFailed))
    }

    @Test("T-SCN-0032-06: a dotenv-sourced configuration reports the stale file once")
    func dotenvNotice() async throws {
        let (fixture, gateway) = try authFailingFixture { _ in
            .success(dotenvStaleNotice: true)
        }
        await fixture.viewModel.refresh()
        gateway.folderError = nil

        await fixture.viewModel.submitPassword("new-secret")

        let hint = try #require(fixture.viewModel.credentialHint)
        #expect(hint.contains("~/.uumail.env"))
        fixture.viewModel.clearCredentialHint()
        #expect(fixture.viewModel.credentialHint == nil)
        fixture.viewModel.stopAutoRefresh()
    }

    @Test("T-SCN-0032-03: recovery resends only messages rejected for credentials")
    func recoveryResendsCredentialFailuresOnly() async throws {
        let (fixture, gateway) = try authFailingFixture { _ in
            .success(dotenvStaleNotice: false)
        }
        let authID = try await fixture.composeScene.send(
            Draft(to: "a@corp.test", cc: nil, subject: "密码过期时发出", body: "A"),
            account: fixture.account
        )
        let policyID = try await fixture.composeScene.send(
            Draft(to: "b@corp.test", cc: nil, subject: "策略拒绝", body: "B"),
            account: fixture.account
        )
        _ = try fixture.store.outbox.claimOutbox(
            account: fixture.account, now: fixture.clock.now, lease: .seconds(120)
        )
        try fixture.store.outbox.markOutboxFailed(
            account: fixture.account, outboxID: authID, error: "authFailed",
            retryable: false, nextAttempt: nil
        )
        _ = try fixture.store.outbox.claimOutbox(
            account: fixture.account, now: fixture.clock.now, lease: .seconds(120)
        )
        try fixture.store.outbox.markOutboxFailed(
            account: fixture.account, outboxID: policyID, error: "policyBlocked",
            retryable: false, nextAttempt: nil
        )

        await fixture.viewModel.refresh()
        gateway.folderError = nil
        await fixture.viewModel.submitPassword("new-secret")

        #expect(try fixture.store.outbox.outboxItem(account: fixture.account, id: authID)?.state == "queued")
        #expect(try fixture.store.outbox.outboxItem(account: fixture.account, id: policyID)?.state == "failed_permanent")
        fixture.viewModel.stopAutoRefresh()
    }
}
