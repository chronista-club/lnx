@preconcurrency import CoreBluetooth
import Foundation
import Observation
import UnisonClient

// MARK: - BLE GATT UUIDs & Wire Envelope (design 05)

enum BleConsoleUUIDs {
    nonisolated(unsafe) static let service = CBUUID(string: "7C4E5800-4348-524F-4E49-5354414C4E58")
    nonisolated(unsafe) static let commandWrite = CBUUID(string: "7C4E5801-4348-524F-4E49-5354414C4E58")
    nonisolated(unsafe) static let replyNotify = CBUUID(string: "7C4E5802-4348-524F-4E49-5354414C4E58")
}

struct BleRpcRequest: Codable, Sendable {
    var requestId: String
    var kind: String // "get_surface" | "apply_edits" | "ask_agent" | "check_call"
    var gearId: String
    var edits: [ControlEdit]?
    var prompt: String?
    var locale: String?
}

struct BleRpcMessage: Codable, Sendable {
    var kind: String // "response" | "surface_changed"
    var requestId: String?
    var ok: Bool
    var addressed: Bool?
    var probability: Double?
    var provider: String?
    var reply: String?
    var summary: String?
    var error: String?
    var snapshot: ConsoleSnapshot?
}

// MARK: - Local / Remote Unison Console Client Helper

