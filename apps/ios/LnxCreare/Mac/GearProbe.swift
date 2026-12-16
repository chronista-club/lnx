#if os(macOS)
import Foundation
import LnxClient

struct GearSummary: Sendable, Equatable {
    var present: Int
    var releasingStuck: Int
    var errors: Int
}

struct GearProbeResult: Sendable, Equatable {
    var connected: Bool
    var serviceVersion: String?
    var serviceExecutable: String?
    var summary: GearSummary
    var gears: [GearFacts]
    var clients: [ClientEntry]
    var rack: RackView

    init(
        connected: Bool,
        serviceVersion: String?,
        serviceExecutable: String?,
        summary: GearSummary,
        gears: [GearFacts],
        clients: [ClientEntry] = [],
        rack: RackView = RackView()
    ) {
        self.connected = connected
        self.serviceVersion = serviceVersion
        self.serviceExecutable = serviceExecutable
        self.summary = summary
        self.gears = gears
        self.clients = clients
        self.rack = rack
    }

    static let empty = GearProbeResult(
        connected: false,
        serviceVersion: nil,
        serviceExecutable: nil,
        summary: GearSummary(present: 0, releasingStuck: 0, errors: 0),
        gears: []
    )
}

protocol GearProbing: Sendable {
    func probe() async -> GearProbeResult
    func close() async
    func assignGear(gearID: String, clientID: String?, expectedRevision: UInt64, takeover: Bool) async throws
    func forgetGear(gearID: String) async throws
    func forgetClient(clientID: String) async throws
    func updateGearMeta(gearID: String, maker: String, model: String, kind: String, capabilities: [String]) async throws
    func reorderRack(gearIDs: [String]) async throws
    func saveRackProfile(name: String) async throws
    func selectRackProfile(name: String) async throws
    func deleteRackProfile(name: String) async throws
}

extension GearProbing {
    func assignGear(gearID: String, clientID: String?, expectedRevision: UInt64, takeover: Bool) async throws {}
    func forgetGear(gearID: String) async throws {}
    func forgetClient(clientID: String) async throws {}
    func updateGearMeta(gearID: String, maker: String, model: String, kind: String, capabilities: [String]) async throws {}
    func reorderRack(gearIDs: [String]) async throws {}
    func saveRackProfile(name: String) async throws {}
    func selectRackProfile(name: String) async throws {}
    func deleteRackProfile(name: String) async throws {}
}

/// テスト用の何もしない probe
struct NoopGearProbe: GearProbing {
    func probe() async -> GearProbeResult { .empty }
    func close() async {}
}

