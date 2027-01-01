import Foundation
import LnxClient
import Observation
import UnisonClient

// LNX サーバ `:12730` の `"rack"` チャネル定義（crates/lnx-server/schemas/lnx.kdl が正）。

struct RackChannel: StreamChannelMeta {
    static let name = "rack"
    typealias Event = RackWireEventEnvelope
}

struct RackWireEventEnvelope: Decodable, Sendable {
    var kind: String
    var snapshot: Snapshot
}

struct GetRackSnapshotRequest: UnisonRequest, Sendable {
    static let method = "GetSnapshot"
    typealias Response = RackSnapshotResponse
}

struct RackSnapshotResponse: Decodable, Sendable {
    var snapshot: Snapshot
}

struct RackActionResponse: Decodable, Sendable {
    var ok: Bool
    var errorCode: String?
    var error: String?
    var snapshot: Snapshot

    enum CodingKeys: String, CodingKey {
        case ok
        case errorCode = "error_code"
        case error
        case snapshot
    }
}

struct RackAssignGearRequest: UnisonRequest, Sendable {
    static let method = "AssignGear"
    typealias Response = RackActionResponse

    var gearID: String
    var clientID: String?
    var expectedRevision: UInt64
    var takeover: Bool

    enum CodingKeys: String, CodingKey {
        case gearID = "gear_id"
        case clientID = "client_id"
        case expectedRevision = "expected_revision"
        case takeover
    }
}

struct RackSelectProfileRequest: UnisonRequest, Sendable {
    static let method = "SelectRackProfile"
    typealias Response = RackActionResponse

    var name: String
}

struct RackSaveProfileRequest: UnisonRequest, Sendable {
    static let method = "SaveRackProfile"
    typealias Response = RackActionResponse

    var name: String
}

struct RackDeleteProfileRequest: UnisonRequest, Sendable {
    static let method = "DeleteRackProfile"
    typealias Response = RackActionResponse

    var name: String
}

struct RackReorderRequest: UnisonRequest, Sendable {
    static let method = "ReorderRack"
    typealias Response = RackActionResponse

    var gearIDs: [String]

    enum CodingKeys: String, CodingKey {
        case gearIDs = "gear_ids"
    }
}

struct RackUpdateMetaRequest: UnisonRequest, Sendable {
    static let method = "UpdateGearMeta"
    typealias Response = RackActionResponse

    var gearID: String
    var maker: String
    var model: String
    var kind: String
    var capabilities: [String]

    enum CodingKeys: String, CodingKey {
        case gearID = "gear_id"
        case maker
        case model
        case kind
        case capabilities
    }
}

struct RackForgetGearRequest: UnisonRequest, Sendable {
    static let method = "ForgetGear"
    typealias Response = RackActionResponse

    var gearID: String

    enum CodingKeys: String, CodingKey {
        case gearID = "gear_id"
    }
}

struct RackForgetClientRequest: UnisonRequest, Sendable {
    static let method = "ForgetClient"
    typealias Response = RackActionResponse

    var clientID: String

    enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
    }
}

struct CompanionTakeoverPrompt: Sendable, Equatable {
    var gearID: String
    var gearName: String
    var currentOwner: String
    var targetClientID: String?
    var expectedRevision: UInt64
}