actor UnisonConsoleBridge {
    private var connection: Connection?
    private var channel: StreamChannel<ConsoleChannel>?
    private var eventTask: Task<Void, Never>?
    private var disconnectWatchTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    func connect(
        target: LinkTarget,
        access: LinkAccess,
        onEvent: @escaping @Sendable (ConsoleWireEventEnvelope) -> Void
    ) async throws {
        await disconnect()
        let conn = try await access.connect(to: target, seconds: 4)
        do {
            let ch = try await withTimeout(seconds: 3) {
                try await conn.openChannel(ConsoleChannel())
            }
            self.generation &+= 1
            let gen = self.generation
            self.connection = conn
            self.channel = ch
            let events = ch.events
            self.eventTask = Task {
                for await ev in events {
                    onEvent(ev)
                }
                await self.markDisconnected(generation: gen)
            }
            self.disconnectWatchTask = Task {
                for await ev in conn.connectionEvents {
                    if case .disconnected = ev {
                        await self.markDisconnected(generation: gen)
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

    private func markDisconnected(generation gen: UInt64) async {
        guard self.generation == gen else { return }
        await disconnect()
    }

    func getSurface(gearId: String = "l6max") async throws -> ConsoleSnapshot {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        let res: GetSurfaceResponse
        do {
            res = try await withTimeout(seconds: 3) {
                try await channel.request(GetSurfaceRequest(gearId: gearId))
            }
        } catch {
            await disconnect()
            throw error
        }
        if let snap = res.snapshot { return snap }
        throw NSError(domain: "LnxConsole", code: 1, userInfo: [NSLocalizedDescriptionKey: res.error ?? "Surface unavailable"])
    }

    func applyEdits(gearId: String, edits: [ControlEdit], source: String) async throws -> ApplyEditsResponse {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        do {
            return try await withTimeout(seconds: 4) {
                try await channel.request(ApplyEditsRequest(gearId: gearId, edits: edits, source: source))
            }
        } catch {
            await disconnect()
            throw error
        }
    }

    func askAgent(gearId: String, prompt: String, locale: String) async throws -> AskAgentResponse {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        do {
            return try await withTimeout(seconds: 18) {
                try await channel.request(AskAgentRequest(gearId: gearId, prompt: prompt, locale: locale))
            }
        } catch {
            await disconnect()
            throw error
        }
    }

    func registerAgent(name: String) async throws {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        do {
            _ = try await withTimeout(seconds: 3) {
                try await channel.request(RegisterAgentRequest(name: name))
            }
        } catch {
            await disconnect()
            throw error
        }
    }

    func submitAgentPlan(_ req: SubmitAgentPlanRequest) async throws {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        do {
            _ = try await withTimeout(seconds: 3) {
                try await channel.request(req)
            }
        } catch {
            await disconnect()
            throw error
        }
    }

    func checkCall(prefix: String, locale: String) async throws -> CheckCallResponse {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        do {
            return try await withTimeout(seconds: 4) {
                try await channel.request(CheckCallRequest(prefix: prefix, locale: locale))
            }
        } catch {
            await disconnect()
            throw error
        }
    }

    func submitCallCheck(_ req: SubmitCallCheckRequest) async throws {
        guard let channel else { throw URLError(.notConnectedToInternet) }
        do {
            _ = try await withTimeout(seconds: 3) {
                try await channel.request(req)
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
        if let connection {
            await connection.disconnect()
        }
        connection = nil
    }
}

#if os(macOS)
/// Mac 版 `Lnx Create.app` 常駐ホスト:
/// 1) ローカル `lnx-server` (`[::1]:12730`) の `console` チャネルへ `@Generable` Agent として登録し、音声・チャット意図を解釈
/// 2) `CoreBluetooth` `CBPeripheralManager` で BLE サービスを広告し、Wi-Fi 無しの現場でペアリング済み iPhone から届く HMAC 署名コマンドを中継
@MainActor
@Observable
final class MacConsoleAgentHost: NSObject, CBPeripheralManagerDelegate {
    static let shared = MacConsoleAgentHost()

    private(set) var agentConnected = false
    private(set) var bleAdvertising = false
    private(set) var latestSnapshot: ConsoleSnapshot?

    private let bridge = UnisonConsoleBridge()
    private var peripheralManager: CBPeripheralManager?
    private var notifyCharacteristic: CBMutableCharacteristic?
    private var subscribedCentrals: [CBCentral] = []
    private var reassembler = BleFrameReassembler()
    private var verifier = BleReplayVerifier()
    private var serverName: String?
    private var certificateDER: Data?
    private var pairingToken: String?
    private var loopTask: Task<Void, Never>?
    private var bleOutboundQueue: [(kind: String, chunks: [Data])] = []
    private var bleDrainTask: Task<Void, Never>?
    private var bleReadyWaiters: [CheckedContinuation<Void, Never>] = []
    private var nextMsgId: UInt8 = 1
    private var started = false

    func startIfNeeded() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard !started else { return }
        started = true
        // Bluetooth TCC アラートが初回起動 0 秒目に飛ばないよう、
        // CBPeripheralManager は l6max 実機接続＆ペアリング情報取得後まで遅延初期化する
        loopTask = Task { [weak self] in
            await self?.maintainLoopbackLink()
        }
    }

    private func ensureBlePeripheralStartedIfNeeded() {
        guard latestSnapshot?.hardwarePresent == true,
              let pairingToken, !pairingToken.isEmpty
        else { return }
        if peripheralManager == nil {
            peripheralManager = CBPeripheralManager(delegate: self, queue: .main)
        } else {
            configureBleAdvertisingIfReady()
        }
    }

    private func maintainLoopbackLink() async {
        while !Task.isCancelled {
            if pairingToken == nil || serverName == nil || certificateDER == nil {
                await refreshLocalIdentity()
            }
            if !(await bridge.isConnected) {
                agentConnected = false
                do {
                    try await bridge.connect(
                        target: .localDaemon(port: LnxDefaults.port),
                        access: LinkAccess(trust: .skipVerify)
                    ) { [weak self] envelope in
                        Task { @MainActor in
                            await self?.handleConsoleEvent(envelope)
                        }
                    }
                    try await bridge.registerAgent(name: "Mac FoundationModels (@Generable)")
                    agentConnected = true
                    if let snap = try? await bridge.getSurface(gearId: "l6max") {
                        latestSnapshot = snap
                    }
                } catch {
                    agentConnected = false
                }
            }
            ensureBlePeripheralStartedIfNeeded()
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func refreshLocalIdentity() async {
        guard serverName == nil || certificateDER == nil || pairingToken == nil else { return }
        do {
            let conn = try await withTimeout(seconds: 2, onLateSuccess: { await $0.disconnect() }) {
                try await UnisonClient.connect(to: .localDaemon(port: LnxDefaults.localPort), trust: .skipVerify)
            }
            let ch = try await withTimeout(seconds: 2) {
                try await conn.openChannel(PairingChannel())
            }
            let info = try await withTimeout(seconds: 2) {
                try await ch.request(GetPairing())
            }
            await conn.disconnect()
            if let code = try? PairingCode(parsing: info.url),
               let token = code.token,
               !token.isEmpty
            {
                self.serverName = code.serverName
                self.certificateDER = code.certificate
                self.pairingToken = token
            }
        } catch {
            // lnx-server 起動前は次のループで再試行
        }
    }

    private func handleConsoleEvent(_ envelope: ConsoleWireEventEnvelope) async {
        switch envelope.kind {
        case "surface_changed":
            if let snap = envelope.payload.snapshot {
                latestSnapshot = snap
                ensureBlePeripheralStartedIfNeeded()
                broadcastBle(
                    BleRpcMessage(
                        kind: "surface_changed",
                        requestId: nil,
                        ok: true,
                        reply: nil,
                        summary: envelope.payload.summary,
                        error: nil,
                        snapshot: snap
                    )
                )
            }
        case "agent_prompt":
            guard let requestId = envelope.payload.requestId,
                  let prompt = envelope.payload.prompt,
                  let snap = envelope.payload.snapshot
            else { return }
            let locale = envelope.payload.locale ?? "ja"
            do {
                let (edits, reply) = try await GenerableSurfaceAgent.plan(
                    prompt: prompt,
                    snapshot: snap,
                    locale: locale
                )
                try? await bridge.submitAgentPlan(
                    SubmitAgentPlanRequest(
                        requestId: requestId,
                        ok: true,
                        reply: reply,
                        edits: edits,
                        error: nil
                    )
                )
            } catch {
                try? await bridge.submitAgentPlan(
                    SubmitAgentPlanRequest(
                        requestId: requestId,
                        ok: false,
                        reply: error.localizedDescription,
                        edits: [],
                        error: error.localizedDescription
                    )
                )
            }
        case "check_call_prompt":
            guard let requestId = envelope.payload.requestId,
                  let prefix = envelope.payload.prefix
            else { return }
            let locale = envelope.payload.locale ?? "ja"
            let decision = await LinkCallGate.judge(prefix: prefix, locale: locale)
            try? await bridge.submitCallCheck(
                SubmitCallCheckRequest(
                    requestId: requestId,
                    ok: true,
                    addressed: decision.addressed,
                    probability: decision.probability,
                    provider: decision.provider,
                    error: nil
                )
            )
        default:
            break
        }
    }

    nonisolated func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        let poweredOn = peripheral.state == .poweredOn
        Task { @MainActor in
            if poweredOn {
                self.configureBleAdvertisingIfReady()
            } else {
                self.bleAdvertising = false
                self.notifyCharacteristic = nil
                self.subscribedCentrals.removeAll()
                self.bleOutboundQueue.removeAll()
                self.wakeBleReadyWaiters()
            }
        }
    }

    nonisolated func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        Task { @MainActor in
            self.wakeBleReadyWaiters()
        }
    }

    private func wakeBleReadyWaiters() {
        let waiters = bleReadyWaiters
        bleReadyWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func configureBleAdvertisingIfReady() {
        guard let pm = peripheralManager,
              pm.state == .poweredOn,
              !bleAdvertising,
              let serverName,
              let pairingToken,
              !pairingToken.isEmpty
        else { return }
        let writeChar = CBMutableCharacteristic(
            type: BleConsoleUUIDs.commandWrite,
            properties: [.write, .writeWithoutResponse],
            value: nil,
            permissions: [.writeable]
        )
        let notifyChar = CBMutableCharacteristic(
            type: BleConsoleUUIDs.replyNotify,
            properties: [.notify],
            value: nil,
            permissions: [.readable]
        )
        let service = CBMutableService(type: BleConsoleUUIDs.service, primary: true)
        service.characteristics = [writeChar, notifyChar]
        pm.removeAllServices()
        pm.add(service)
        pm.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [BleConsoleUUIDs.service],
            CBAdvertisementDataLocalNameKey: serverName,
        ])
        self.notifyCharacteristic = notifyChar
        self.bleAdvertising = true
    }

    nonisolated func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didSubscribeTo characteristic: CBCharacteristic
    ) {
        Task { @MainActor in
            if !self.subscribedCentrals.contains(where: { $0.identifier == central.identifier }) {
                self.subscribedCentrals.append(central)
            }
            if let snap = self.latestSnapshot {
                self.broadcastBle(
                    BleRpcMessage(
                        kind: "surface_changed",
                        requestId: nil,
                        ok: true,
                        reply: nil,
                        summary: nil,
                        error: nil,
                        snapshot: snap
                    )
                )
            }
        }
    }

    nonisolated func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        Task { @MainActor in
            self.subscribedCentrals.removeAll { $0.identifier == central.identifier }
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        let payloads: [Data] = requests.compactMap(\.value)
        for req in requests {
            peripheral.respond(to: req, withResult: .success)
        }
        Task { @MainActor in
            for chunk in payloads {
                await self.consumeBleChunk(chunk)
            }
        }
    }

    private func consumeBleChunk(_ chunk: Data) async {
        guard let serverName,
              let certificateDER,
              let pairingToken,
              !pairingToken.isEmpty
        else { return }
        guard let assembled = try? reassembler.push(chunk) else { return }
        guard let signed = try? JSONDecoder().decode(BleSignedEnvelope.self, from: assembled) else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard let verifiedBytes = try? verifier.verify(
            signed,
            expectedServerName: serverName,
            pairingToken: pairingToken,
            certificateDER: certificateDER,
            nowMs: nowMs
        ),
        let rpc = try? JSONDecoder().decode(BleRpcRequest.self, from: verifiedBytes)
        else { return }

        let response = await executeBleRpc(rpc)
        broadcastBle(response)
    }

    private func executeBleRpc(_ rpc: BleRpcRequest) async -> BleRpcMessage {
        do {
            switch rpc.kind {
            case "get_surface":
                let snap = try await bridge.getSurface(gearId: rpc.gearId)
                latestSnapshot = snap
                return BleRpcMessage(
                    kind: "response",
                    requestId: rpc.requestId,
                    ok: true,
                    reply: nil,
                    summary: nil,
                    error: nil,
                    snapshot: snap
                )
            case "apply_edits":
                let res = try await bridge.applyEdits(
                    gearId: rpc.gearId,
                    edits: rpc.edits ?? [],
                    source: "ble"
                )
                if let s = res.snapshot { latestSnapshot = s }
                return BleRpcMessage(
                    kind: "response",
                    requestId: rpc.requestId,
                    ok: res.ok,
                    reply: nil,
                    summary: res.summary,
                    error: res.error,
                    snapshot: res.snapshot
                )
            case "ask_agent":
                let res = try await bridge.askAgent(
                    gearId: rpc.gearId,
                    prompt: rpc.prompt ?? "",
                    locale: rpc.locale ?? "ja"
                )
                if let s = res.snapshot { latestSnapshot = s }
                return BleRpcMessage(
                    kind: "response",
                    requestId: rpc.requestId,
                    ok: res.ok,
                    reply: res.reply,
                    summary: res.summary,
                    error: res.error,
                    snapshot: res.snapshot
                )
            case "check_call":
                let decision = await LinkCallGate.judge(
                    prefix: rpc.prompt ?? "",
                    locale: rpc.locale ?? "ja"
                )
                return BleRpcMessage(
                    kind: "response",
                    requestId: rpc.requestId,
                    ok: true,
                    addressed: decision.addressed,
                    probability: decision.probability,
                    provider: decision.provider,
                    reply: nil,
                    summary: nil,
                    error: nil,
                    snapshot: nil
                )
            default:
                return BleRpcMessage(
                    kind: "response",
                    requestId: rpc.requestId,
                    ok: false,
                    reply: nil,
                    summary: nil,
                    error: "unknown_ble_method",
                    snapshot: latestSnapshot
                )
            }
        } catch {
            return BleRpcMessage(
                kind: "response",
                requestId: rpc.requestId,
                ok: false,
                reply: nil,
                summary: nil,
                error: error.localizedDescription,
                snapshot: latestSnapshot
            )
        }
    }

    private func broadcastBle(_ message: BleRpcMessage) {
        guard peripheralManager != nil,
              notifyCharacteristic != nil,
              !subscribedCentrals.isEmpty,
              let encoded = try? JSONEncoder().encode(message)
        else { return }

        let mtu = subscribedCentrals.map { $0.maximumUpdateValueLength }.min() ?? 180
        let msgId = nextMsgId
        nextMsgId &+= 1
        guard let chunks = try? BleFrameCodec.split(encoded, messageId: msgId, mtuPayload: max(20, mtu)) else { return }

        // 未送出の古い surface_changed は最新スナップショットで置き換えてキュー詰まりを防ぐ（RPC response は決して落とさない）
        if message.kind == "surface_changed" {
            bleOutboundQueue.removeAll { $0.kind == "surface_changed" }
        }
        bleOutboundQueue.append((kind: message.kind, chunks: chunks))
        startBleDrainIfNeeded()
    }

    private func startBleDrainIfNeeded() {
        guard bleDrainTask == nil else { return }
        bleDrainTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.bleDrainTask = nil }
            while !self.bleOutboundQueue.isEmpty {
                guard let pm = self.peripheralManager,
                      pm.state == .poweredOn,
                      let notifyChar = self.notifyCharacteristic,
                      !self.subscribedCentrals.isEmpty
                else {
                    self.bleOutboundQueue.removeAll()
                    return
                }
                let item = self.bleOutboundQueue.removeFirst()
                var aborted = false
                for chunk in item.chunks {
                    var attempts = 0
                    while !pm.updateValue(chunk, for: notifyChar, onSubscribedCentrals: nil) {
                        attempts += 1
                        if attempts > 40 || pm.state != .poweredOn || self.subscribedCentrals.isEmpty {
                            aborted = true
                            break
                        }
                        await self.waitForBleReadyOrTimeout()
                    }
                    if aborted { break }
                }
            }
        }
    }

    private func waitForBleReadyOrTimeout() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.bleReadyWaiters.append(cont)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(25))
                self?.wakeBleReadyWaiters()
            }
        }
    }
}
#else
/// iPhone / iPad 側 BLE セントラル:
/// Wi-Fi ルーターが無い現場でも、QR ペアリング済みの Mac (`PinStore` に証明書とペアリングトークンがあるサーバ名) を
/// Bluetooth で自動発見し、ペアリングトークン由来 HKDF HMAC-SHA256 署名付きで Surface 同期・音声指示を行う。
@MainActor
@Observable
final class BleConsoleCentralClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = BleConsoleCentralClient()

    private(set) var matchedServerName: String?
    private(set) var isConnected = false
    private(set) var latestSnapshot: ConsoleSnapshot?
    var onSnapshot: ((ConsoleSnapshot, String?) -> Void)?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var reassembler = BleFrameReassembler()
    private var pendingReplies: [String: CheckedContinuation<BleRpcMessage, Error>] = [:]
    private var cancelledRequestIds: Set<String> = []
    private var nextMsgId: UInt8 = 1
    private let pins: any PinStore = CachedPinStore.shared

    func startScanning() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        } else if central?.state == .poweredOn, peripheral == nil {
            central?.scanForPeripherals(withServices: [BleConsoleUUIDs.service], options: nil)
        }
    }

    func send(_ request: BleRpcRequest) async throws -> BleRpcMessage {
        guard isConnected,
              let peripheral,
              let writeChar,
              let serverName = matchedServerName,
              let cert = pins.certificate(for: serverName),
              let token = pins.token(for: serverName),
              !token.isEmpty
        else {
            throw URLError(.notConnectedToInternet)
        }
        let body = try JSONEncoder().encode(request)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let envelope = BleReplayVerifier.sign(
            payload: body,
            serverName: serverName,
            pairingToken: token,
            certificateDER: cert,
            timestampMs: nowMs
        )
        let envelopeBytes = try JSONEncoder().encode(envelope)
        let mtu = max(20, peripheral.maximumWriteValueLength(for: .withResponse))
        let msgId = nextMsgId
        nextMsgId &+= 1
        let chunks = try BleFrameCodec.split(envelopeBytes, messageId: msgId, mtuPayload: min(mtu, 180))

        let reqId = request.requestId
        return try await withTimeout(seconds: 18) {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<BleRpcMessage, Error>) in
                    Task { @MainActor in
                        if self.cancelledRequestIds.remove(reqId) != nil {
                            cont.resume(throwing: CancellationError())
                            return
                        }
                        self.pendingReplies[reqId] = cont
                        for chunk in chunks {
                            peripheral.writeValue(chunk, for: writeChar, type: .withResponse)
                        }
                    }
                }
            } onCancel: {
                Task { @MainActor in
                    if let cont = self.pendingReplies.removeValue(forKey: reqId) {
                        cont.resume(throwing: CancellationError())
                    } else {
                        self.cancelledRequestIds.insert(reqId)
                    }
                }
            }
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            if central.state == .poweredOn {
                central.scanForPeripherals(withServices: [BleConsoleUUIDs.service], options: nil)
            } else {
                self.isConnected = false
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        Task { @MainActor in
            guard self.peripheral == nil,
                  let name = advName,
                  self.pins.certificate(for: name) != nil,
                  let token = self.pins.token(for: name),
                  !token.isEmpty
            else { return }
            self.matchedServerName = name
            self.peripheral = peripheral
            peripheral.delegate = self
            central.stopScan()
            central.connect(peripheral, options: nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            peripheral.discoverServices([BleConsoleUUIDs.service])
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            self.isConnected = false
            self.writeChar = nil
            self.peripheral = nil
            for (_, cont) in self.pendingReplies {
                cont.resume(throwing: URLError(.networkConnectionLost))
            }
            self.pendingReplies.removeAll()
            self.cancelledRequestIds.removeAll()
            if central.state == .poweredOn {
                central.scanForPeripherals(withServices: [BleConsoleUUIDs.service], options: nil)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else { return }
        for svc in services where svc.uuid == BleConsoleUUIDs.service {
            peripheral.discoverCharacteristics([BleConsoleUUIDs.commandWrite, BleConsoleUUIDs.replyNotify], for: svc)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard let chars = service.characteristics else { return }
        Task { @MainActor in
            for ch in chars {
                if ch.uuid == BleConsoleUUIDs.commandWrite {
                    self.writeChar = ch
                } else if ch.uuid == BleConsoleUUIDs.replyNotify {
                    peripheral.setNotifyValue(true, for: ch)
                }
            }
            if self.writeChar != nil {
                self.isConnected = true
                Task { @MainActor in
                    let req = BleRpcRequest(requestId: UUID().uuidString, kind: "get_surface", gearId: "l6max")
                    if let res = try? await self.send(req), let snap = res.snapshot {
                        self.latestSnapshot = snap
                        self.onSnapshot?(snap, nil)
                    }
                }
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard characteristic.uuid == BleConsoleUUIDs.replyNotify, let chunk = characteristic.value else { return }
        Task { @MainActor in
            guard let full = try? self.reassembler.push(chunk),
                  let msg = try? JSONDecoder().decode(BleRpcMessage.self, from: full)
            else { return }
            if let snap = msg.snapshot {
                self.latestSnapshot = snap
                self.onSnapshot?(snap, msg.summary)
            }
            if msg.kind == "response", let reqId = msg.requestId, let cont = self.pendingReplies.removeValue(forKey: reqId) {
                cont.resume(returning: msg)
            }
        }
    }
}
#endif
