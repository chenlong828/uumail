import Presentation
import SwiftUI

/// Status bar and the re-authentication bindings (REQ-0045). Split out of
/// `MailboxView.swift` to keep that file inside its size budget.
extension MailboxView {
    /// One problem at a time: delete/mark-read errors take priority over the sync phase,
    /// and a credential failure adds the entry that reopens the password sheet.
    var statusBar: some View {
        HStack {
            if let deleteError = viewModel.deleteErrorText {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(deleteError).lineLimit(1)
            } else if let markReadError = viewModel.markReadErrorText {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(markReadError).lineLimit(1)
            } else {
                switch viewModel.sync.phase {
                case .idle:
                    Text(viewModel.sync.lastSyncedAt.map { "上次同步 \(DisplayFormat.timestamp($0))" } ?? "就绪")
                case .syncing:
                    ProgressView().controlSize(.small)
                    Text("同步中…")
                case .failed(let message):
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(message).lineLimit(1)
                    if viewModel.credentialFailureText != nil {
                        Button("重新输入密码…") { viewModel.presentCredentialPrompt() }
                            .buttonStyle(.link)
                            .scaledFont(.caption)
                    }
                }
            }
            Spacer()
            if viewModel.selectedListKeys.count > 1 {
                Text("已选 \(viewModel.selectedListKeys.count) 封 / \(viewModel.visibleMessages.count) 封")
                    .layoutPriority(1)
            } else {
                Text("\(viewModel.visibleMessages.count) 封")
                    // 225% truncates the status text; the count must stay visible.
                    .layoutPriority(1)
            }
        }
        .scaledFont(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    var credentialPromptBinding: Binding<Bool> {
        Binding(
            get: { viewModel.credentialPromptIsPresented },
            set: { presented in
                if !presented { viewModel.dismissCredentialPrompt() }
            }
        )
    }

    var credentialHintBinding: Binding<Bool> {
        Binding(
            get: { viewModel.credentialHint != nil },
            set: { presented in
                if !presented { viewModel.clearCredentialHint() }
            }
        )
    }
}