actor UnisonRackBridge {
    private var connection: Connection?
    private var channel: StreamChannel<RackChannel>?
    private var eventTask: Task<Void, Never>?
    private var disconnectWatchTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    nonisolated static func shouldDisconnectAfterFailure(
        requestGeneration: UInt64,
        currentGeneration: UInt64
    ) -> Bool {
        requestGeneration == currentGeneration
    }

    var isConnected: Bool { channel != nil }

    func connect(
        target: LinkTarget,
        access: LinkAccess,
        onEvent: @escaping @Sendable (RackWireEventEnvelope) -> Void,
        onDisconnected: @escaping @Sendable () -> Void
    ) async throws {
        await disconnect()
        let attemptGen = self.generation
        let conn = try await access.connect(to: target, seconds: 4)
        guard self.generation == attemptGen, !Task.isCancelled else {
            await conn.disconnect()
            throw CancellationError()
        }
        do {
            let ch = try await withTimeout(seconds: 3) {
                try await conn.openChannel(RackChannel())
            }
            guard self.generation == attemptGen, !Task.isCancelled else {
                await conn.disconnect()
                throw CancellationError()
            }
            self.generation &+= 1
            let gen = self.generation
            self.connection = conn
            self.channel = ch
            let events = ch.events
            self.eventTask = Task { [weak self] in
                for await ev in events {
                    onEvent(ev)
                }
                await self?.markDisconnected(generation: gen, onDisconnected: onDisconnected)
            }
            self.disconnectWatchTask = Task { [weak self] in
                for await ev in conn.connectionEvents {
                    if case .disconnected = ev {
                        await self?.markDisconnected(generation: gen, onDisconnected: onDisconnected)
                        return
                    }
                }
            }
        } catch {
            await conn.disconnect()
            throw error
        }
    }

    private func markDisconnected(
        generation gen: UInt64,
        onDisconnected: @escaping @Sendable () -> Void
    ) async {
        guard self.generation == gen else { return }
        await disconnect()
        onDisconnected()
    }

    private func sendAction<R: UnisonRequest & Sendable>(_ request: R) async throws -> RackActionResponse
    where R.Response == RackActionResponse {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        let gen = self.generation
        do {
            return try await withTimeout(seconds: 4) {
                try await channel.request(request)
            }
        } catch {
            if Self.shouldDisconnectAfterFailure(requestGeneration: gen, currentGeneration: self.generation) {
                await disconnect()
            }
            throw error
        }
    }

    func getSnapshot() async throws -> Snapshot {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        let gen = self.generation
        do {
            let res = try await withTimeout(seconds: 3) {
                try await channel.request(GetRackSnapshotRequest())
            }
            return res.snapshot
        } catch {
            if Self.shouldDisconnectAfterFailure(requestGeneration: gen, currentGeneration: self.generation) {
                await disconnect()
            }
            throw error
        }
    }

    func assignGear(
        gearID: String,
        clientID: String?,
        expectedRevision: UInt64,
        takeover: Bool
    ) async throws -> RackActionResponse {
        try await sendAction(
            RackAssignGearRequest(
                gearID: gearID,
                clientID: clientID,
                expectedRevision: expectedRevision,
                takeover: takeover
            )
        )
    }

    func selectRackProfile(name: String) async throws -> RackActionResponse {
        try await sendAction(RackSelectProfileRequest(name: name))
    }

    func saveRackProfile(name: String) async throws -> RackActionResponse {
        try await sendAction(RackSaveProfileRequest(name: name))
    }

    func deleteRackProfile(name: String) async throws -> RackActionResponse {
        try await sendAction(RackDeleteProfileRequest(name: name))
    }

    func reorderRack(gearIDs: [String]) async throws -> RackActionResponse {
        try await sendAction(RackReorderRequest(gearIDs: gearIDs))
    }

    func updateGearMeta(
        gearID: String,
        maker: String,
        model: String,
        kind: String,
        capabilities: [String]
    ) async throws -> RackActionResponse {
        try await sendAction(
            RackUpdateMetaRequest(
                gearID: gearID,
                maker: maker,
                model: model,
                kind: kind,
                capabilities: capabilities
            )
        )
    }

    func forgetGear(gearID: String) async throws -> RackActionResponse {
        try await sendAction(RackForgetGearRequest(gearID: gearID))
    }

    func forgetClient(clientID: String) async throws -> RackActionResponse {
        try await sendAction(RackForgetClientRequest(clientID: clientID))
    }

    func disconnect() async {
        generation &+= 1
        eventTask?.cancel()
        eventTask = nil
        disconnectWatchTask?.cancel()
        disconnectWatchTask = nil
        channel = nil
        if let conn = connection {
            connection = nil
            await conn.disconnect()
        }
    }
}

/// iOS / iPadOS 接続後 1st View（`LnxHomeView`）向けの Rack 同期・操作モデル
@MainActor
@Observable
final class RackSessionModel {
    private(set) var gearRows: [GearRow] = []
    private(set) var clients: [ClientEntry] = []
    private(set) var rackView = RackView()
    private(set) var gearSummary = GearSummary(present: 0, releasingStuck: 0, errors: 0)
    private(set) var pendingTakeover: CompanionTakeoverPrompt?
    private(set) var lastError: String?
    private(set) var isSynced = false
    private(set) var channelUnsupported = false

    private let bridge = UnisonRackBridge()
    private let pins: any PinStore
    private var watchTask: Task<Void, Never>?
    private var sessionGeneration: UInt64 = 0

    init(pins: any PinStore = CachedPinStore.shared) {
        self.pins = pins
    }

    func start(target: LinkTarget?) {
        watchTask?.cancel()
        watchTask = nil
        sessionGeneration &+= 1
        let gen = sessionGeneration
        isSynced = false
        channelUnsupported = false
        lastError = nil
        pendingTakeover = nil

        watchTask = Task { [weak self] in
            guard let self else { return }
            await self.bridge.disconnect()
            guard !Task.isCancelled, self.sessionGeneration == gen else { return }
            await self.connectionLoop(target: target, sessionGen: gen)
        }
    }

    func stop() {
        sessionGeneration &+= 1
        let stopGen = sessionGeneration
        watchTask?.cancel()
        watchTask = nil
        isSynced = false
        let bridge = self.bridge
        Task { @MainActor [weak self] in
            guard self == nil || self?.sessionGeneration == stopGen else { return }
            await bridge.disconnect()
        }
    }

