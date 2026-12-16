#if os(macOS)
import Foundation
import LnxClient
import Observation

struct CockpitTakeoverPrompt: Sendable, Equatable {
    var gearID: String
    var gearName: String
    var currentOwner: String
    var targetClientID: String?
    var expectedRevision: UInt64
}

/// 同梱した lnx-server の出し入れ。実物は BundledServer（SMAppService + launchctl）、テストは偽物
@MainActor
protocol ServerResidency {
    func currentRegistration() -> Registration
    /// server:install（tasks/_lib/agent.rb）の plist が ~/Library/LaunchAgents にあるか
    func legacyInstalled() -> Bool
    func register() throws
    func unregister() async throws
    /// launchd に載っていなければ nil
    func job() async -> LaunchdJob?
    /// 12730 / 12731 で待ち受けているプロセス（常駐自身も含む）
    func listeners() async -> [PortListener]
}

/// メニューの操作が断られた理由
enum ServerMenuError: LocalizedError {
    case legacyInstalled
    case portTaken(PortListener)

    var errorDescription: String? {
        switch self {
        case .legacyInstalled:
            "A LaunchAgent from `server:install` is installed. Run `mise run server:uninstall` first."
        case .portTaken(let holder):
            "\(holder.command) (pid \(holder.pid)) is holding port \(LnxDefaults.port) / \(LnxDefaults.localPort). Stop it before starting."
        }
    }
}

/// メニューバーの lnx サーバ。開始 = 登録、停止 = 登録の解除（ログイン時にも立ち上がらない）、
/// 再起動 = 解除 → 前のプロセスが消えるのを待つ → 登録
@MainActor
@Observable
final class ServerMenuModel {
    static let reapChecks = 20
    static let reapInterval: Duration = .milliseconds(250)

    private(set) var phase: ServerPhase = .off
    private(set) var lastError: String?
    private(set) var busy = false
    private(set) var gearRows: [GearRow] = []
    private(set) var clients: [ClientEntry] = []
    private(set) var rackView = RackView()
    private(set) var pendingTakeover: CockpitTakeoverPrompt?
    private(set) var gearSummary = GearSummary(present: 0, releasingStuck: 0, errors: 0)
    private(set) var gearServiceVersion: String?
    private(set) var gearServiceExecutable: String?
    private(set) var pendingServiceUpdateHolders: [String] = []
    private(set) var tracing = GearTrace.isOn()

    let bundledVersion: String?
    let bundledExecutable: String

    @ObservationIgnored private let residency: any ServerResidency
    @ObservationIgnored private let gearProbe: any GearProbing
    @ObservationIgnored private let pause: @MainActor (Duration) async -> Void
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var refreshGeneration: UInt64 = 0
    @ObservationIgnored private var triedServiceUpdateVersion: String?

    init(
        residency: any ServerResidency,
        gearProbe: any GearProbing = NoopGearProbe(),
        bundledVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        bundledExecutable: String = Bundle.main.bundleURL.appending(path: "Contents/MacOS/lnx-server").resolvingSymlinksInPath().path,
        pause: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.residency = residency
        self.gearProbe = gearProbe
        self.bundledVersion = bundledVersion
        self.bundledExecutable = bundledExecutable
        self.pause = pause
    }

    var gearSummaryLine: String? {
        gearSummaryLine(in: .ja)
    }

    func gearSummaryLine(in lang: AppLanguage) -> String? {
        guard phase.isRunning else { return nil }
        switch lang {
        case .ja:
            var parts = ["Gear: \(gearSummary.present) 台接続"]
            if gearSummary.errors > 0 { parts.append("エラー \(gearSummary.errors) 件") }
            if gearSummary.releasingStuck > 0 { parts.append("引き継ぎ待ち \(gearSummary.releasingStuck) 件") }
            return parts.joined(separator: " / ")
        case .en:
            var parts = ["Gear: \(gearSummary.present) connected"]
            if gearSummary.errors > 0 { parts.append("\(gearSummary.errors) error(s)") }
            if gearSummary.releasingStuck > 0 { parts.append("\(gearSummary.releasingStuck) stalled") }
            return parts.joined(separator: " / ")
        case .de:
            var parts = ["Gear: \(gearSummary.present) verbunden"]
            if gearSummary.errors > 0 { parts.append("\(gearSummary.errors) Fehler") }
            if gearSummary.releasingStuck > 0 { parts.append("\(gearSummary.releasingStuck) hängend") }
            return parts.joined(separator: " / ")
        }
    }

