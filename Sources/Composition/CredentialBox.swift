import Foundation

/// Runtime password source shared by the app's gateways (REQ-0045 / SCN-0032). The
/// Keychain keeps the durable copy; a successful re-authentication updates both this box
/// and the Keychain, and every later request asks the box for the current password.
public actor CredentialBox {
    private var password: String

    public init(password: String) {
        self.password = password
    }

    public func current() -> String {
        password
    }

    public func update(_ newPassword: String) {
        password = newPassword
    }
}