    private func connectionLoop(target: LinkTarget?, sessionGen: UInt64) async {
        while !Task.isCancelled, self.sessionGeneration == sessionGen {
            if !(await bridge.isConnected),
               let target,
               case .connect(let access) = LinkTrust.decide(for: target, pins: pins)
            {
                do {
                    try await bridge.connect(
                        target: target,
                        access: access,
                        onEvent: { [weak self] env in
                            Task { @MainActor in
                                guard let self, self.sessionGeneration == sessionGen else { return }
                                if env.kind == "state_changed" {
                                    self.acceptSnapshot(env.snapshot)
                                }
                            }
                        },
                        onDisconnected: { [weak self] in
                            Task { @MainActor in
                                guard let self, self.sessionGeneration == sessionGen else { return }
                                self.isSynced = false
                            }
                        }
                    )
                    guard !Task.isCancelled, self.sessionGeneration == sessionGen else {
                        if self.sessionGeneration == sessionGen {
                            await bridge.disconnect()
                        }
                        return
                    }
                    let snap = try await bridge.getSnapshot()
                    guard !Task.isCancelled, self.sessionGeneration == sessionGen else {
                        if self.sessionGeneration == sessionGen {
                            await bridge.disconnect()
                        }
                        return
                    }
                    channelUnsupported = false
                    acceptSnapshot(snap)
                } catch UnisonError.channelRejected {
                    guard self.sessionGeneration == sessionGen else { return }
                    channelUnsupported = true
                    isSynced = false
                    await bridge.disconnect()
                    try? await Task.sleep(for: .seconds(5))
                    continue
                } catch {
                    guard self.sessionGeneration == sessionGen else { return }
                    isSynced = false
                    await bridge.disconnect()
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
        if self.sessionGeneration == sessionGen {
            await bridge.disconnect()
        }
    }

    private func acceptSnapshot(_ snapshot: Snapshot) {
        let projected = GearSnapshotProjector.project(snapshot)
        gearRows = projected.rows
        gearSummary = projected.summary
        clients = snapshot.clients ?? []
        rackView = snapshot.rack ?? RackView()
        isSynced = true
    }

    // MARK: - Rack & Cross-App Routing Mutations

    func assignGear(_ row: GearRow, to targetClientID: String?, takeover: Bool = false) async {
        do {
            let res = try await bridge.assignGear(
                gearID: row.id,
                clientID: targetClientID,
                expectedRevision: row.revision,
                takeover: takeover
            )
            acceptSnapshot(res.snapshot)
            if res.ok {
                pendingTakeover = nil
                lastError = nil
            } else if res.errorCode == "conflict", !takeover {
                pendingTakeover = CompanionTakeoverPrompt(
                    gearID: row.id,
                    gearName: row.name,
                    currentOwner: row.holder == "—" ? row.assignment : row.holder,
                    targetClientID: targetClientID,
                    expectedRevision: row.revision
                )
                lastError = nil
            } else {
                lastError = res.error ?? res.errorCode ?? "Request failed"
            }
        } catch {
            if !(await bridge.isConnected) {
                isSynced = false
            }
            lastError = error.localizedDescription
        }
    }

    func confirmPendingTakeover() async {
        guard let prompt = pendingTakeover else { return }
        let rev = gearRows.first(where: { $0.id == prompt.gearID })?.revision ?? prompt.expectedRevision
        do {
            let res = try await bridge.assignGear(
                gearID: prompt.gearID,
                clientID: prompt.targetClientID,
                expectedRevision: rev,
                takeover: true
            )
            acceptSnapshot(res.snapshot)
            pendingTakeover = nil
            lastError = res.ok ? nil : (res.error ?? res.errorCode)
        } catch {
            if !(await bridge.isConnected) {
                isSynced = false
            }
            lastError = error.localizedDescription
        }
    }

    func cancelPendingTakeover() {
        pendingTakeover = nil
    }

    func selectRackProfile(_ name: String) async {
        await perform { try await self.bridge.selectRackProfile(name: name) }
    }

    func saveRackProfile(_ name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await perform { try await self.bridge.saveRackProfile(name: trimmed) }
    }

    func deleteRackProfile(_ name: String) async {
        await perform { try await self.bridge.deleteRackProfile(name: name) }
    }

    func moveGearInRack(gearID: String, delta: Int, currentOrder: [String]) async {
        var order = currentOrder
        guard let idx = order.firstIndex(of: gearID) else { return }
        let next = min(max(0, idx + delta), max(0, order.count - 1))
        guard next != idx else { return }
        order.swapAt(idx, next)
        await perform { try await self.bridge.reorderRack(gearIDs: order) }
    }

    func updateGearMeta(
        gearID: String,
        maker: String,
        model: String,
        kind: String,
        capabilities: [String]
    ) async {
        await perform {
            try await self.bridge.updateGearMeta(
                gearID: gearID,
                maker: maker,
                model: model,
                kind: kind,
                capabilities: capabilities
            )
        }
    }

    func forgetGear(_ gearID: String) async {
        await perform { try await self.bridge.forgetGear(gearID: gearID) }
    }

    func forgetClient(_ clientID: String) async {
        await perform { try await self.bridge.forgetClient(clientID: clientID) }
    }

    private func perform(_ op: () async throws -> RackActionResponse) async {
        do {
            let res = try await op()
            acceptSnapshot(res.snapshot)
            lastError = res.ok ? nil : (res.error ?? res.errorCode ?? "Request failed")
        } catch {
            if !(await bridge.isConnected) {
                isSynced = false
            }
            lastError = error.localizedDescription
        }
    }
}
