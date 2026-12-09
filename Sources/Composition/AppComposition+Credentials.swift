import Foundation
import MailDomain
import MailStore
import Outbox
import Presentation
import Scenes
import SyncEngine

/// Credential recovery and the mailbox graph it rebuilds (REQ-0045). Split out of
/// `AppComposition.swift` to keep the assembly file inside its size budget.
extension AppComposition {
    /// Validates a new password with the existing account fields, stores it through the
    /// setup scene (probe → provision → credentials), then switches the runtime password
    /// box and the composition's configuration. Account rows, folder snapshot and sync
    /// keys are untouched, so recovery does not trigger a full mailbox resync.
    public func reauthenticate(password: String) async -> ReauthOutcome {
        guard let current = configuration else {
            return .failure(.invalidInput(reason: "no configuration"))
        }
        guard !password.isEmpty else {
            return .failure(.invalidInput(reason: "password is empty"))
        }
        let input = AccountInput(
            host: current.host,
            account: current.account,
            password: password,
            domain: current.domain,
            deviceID: current.deviceID,
            displayName: current.displayName,
            email: current.email
        )
        let scene = Self.makeSetupScene(
            store: store,
            credentials: credentials,
            input: input,
            gatewayFactory: setupGatewayFactory
        )
        do {
            try await scene.refreshCredentials(input)
        } catch {
            return .failure((error as? MailError) ?? .storage(reason: String(describing: error)))
        }
        await credentialBox?.update(password)
        var updated = current
        updated.password = password
        adoptConfiguration(updated)
        return .success(dotenvStaleNotice: credentialsFromDotEnv)
    }

    /// Constructs one mailbox object graph. The pump is attached to the view model's
    /// enqueue hook so a send is delivered without waiting for the next tick.
    func attachMailbox(configuration: ServerConfiguration, account: AccountID) {
        // REQ-0039: adopt the explicit mailbox address (setup form / .env) over the old
        // account@host derivation so outgoing From and Sent mirror use the real address.
        if !configuration.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let stored = try? store.accountStore.account(account), stored.address != configuration.resolvedEmail {
            try? store.accountStore.updateAccountAddress(account, address: configuration.resolvedEmail)
        }
        let endpoints = gatewayFactory(configuration)
        let gateway = endpoints.read
        let engine = SyncEngine(
            gateway: gateway, store: store, account: account,
            writeGateway: endpoints.write, draftStore: store
        )
        let outbox = Outbox(store: store, gateway: gateway, clock: SystemMailClock())
        let pump = OutboxPump(outbox: outbox, account: account)
        let mailbox = MailboxViewModel(
            read: ReadScene(
                store: store,
                account: account,
                gateway: gateway,
                files: FileAttachmentFiles(directory: AppPaths.attachmentsDirectory),
                writeEngine: engine
            ),
            sync: SyncScene(engine: engine, notifier: notifier, clock: SystemMailClock()),
            compose: ComposeScene(store: store, outbox: outbox),
            account: account,
            credentialIdentity: CredentialIdentity(
                host: configuration.host,
                account: configuration.account,
                deviceID: configuration.deviceID
            ),
            reauthenticate: { [weak self] password in
                guard let self else { return .failure(.offline) }
                return await self.reauthenticate(password: password)
            },
            onEnqueued: { pump.signal() }
        )
        adoptMailbox(
            mailbox,
            calendar: CalendarViewModel(calendar: CalendarScene(store: store, account: account)),
            pump: pump
        )
    }

    nonisolated static func makeSetupScene(
        store: MailStore,
        credentials: any CredentialStore,
        input: AccountInput,
        gatewayFactory: GatewayFactory
    ) -> AccountSetupScene {
        AccountSetupScene(
            gateway: gatewayFactory(ConfigurationSource.serverConfiguration(from: input)).read,
            store: store,
            credentials: credentials
        )
    }
}
