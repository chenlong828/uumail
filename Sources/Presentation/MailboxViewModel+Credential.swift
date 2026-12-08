import Foundation
import MailDomain

/// Re-authentication state transitions (REQ-0045 / SCN-0032). Split out of
/// `MailboxViewModel.swift` to keep that file inside its size budget.
extension MailboxViewModel {
    // MARK: - Re-authentication (REQ-0045)

    /// Opens the password sheet on demand (the status-bar entry). Allowed even after the
    /// automatic prompt was dismissed; the sheet keeps the last submission error.
    public func presentCredentialPrompt() {
        guard credentialFailureText != nil else { return }
        autoPromptSuppressed = true
        credentialSubmissionError = nil
        credentialPromptIsPresented = true
    }

    /// Closes the sheet without touching the stored credentials. From here this run no
    /// longer opens it automatically; the status-bar entry still does.
    public func dismissCredentialPrompt() {
        credentialPromptIsPresented = false
        credentialSubmissionError = nil
        // A dismissal after a successful recovery must not keep the next failure silent.
        if credentialFailureText != nil {
            autoPromptSuppressed = true
        }
    }

    public func clearCredentialHint() {
        credentialHint = nil
    }

    /// Validates and stores a new password through the composition root, then runs the
    /// recovery actions: restart automatic refresh, resend messages the gateway rejected
    /// for bad credentials, and run one draft sync round.
    public func submitPassword(_ password: String) async {
        guard let reauthenticate, !isSubmittingCredential else { return }
        guard !password.isEmpty else {
            credentialSubmissionError = "请输入密码"
            return
        }
        isSubmittingCredential = true
        defer { isSubmittingCredential = false }

        switch await reauthenticate(password) {
        case .success(let dotenvStaleNotice):
            credentialPromptIsPresented = false
            credentialSubmissionError = nil
            credentialFailureText = nil
            autoPrompted = false
            autoPromptSuppressed = false
            if dotenvStaleNotice {
                credentialHint = "登录钥匙串已更新；~/.uumail.env 仍是旧密码，需要你自行更新。"
            }
            await recoverAfterReauthentication()
        case .failure(let error):
            credentialSubmissionError = error == .authFailed
                ? "密码不正确，请重新输入"
                : ErrorText.text(for: error)
        }
    }

    func recoverAfterReauthentication() async {
        await syncScene.resumeAutoRefresh()
        stopAutoRefresh()
        startAutoRefresh()
        _ = await composeScene.retryCredentialFailures(account: account)
        _ = await syncScene.syncDrafts()
    }

    func presentCredentialPromptIfNeeded() {
        guard !autoPrompted, !autoPromptSuppressed else { return }
        autoPrompted = true
        credentialSubmissionError = nil
        credentialPromptIsPresented = true
    }

}
