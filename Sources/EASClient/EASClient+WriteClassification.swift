import Foundation

extension EASClient {
    /// A write `Sync` answers 401 both for an unregistered device and for a rejected
    /// password. Ask a state-free `OPTIONS` with the same credentials: a rejected probe
    /// means the password (REQ-0045 / SCN-0032), a healthy one keeps the device verdict.
    public func classifyWriteFailure(_ error: Error) async -> Error {
        guard let eas = error as? EASError, case .deviceNotRegistered = eas else { return error }
        let original = error
        do {
            _ = try await options()
        } catch {
            if let probe = error as? EASError, case .authFailed = probe {
                return EASError.authFailed
            }
            return original
        }
        return original
    }
}
