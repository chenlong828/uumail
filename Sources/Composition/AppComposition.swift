import Foundation
import MailDomain
import MailStore
import Observation
import Outbox
import Presentation
import Scenes
import SyncEngine

/// The app's single assembly point (spec §7): reads the configuration source, builds the
/// store/gateway/outbox/scenes/platform adapters, and routes between the setup form and
/// the mailbox. It holds no business state and makes no business decisions.
@MainActor
@Observable
public final class AppComposition {
    public enum Route: Equatable, Sendable {
        case accountSetup
        case mailbox
    }

    public private(set) var route: Route
    public private(set) var mailbox: MailboxViewModel?
    /// Calendar page state; built with the mailbox so both share one store and account.
    public private(set) var calendar: CalendarViewModel?
    public let accountSetup: AccountSetupViewModel

    /// Whether a saved account exists; the developer-export command is only meaningful then.
    public var hasConfiguration: Bool { configuration != nil }

    let store: MailStore
    let credentials: any CredentialStore
    private(set) var configuration: ServerConfiguration?
    let gatewayFactory: GatewayFactory
    /// Builds gateways for credential validation: no runtime password box, so the
    /// candidate configuration's own password is used (REQ-0045).
    let setupGatewayFactory: GatewayFactory
    let credentialBox: CredentialBox?
    /// Whether the running configuration came from `~/.uumail.env`; the app never
    /// rewrites that file, so a successful re-authentication reports it as stale.
    let credentialsFromDotEnv: Bool
    let notifier: any Notifier
    @ObservationIgnored private var pump: OutboxPump?
    @ObservationIgnored private var bootstrapTask: Task<Void, Never>?
    @ObservationIgnored private var bootstrapAttempted = false

    public static func make(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppComposition? {
        let credentials = KeychainCredentialStore()
        let configuration = ConfigurationSource.serverConfiguration(
            environment: environment,
            credentials: credentials
        )
        guard let store = try? MailStore(path: ConfigurationSource.databasePath(environment: environment)) else {
            return nil
        }
        let box = configuration.map { CredentialBox(password: $0.password) }
        let provider: (@Sendable () async -> String?)? = {
            guard let box else { return nil }
            return { await box.current() }
        }()
        let fromDotEnv = !ConfigurationSource.usesDebugConfiguration(environment)
            && ConfigurationSource.dotEnvStore(environment: environment).load() != nil
        return AppComposition(
            store: store,
            // The DEBUG environment source must not write the login Keychain (spec §7).
            credentials: ConfigurationSource.setupCredentials(
                environment: environment,
                configuration: configuration,
                credentials: credentials
            ),
            configuration: configuration,
            gatewayFactory: { PlatformGateway.make($0, passwordProvider: provider) },
            notifier: SystemNotifier(),
            setupGatewayFactory: { PlatformGateway.make($0) },
            credentialBox: box,
            credentialsFromDotEnv: fromDotEnv
        )
    }

    public convenience init(
        store: MailStore,
        credentials: any CredentialStore,
        configuration: ServerConfiguration?
    ) {
        self.init(
            store: store,
            credentials: credentials,
            configuration: configuration,
            gatewayFactory: { PlatformGateway.make($0) },
            notifier: SystemNotifier()
        )
    }

    public init(
        store: MailStore,
        credentials: any CredentialStore,
        configuration: ServerConfiguration?,
        gatewayFactory: @escaping GatewayFactory,
        notifier: any Notifier,
        setupGatewayFactory: GatewayFactory? = nil,
        credentialBox: CredentialBox? = nil,
        credentialsFromDotEnv: Bool = false
    ) {
        self.store = store
        self.credentials = credentials
        self.configuration = configuration
        self.gatewayFactory = gatewayFactory
        self.setupGatewayFactory = setupGatewayFactory ?? gatewayFactory
        self.credentialBox = credentialBox
        self.credentialsFromDotEnv = credentialsFromDotEnv
        self.notifier = notifier
        let makeScene: AccountSetupSceneFactory = { input in
            Self.makeSetupScene(
                store: store,
                credentials: credentials,
                input: input,
                gatewayFactory: setupGatewayFactory ?? gatewayFactory
            )
        }
        accountSetup = AccountSetupViewModel(makeScene: makeScene, configuration: configuration)
        route = .accountSetup

        if let configuration, let account = (try? store.accountStore.accounts())?.first {
            attachMailbox(configuration: configuration, account: account)
            route = .mailbox
        }
    }

    /// The only setter for the running configuration; credential recovery lives in
    /// `AppComposition+Credentials.swift` and cannot touch the private setter directly.
    func adoptConfiguration(_ configuration: ServerConfiguration) {
        self.configuration = configuration
    }

    // MARK: - Lifecycle

    /// Starts the long-lived work: the refresh cadence and the delivery pump. A database
    /// that has credentials but no account row (fresh DB after `uumailctl seed`, or the
    /// DEBUG environment) is provisioned once by the frozen setup scene, then the mailbox
    /// opens; a failure leaves the setup page showing that scene's error text.
    public func start() {
        if mailbox != nil {
            mailbox?.startAutoRefresh()
            pump?.start()
            return
        }
        guard !bootstrapAttempted, configuration != nil else { return }
        bootstrapAttempted = true
        bootstrapTask = Task { [weak self] in
            _ = await self?.connect()
            self?.bootstrapTask = nil
        }
    }

    public func stop() {
        bootstrapTask?.cancel()
        bootstrapTask = nil
        mailbox?.stopAutoRefresh()
        pump?.stop()
    }

    // MARK: - Entry routing

    /// Account-setup entry action: the scene does the work, then the mailbox is assembled
    /// for the connected account.
    @discardableResult
    public func connect() async -> Bool {
        guard await accountSetup.connect(), let connected = accountSetup.connected else {
            return false
        }
        // A fresh install starts without a configuration; remember the one the form just
        // connected with so the developer export can run before the next restart.
        let configuration = ConfigurationSource.serverConfiguration(from: accountSetup.input)
        self.configuration = configuration
        attachMailbox(configuration: configuration, account: connected.accountID)
        route = .mailbox
        start()
        return true
    }

    /// Installs a freshly built mailbox graph. The credential-recovery extension builds
    /// it; these setters stay private to this file.
    func adoptMailbox(
        _ mailbox: MailboxViewModel,
        calendar: CalendarViewModel,
        pump: OutboxPump
    ) {
        self.mailbox = mailbox
        self.calendar = calendar
        self.pump = pump
    }
}
