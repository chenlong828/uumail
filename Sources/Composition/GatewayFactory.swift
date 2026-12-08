import EASAdapter
import EASClient
import MailDomain
import SyncContract

/// The two gateway ports a composition root needs. `write` is deliberately non-optional:
/// a production build has no "read-only" degradation path.
public struct GatewayEndpoints: Sendable {
    public var read: any MailGateway
    public var write: any MailWriteGateway

    public init(read: any MailGateway, write: any MailWriteGateway) {
        self.read = read
        self.write = write
    }
}

/// Builds the gateway endpoints for one configuration. Assembly tests substitute a fake;
/// production always uses `PlatformGateway.make`.
public typealias GatewayFactory = @Sendable (ServerConfiguration) -> GatewayEndpoints

/// The only place that constructs the production gateway (spec §7).
enum PlatformGateway {
    /// `passwordProvider` is the runtime credential source (REQ-0045). Validation gateways
    /// leave it nil so the candidate configuration's own password is used.
    static func make(
        _ configuration: ServerConfiguration,
        passwordProvider: (@Sendable () async -> String?)? = nil
    ) -> GatewayEndpoints {
        let easConfiguration = ConfigurationSource.easConfiguration(configuration)
        let adapter = EASAdapter(
            client: EASClient(
                configuration: easConfiguration,
                transport: URLSessionTransport(configuration: easConfiguration),
                passwordProvider: passwordProvider
            )
        )
        // The same adapter instance serves both ports; assembly tests assert this shape.
        return GatewayEndpoints(read: adapter, write: adapter)
    }
}
