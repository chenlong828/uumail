import Presentation
import SwiftUI

/// Re-authentication sheet (REQ-0045 / SCN-0032). The account facts are read-only; only the
/// password is editable. Nothing is submitted until the composition verifies the new
/// password with the server, so a typo cannot overwrite the stored credentials.
struct CredentialRecoveryView: View {
    @Bindable var viewModel: MailboxViewModel
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("邮件密码已失效")
                .scaledFont(.headline)
            Text("服务器拒绝了已保存的密码。请只输入新的密码；验证通过后会自动恢复同步、待发邮件与草稿。")
                .scaledFont(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                LabeledContent("服务器", value: viewModel.credentialIdentity.host)
                LabeledContent("账号", value: viewModel.credentialIdentity.account)
                LabeledContent("设备 ID", value: viewModel.credentialIdentity.deviceID)
                SecureField("新密码", text: $password)
                    .onSubmit { submit() }
            }
            .formStyle(.grouped)

            if let error = viewModel.credentialSubmissionError {
                Text(error)
                    .scaledFont(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                if viewModel.isSubmittingCredential {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("稍后") {
                    password = ""
                    viewModel.dismissCredentialPrompt()
                }
                .keyboardShortcut(.cancelAction)
                Button("更新并重试") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || viewModel.isSubmittingCredential)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onChange(of: viewModel.credentialPromptIsPresented) { _, presented in
            if !presented { password = "" }
        }
    }

    private func submit() {
        let value = password
        guard !value.isEmpty else { return }
        Task { await viewModel.submitPassword(value) }
    }
}