/// lnx-server の endpoint.json を読んで gear channel に接続し、観察専用で Snapshot を引く。
/// close() で現在の接続を閉じても、後にサーバが立ち上がれば probe() で再接続できる。
actor GearProbe: GearProbing {
    private var releasingSince: [String: Date] = [:]
    private var client: Client?
    private var connecting: Task<(Client, Snapshot), Error>?
    let stuckAfter: TimeInterval = 5

    func close() async {
        connecting?.cancel()
        connecting = nil
        releasingSince.removeAll()
        await drop()
    }

    private func drop(only: Client? = nil) async {
        if only == nil {
            connecting?.cancel()
            connecting = nil
        }
        releasingSince.removeAll()
        guard let stale = client, only == nil || only === stale else { return }
        client = nil
        await stale.close()
    }

    private func connect(_ url: URL) async throws -> (Client, Snapshot) {
        let task = connecting ?? Task {
            try await Client.connect(
                endpointURL: url,
                clientID: "tech.anycreative.lnx.mac",
                displayName: AppInfo.name,
                nativeMIDI: false
            )
        }
        connecting = task
        defer { if connecting == task { connecting = nil } }
        let (connected, first) = try await task.value
        if Task.isCancelled {
            await connected.close()
            throw CancellationError()
        }
        if client == nil {
            client = connected
        } else if client !== connected {
            await connected.close()
        }
        return (client ?? connected, first)
    }

    func probe() async -> GearProbeResult {
        let url = Client.defaultEndpointURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            await drop()
            return .empty
        }
        let using = client
        do {
            let snapshot: Snapshot
            if let client {
                snapshot = try await client.snapshot()
            } else {
                snapshot = try await connect(url).1
            }
            let now = Date()
            let summary = summarize(snapshot, now: now)
            return GearProbeResult(
                connected: true,
                serviceVersion: snapshot.service?.version,
                serviceExecutable: snapshot.service?.executable,
                summary: summary,
                gears: facts(snapshot, now: now),
                clients: snapshot.clients ?? [],
                rack: snapshot.rack ?? RackView()
            )
        } catch {
            if let using { await drop(only: using) }
            return .empty
        }
    }

    private func activeClient() async throws -> Client {
        if let client { return client }
        let url = Client.defaultEndpointURL
        return try await connect(url).0
    }

    func assignGear(gearID: String, clientID: String?, expectedRevision: UInt64, takeover: Bool) async throws {
        let c = try await activeClient()
        _ = try await c.assignGear(gearID: gearID, clientID: clientID, expectedRevision: expectedRevision, takeover: takeover)
    }

    func forgetGear(gearID: String) async throws {
        let c = try await activeClient()
        _ = try await c.forgetGear(gearID: gearID)
    }

    func forgetClient(clientID: String) async throws {
        let c = try await activeClient()
        _ = try await c.forgetClient(clientID: clientID)
    }

    func updateGearMeta(gearID: String, maker: String, model: String, kind: String, capabilities: [String]) async throws {
        let c = try await activeClient()
        _ = try await c.updateGearMeta(gearID: gearID, maker: maker, model: model, kind: kind, capabilities: capabilities)
    }

    func reorderRack(gearIDs: [String]) async throws {
        let c = try await activeClient()
        _ = try await c.reorderRack(gearIDs: gearIDs)
    }

    func saveRackProfile(name: String) async throws {
        let c = try await activeClient()
        _ = try await c.saveRackProfile(name: name)
    }

    func selectRackProfile(name: String) async throws {
        let c = try await activeClient()
        _ = try await c.selectRackProfile(name: name)
    }

    func deleteRackProfile(name: String) async throws {
        let c = try await activeClient()
        _ = try await c.deleteRackProfile(name: name)
    }

    private func gearAssetDir() -> URL {
        LnxPaths.serverStateDirectory().appending(path: "gear")
    }

    private func hasAsset(_ id: String) -> Bool {
        let dir = gearAssetDir()
        let dist = dir.appending(path: "\(id).usdz")
        if FileManager.default.fileExists(atPath: dist.path) { return true }
        if Bundle.main.url(forResource: id, withExtension: "usdz") != nil { return true }
        if FileManager.default.fileExists(atPath: dir.path) {
            return false
        }
        return GearCatalog.entry(for: id)?.hasModel3D ?? false
    }

    private func makerModel(_ id: String) -> (String?, String?) {
        let url = gearAssetDir().appending(path: "\(id).json")
        if let data = try? Data(contentsOf: url),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            let mm = makerAndModel(fromGearJSON: json)
            if mm.0 != nil || mm.1 != nil { return mm }
        }
        if let entry = GearCatalog.entry(for: id) {
            return (entry.maker, entry.model)
        }
        return (nil, nil)
    }

    private func facts(_ snapshot: Snapshot, now: Date) -> [GearFacts] {
        snapshot.gears.map { g in
            let stuck = g.phase == "releasing"
                && releasingSince[g.gearID].map { now.timeIntervalSince($0) > stuckAfter } == true
            let fallbackMM = makerModel(g.assetID ?? g.profileID)
            let wireMaker = g.maker.flatMap { $0.isEmpty ? nil : $0 }
            let wireModel = g.model.flatMap { $0.isEmpty ? nil : $0 }
            let catalogEntry = GearCatalog.entry(for: g.assetID ?? g.profileID)
            return GearFacts(
                id: g.gearID,
                name: g.name,
                present: g.present,
                assignedTo: g.assignment.clientID,
                revision: g.assignment.revision,
                held: g.lease != nil,
                heldByMe: g.lease?.sessionID == snapshot.sessionID,
                phase: g.phase,
                releasingTo: g.releasingTo,
                error: g.error,
                releasingStuck: stuck,
                hasGearAsset: hasAsset(g.assetID ?? g.profileID),
                maker: wireMaker ?? fallbackMM.0,
                model: wireModel ?? fallbackMM.1,
                configuring: g.configuring ?? false,
                currentSetup: g.currentSetup,
                configError: g.configError,
                kind: g.kind ?? catalogEntry?.kind ?? "custom",
                capabilities: g.capabilities ?? catalogEntry?.capabilities ?? [],
                usbID: g.usbID,
                serial: g.serial,
                firmware: g.firmware,
                midiCiPe: g.midiCiPE ?? false,
                lastMidiSummary: g.lastMIDISummary
            )
        }
    }

    private func summarize(_ snapshot: Snapshot, now: Date) -> GearSummary {
        var stuck = 0
        var errors = 0
        var present = 0
        var seen: Set<String> = []
        for g in snapshot.gears {
            if g.present { present += 1 }
            if g.error != nil || g.configError != nil { errors += 1 }
            if g.phase == "releasing" {
                seen.insert(g.gearID)
                let since = releasingSince[g.gearID] ?? now
                releasingSince[g.gearID] = since
                if now.timeIntervalSince(since) > stuckAfter { stuck += 1 }
            }
        }
        releasingSince = releasingSince.filter { seen.contains($0.key) }
        return GearSummary(present: present, releasingStuck: stuck, errors: errors)
    }
}
#endif
