import Foundation
import Observation
import UnisonClient

actor UnisonFieldBridge {
    private var connection: Connection?
    private var channel: StreamChannel<FieldChannel>?
    private var eventTask: Task<Void, Never>?
    private var disconnectWatchTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    func connect(
        target: LinkTarget,
        trust: TrustPolicy,
        onEvent: @escaping @Sendable (FieldWireEventEnvelope) -> Void,
        onDisconnected: @escaping @Sendable () -> Void
    ) async throws {
        await disconnect()
        let attemptGen = self.generation
        let conn = try await withTimeout(seconds: 4, onLateSuccess: { await $0.disconnect() }) {
            try await UnisonClient.connect(to: target.unisonEndpoint, trust: trust)
        }
        guard self.generation == attemptGen, !Task.isCancelled else {
            await conn.disconnect()
            throw CancellationError()
        }
        do {
            let ch = try await withTimeout(seconds: 3) {
                try await conn.openChannel(FieldChannel())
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

    var isConnected: Bool { channel != nil }

    private func markDisconnected(
        generation gen: UInt64,
        onDisconnected: @escaping @Sendable () -> Void
    ) async {
        guard self.generation == gen else { return }
        await disconnect()
        onDisconnected()
    }

    func getState() async throws -> FieldViewSnapshot {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        do {
            let res = try await withTimeout(seconds: 3) {
                try await channel.request(GetFieldStateRequest())
            }
            return res.snapshot
        } catch {
            await disconnect()
            throw error
        }
    }

    func switchTarget(target: String, endpoint: String? = nil) async throws -> FieldActionResponse {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        do {
            return try await withTimeout(seconds: 5) {
                try await channel.request(SwitchFieldTargetRequest(target: target, endpoint: endpoint))
            }
        } catch {
            await disconnect()
            throw error
        }
    }

    func setSlot(slot: String, value: FieldJSONValue) async throws -> FieldActionResponse {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        do {
            return try await withTimeout(seconds: 4) {
                try await channel.request(SetFieldSlotRequest(slot: slot, value: value))
            }
        } catch {
            await disconnect()
            throw error
        }
    }

    func controlDaemon(action: String) async throws -> FieldActionResponse {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        do {
            return try await withTimeout(seconds: 8) {
                try await channel.request(ControlFieldDaemonRequest(action: action))
            }
        } catch {
            await disconnect()
            throw error
        }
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

/// `Lnx Create`（Mac / iPad / iPhone 共通）の `club-field` SSOT コックピット状態モデル
@MainActor
@Observable
final class FieldSessionModel {
    private(set) var snapshot: FieldViewSnapshot = .empty()
    private(set) var linkConnected = false
    private(set) var isBusy = false
    private(set) var bannerError: String?
    private(set) var lastActionSummary: String?

    private let bridge = UnisonFieldBridge()
    private let pins: any PinStore
    private var watchTask: Task<Void, Never>?
    private var sessionGeneration: UInt64 = 0
    private var localCueFloor: UInt64 = 0

    init(pins: any PinStore = CachedPinStore.shared) {
        self.pins = pins
    }

    var isFieldReady: Bool {
        linkConnected && snapshot.connected
    }

    var ssot: FieldSSOTProjection {
        FieldSSOTProjection.extract(from: snapshot.slots)
    }

    var sortedSlots: [(key: String, slot: FieldSlotView)] {
        snapshot.slots
            .map { ($0.key, $0.value) }
            .sorted { $0.key < $1.key }
    }

    func start(target: LinkTarget?, initialFieldName: String? = nil) {
        watchTask?.cancel()
        watchTask = nil
        linkConnected = false
        sessionGeneration &+= 1
        let gen = sessionGeneration
        if let initialFieldName, FieldAddress.parse(initialFieldName) != nil {
            snapshot = .empty(target: initialFieldName)
        }
        watchTask = Task { [weak self] in
            guard let self else { return }
            await self.bridge.disconnect()
            guard !Task.isCancelled, self.sessionGeneration == gen else { return }
            await self.connectionLoop(target: target, sessionGen: gen)
        }
    }

    func stop() {
        sessionGeneration &+= 1
        watchTask?.cancel()
        watchTask = nil
        linkConnected = false
        let bridge = self.bridge
        Task { await bridge.disconnect() }
    }

    private func resolveQuicTarget(_ target: LinkTarget?) -> LinkTarget? {
        #if os(macOS) || targetEnvironment(simulator)
        return target ?? .localDaemon(port: LnxDefaults.port)
        #else
        return target
        #endif
    }

    private func connectionLoop(target: LinkTarget?, sessionGen: UInt64) async {
        while !Task.isCancelled, self.sessionGeneration == sessionGen {
            if !(await bridge.isConnected) {
                linkConnected = false
                if let resolved = resolveQuicTarget(target),
                   case .connect(let trust) = LinkTrust.decide(for: resolved, pins: pins)
                {
                    do {
                        try await bridge.connect(
                            target: resolved,
                            trust: trust,
                            onEvent: { [weak self] ev in
                                Task { @MainActor in
                                    guard let self, self.sessionGeneration == sessionGen else { return }
                                    self.handleEvent(ev)
                                }
                            },
                            onDisconnected: { [weak self] in
                                Task { @MainActor in
                                    guard let self, self.sessionGeneration == sessionGen else { return }
                                    self.linkConnected = false
                                }
                            }
                        )
                        guard !Task.isCancelled, self.sessionGeneration == sessionGen else {
                            await bridge.disconnect()
                            return
                        }
                        let snap = try await bridge.getState()
                        guard !Task.isCancelled, self.sessionGeneration == sessionGen else {
                            await bridge.disconnect()
                            return
                        }
                        linkConnected = true
                        acceptSnapshot(snap)
                    } catch {
                        linkConnected = false
                        await bridge.disconnect()
                    }
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
        await bridge.disconnect()
    }

    private func handleEvent(_ ev: FieldWireEventEnvelope) {
        if ev.kind == "state_changed" {
            linkConnected = true
            acceptSnapshot(ev.snapshot)
        }
    }

    private func acceptSnapshot(_ incoming: FieldViewSnapshot) {
        self.snapshot = incoming
        if let seq = FieldSSOTProjection.extract(from: incoming.slots).latestCueSeq {
            self.localCueFloor = max(self.localCueFloor, seq)
        }
    }

    // MARK: - SSOT Mutations (`Set`)

    func switchTarget(_ rawTarget: String) async {
        let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FieldAddress.parse(trimmed) != nil else {
            bannerError = "Invalid field address (use #<name> or @<owner>#<name>)"
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try await bridge.switchTarget(target: trimmed)
            acceptSnapshot(res.snapshot)
            if res.ok {
                bannerError = nil
                lastActionSummary = "Field → \(res.snapshot.target)"
            } else {
                bannerError = res.error
            }
        } catch {
            bannerError = error.localizedDescription
        }
    }

    func toggleStemMute(_ stem: FieldSoundStem) async {
        let cur = ssot.stem(stem)
        let nextMute = !cur.muted
        var obj: [String: FieldJSONValue] = [
            "level": .number(cur.level),
            "peak": .number(cur.peak),
            "muted": .bool(nextMute),
            "voices": .number(Double(cur.voices)),
        ]
        if let active = cur.activeName {
            obj["active"] = .string(active)
        }
        await commitSlot(
            slot: stem.slotName,
            value: .object(obj),
            summary: "\(stem.title) \(nextMute ? "Muted" : "Unmuted")"
        )
    }

    func sendQuickCue(kind: String) async {
        let nextSeq = ssot.nextCueSequence(localFloor: localCueFloor)
        localCueFloor = nextSeq
        let payload: FieldJSONValue = .object([
            "seq": .number(Double(nextSeq)),
            "kind": .string(kind),
            "label": .string("lnx"),
        ])
        await commitSlot(slot: ".cue", value: payload, summary: "Cue \(kind.uppercased()) (#\(nextSeq))")
    }

    func selectCamera(rig: String) async {
        let payload: FieldJSONValue = .object([
            "rig": .string(rig),
        ])
        await commitSlot(slot: "vision.camera", value: payload, summary: "vision.camera → \(rig)")
    }

    func toggleBlackout() async {
        let cur = ssot
        let nextBlackout = !cur.lightBlackout
        let payload: FieldJSONValue = .object([
            "ceiling": .number(nextBlackout ? 0.0 : (cur.lightCeiling ?? 2.2)),
            "floor": .number(nextBlackout ? 0.0 : (cur.lightFloor ?? 0.5)),
            "blackout": .bool(nextBlackout),
            "released": .bool(false),
        ])
        await commitSlot(
            slot: "vision.light",
            value: payload,
            summary: nextBlackout ? "vision.light Blackout ON" : "vision.light Blackout OFF"
        )
    }

    func releaseLightingOverrides() async {
        let payload: FieldJSONValue = .object([
            "released": .bool(true),
            "blackout": .bool(false),
        ])
        await commitSlot(slot: "vision.light", value: payload, summary: "vision.light Auto")
    }

    func setCustomSlot(slot: String, rawText: String) async {
        let trimmedSlot = slot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSlot.isEmpty else {
            bannerError = "Slot name cannot be empty"
            return
        }
        let parsed = FieldJSONValue.parseUserInput(rawText)
        await commitSlot(slot: trimmedSlot, value: parsed, summary: "Set \(trimmedSlot)")
    }

    func controlDaemon(action: String) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try await bridge.controlDaemon(action: action)
            acceptSnapshot(res.snapshot)
            if res.ok {
                bannerError = nil
                lastActionSummary = "club-field \(action)"
            } else {
                bannerError = res.error
            }
        } catch {
            bannerError = error.localizedDescription
        }
    }

    private func commitSlot(slot: String, value: FieldJSONValue, summary: String) async {
        do {
            let res = try await bridge.setSlot(slot: slot, value: value)
            acceptSnapshot(res.snapshot)
            if res.ok {
                bannerError = nil
                lastActionSummary = summary
            } else {
                bannerError = res.error
            }
        } catch {
            bannerError = error.localizedDescription
        }
    }
}
