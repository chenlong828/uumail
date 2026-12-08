import Foundation
import Testing

@testable import EASClient

@Suite("EASClient runtime credentials")
struct EASCredentialTests {
    /// The password box the app injects (REQ-0045) is read per request, not at init.
    actor Source {
        private var value: String
        init(_ value: String) { self.value = value }
        func current() -> String { value }
        func update(_ newValue: String) { value = newValue }
    }

    @Test("a password provider supplies the Authorization header on every request")
    func passwordProviderUpdatesHeader() async throws {
        let source = Source("one")
        let stub = StubTransport(responses: [
            EASHTTPResponse(status: 200, headers: [:], body: Data()),
            EASHTTPResponse(status: 200, headers: [:], body: Data()),
        ])
        let client = EASClient(
            configuration: makeConfiguration(),
            transport: stub,
            passwordProvider: { await source.current() }
        )

        _ = try await client.options()
        await source.update("two")
        _ = try await client.options()

        let headers = await stub.recorded.compactMap { $0.request.headers["Authorization"] }
        #expect(headers.count == 2)
        #expect(Self.userAndPassword(headers[0]) == "CORP\\jdoe:one")
        #expect(Self.userAndPassword(headers[1]) == "CORP\\jdoe:two")
    }

    @Test("without a provider the static configuration password is used")
    func staticPasswordWithoutProvider() async throws {
        let stub = StubTransport(responses: [
            EASHTTPResponse(status: 200, headers: [:], body: Data()),
        ])
        let client = EASClient(configuration: makeConfiguration(), transport: stub)
        _ = try await client.options()

        let header = try #require(await stub.recorded.first?.request.headers["Authorization"])
        #expect(Self.userAndPassword(header) == "CORP\\jdoe:secret")
    }

    private static func userAndPassword(_ header: String) -> String? {
        guard header.hasPrefix("Basic "),
              let data = Data(base64Encoded: String(header.dropFirst("Basic ".count)))
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