    func startTrace() {
        do {
            try GearTrace.start()
            tracing = GearTrace.isOn()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stopTrace() {
        do {
            try GearTrace.stop()
            tracing = GearTrace.isOn()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func closeProbe() async {
        await gearProbe.close()
    }

    func startWatching(every interval: Duration = .seconds(2)) {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                if self?.busy == false {
                    await self?.refresh()
                }
                try? await Task.sleep(for: interval)
            }
        }
    }

    func refresh() async {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        var job = await residency.job()
        let registration = residency.currentRegistration()
        let running = registration == .enabled && job?.isRunning == true
        let listeners = running ? [] : await residency.listeners()
        job = await rereadIfForeign(listeners, job: job)
        let nextPhase = ServerPhase.resolve(
            registration: registration,
            job: job,
            legacyInstalled: residency.legacyInstalled(),
            listeners: listeners
        )
        let probed: GearProbeResult?
        if nextPhase.isRunning {
            probed = await gearProbe.probe()
        } else {
            await gearProbe.close()
            probed = nil
        }
        guard generation == refreshGeneration else { return }
        phase = nextPhase
        tracing = GearTrace.isOn()
        if let probed {
            gearRows = gearStatusRows(probed.gears)
            clients = probed.clients
            rackView = probed.rack
            gearSummary = probed.summary
            gearServiceVersion = probed.serviceVersion
            let normalizedExec = probed.serviceExecutable.map {
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
            }
            gearServiceExecutable = normalizedExec
            let holders: [String] = probed.gears
                .filter { $0.held && !$0.heldByMe }
                .map { gear in
                    for candidate in [gear.assignedTo, gear.name, gear.id] {
                        if let candidate, !candidate.isEmpty,
                           !["—", "なし", "この画面", "？"].contains(candidate) {
                            return candidate
                        }
                    }
                    return "解放中"
                }
            let decision = bundledServiceUpdate(
                phase: nextPhase,
                runningVersion: probed.serviceVersion,
                runningExecutable: normalizedExec,
                bundledVersion: bundledVersion,
                bundledExecutable: bundledExecutable,
                activeHolders: holders,
                triedVersion: triedServiceUpdateVersion
            )
            switch decision {
            case .none:
                pendingServiceUpdateHolders = []
            case .waitForQuiet(let waiting):
                pendingServiceUpdateHolders = waiting
            case .restartNow where !busy:
                pendingServiceUpdateHolders = []
                triedServiceUpdateVersion = bundledVersion
                await restart()
            case .restartNow:
                pendingServiceUpdateHolders = []
            }
        } else {
            gearRows = []
            clients = []
            rackView = RackView()
            pendingTakeover = nil
            gearSummary = GearSummary(present: 0, releasingStuck: 0, errors: 0)
            gearServiceVersion = nil
            gearServiceExecutable = nil
            pendingServiceUpdateHolders = []
        }
    }

    func start() async {
        await perform {
            try self.refuseLegacy()
            try await self.refusePortTaken()
            if self.residency.currentRegistration() == .enabled {
                try await self.reRegister()
            } else {
                try self.residency.register()
            }
        }
    }

    func stop() async {
        await perform { try await self.residency.unregister() }
    }

    func restart() async {
        await perform {
            try self.refuseLegacy()
            try await self.refusePortTaken()
            try await self.reRegister()
        }
    }

    // MARK: - Rack & Cross-App Routing Actions

    func assignGear(_ row: GearRow, to targetClientID: String?, takeover: Bool = false) async {
        do {
            try await gearProbe.assignGear(
                gearID: row.id,
                clientID: targetClientID,
                expectedRevision: row.revision,
                takeover: takeover
            )
            pendingTakeover = nil
            lastError = nil
            await refresh()
        } catch let remote as ProtocolFailure where remote.code == "conflict" && !takeover {
            pendingTakeover = CockpitTakeoverPrompt(
                gearID: row.id,
                gearName: row.name,
                currentOwner: row.holder == "—" ? row.assignment : row.holder,
                targetClientID: targetClientID,
                expectedRevision: row.revision
            )
        } catch {
            lastError = error.localizedDescription
            await refresh()
        }
    }

    func confirmPendingTakeover() async {
        guard let prompt = pendingTakeover else { return }
        let rev = gearRows.first(where: { $0.id == prompt.gearID })?.revision ?? prompt.expectedRevision
        do {
            try await gearProbe.assignGear(
                gearID: prompt.gearID,
                clientID: prompt.targetClientID,
                expectedRevision: rev,
                takeover: true
            )
            pendingTakeover = nil
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
    }

    func cancelPendingTakeover() {
        pendingTakeover = nil
    }

    func forgetGear(_ gearID: String) async {
        await mutateRack {
            try await self.gearProbe.forgetGear(gearID: gearID)
        }
    }

    func forgetClient(_ clientID: String) async {
        await mutateRack {
            try await self.gearProbe.forgetClient(clientID: clientID)
        }
    }

    func updateGearMeta(gearID: String, maker: String, model: String, kind: String, capabilities: [String]) async {
        await mutateRack {
            try await self.gearProbe.updateGearMeta(
                gearID: gearID,
                maker: maker,
                model: model,
                kind: kind,
                capabilities: capabilities
            )
        }
    }

    func moveGearInRack(gearID: String, delta: Int, currentOrder: [String]) async {
        var order = currentOrder
        guard let idx = order.firstIndex(of: gearID) else { return }
        let next = min(max(0, idx + delta), max(0, order.count - 1))
        guard next != idx else { return }
        order.swapAt(idx, next)
        await mutateRack {
            try await self.gearProbe.reorderRack(gearIDs: order)
        }
    }

    func saveRackProfile(_ name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await mutateRack {
            try await self.gearProbe.saveRackProfile(name: trimmed)
        }
    }

    func selectRackProfile(_ name: String) async {
        await mutateRack {
            try await self.gearProbe.selectRackProfile(name: name)
        }
    }

    func deleteRackProfile(_ name: String) async {
        await mutateRack {
            try await self.gearProbe.deleteRackProfile(name: name)
        }
    }

    private func mutateRack(_ op: @MainActor () async throws -> Void) async {
        do {
            try await op()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
    }

    private func refuseLegacy() throws {
        if residency.legacyInstalled() { throw ServerMenuError.legacyInstalled }
    }

    private func refusePortTaken() async throws {
        let listeners = await residency.listeners()
        let job = await rereadIfForeign(listeners, job: await residency.job())
        if let holder = PortListener.foreign(in: listeners, job: job) {
            throw ServerMenuError.portTaken(holder)
        }
    }

    private func rereadIfForeign(_ listeners: [PortListener], job: LaunchdJob?) async -> LaunchdJob? {
        PortListener.foreign(in: listeners, job: job) == nil ? job : await residency.job()
    }

    private func reRegister() async throws {
        try? await residency.unregister()
        for check in 1...Self.reapChecks {
            guard let job = await residency.job(), job.isRunning else { break }
            if check < Self.reapChecks { await pause(Self.reapInterval) }
        }
        try residency.register()
    }

    private func perform(_ action: @MainActor () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        refreshGeneration &+= 1
        do {
            try await action()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
        busy = false
    }
}
#endif
