import Foundation
import UnisonClient

/// 実物 — club-unison の Swift client で QUIC をつなぐ
struct UnisonLnxTransport: LnxTransport {
    /// access は LinkTrust が決める（LAN はペアリングした証明書に pin し、トークンを提示する）
    func connect(to target: LinkTarget, access: LinkAccess) async throws -> any LnxSession {
        let connection = try await access.connect(to: target, seconds: 5)
        do {
            let session = try await withTimeout(seconds: 3) {
                try await connection.openChannel(SessionChannel())
            }
            let registry = try await withTimeout(seconds: 3) {
                try await connection.openChannel(RegistryChannel())
            }
            return UnisonLnxSession(connection: connection, session: session, registry: registry)
        } catch {
            await connection.disconnect()
            throw error
        }
    }
}

extension LinkTarget {
    var unisonEndpoint: Endpoint {
        switch self {
        case .localDaemon(let port): .localDaemon(port: port)
        case .host(let host, let port, _): .host(host, port: port)
        }
    }
}

final class UnisonLnxSession: LnxSession, @unchecked Sendable {
    private let connection: Connection
    private let session: StreamChannel<SessionChannel>
    private let registry: StreamChannel<RegistryChannel>

    init(connection: Connection, session: StreamChannel<SessionChannel>, registry: StreamChannel<RegistryChannel>) {
        self.connection = connection
        self.session = session
        self.registry = registry
    }

    func hello(_ hello: Hello) async throws -> Welcome {
        let session = self.session
        return try await withTimeout(seconds: 3) { try await session.request(hello) }
    }

    func listServers() async throws -> [RemoteServer] {
        let registry = self.registry
        return try await withTimeout(seconds: 3) { try await registry.request(ListServers()) }.servers
    }

    func heartbeats() async -> AsyncStream<Heartbeat> {
        session.events
    }

    func registryChanges() async -> AsyncStream<[RemoteServer]> {
        let source = registry.events
        return AsyncStream { continuation in
            let task = Task {
                for await change in source {
                    continuation.yield(change.servers)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func waitUntilDisconnected() async {
        for await event in connection.connectionEvents {
            if case .disconnected = event { return }
        }
    }

    func close() async {
        await connection.disconnect()
    }
}
