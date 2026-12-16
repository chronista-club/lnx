import Testing
@testable import LnxCreare

@Suite("CockpitModel")
struct CockpitModelTests {
    @Test("ヘッダ: 稼働中はサーバ名・版・pid・heartbeat と使用中アプリを集約する")
    func headerWhenRunningAndConnected() {
        let rows = gearStatusRows([
            GearFacts(
                id: "roto", name: "Roto", present: true, assignedTo: "vp", revision: 1,
                held: true, phase: "active", maker: "Melbourne Instruments", model: "ROTO-CONTROL",
                currentSetup: 8
            ),
            GearFacts(
                id: "nanokontrol", name: "nanoKONTROL2", present: true, assignedTo: "vp", revision: 2,
                held: true, phase: "active", maker: "KORG", model: "nanoKONTROL2"
            ),
            GearFacts(
                id: "keystage", name: "Keystage", present: true, assignedTo: "ladyland", revision: 3,
                held: false, phase: "waiting", maker: "KORG", model: "Keystage 61"
            ),
            GearFacts(
                id: "fgdp", name: "FGDP", present: false, assignedTo: nil, revision: 0,
                held: false, phase: "off"
            ),
        ])
        let header = CockpitHeaderSnapshot.make(
            phase: .running(pid: 847),
            linkState: .connected(Welcome(serverName: "lnx-mac", serverVersion: "0.3.0", serverTimeMs: 1_000)),
            heartbeat: Heartbeat(seq: 125, uptimeMs: 125_000),
            serviceVersion: "0.3.0",
            gearRows: rows,
            summary: GearSummary(present: 3, releasingStuck: 0, errors: 0)
        )

        #expect(header.tone == .running)
        #expect(header.badgeLabel == "稼働中")
        #expect(header.identityLine == "lnx-mac · v0.3.0 · pid 847")
        #expect(header.heartbeatLine == "heartbeat #125 · 2m 05s")
        #expect(!header.heartbeatLine!.contains("心拍"))
        #expect(header.presentCount == 3)
        #expect(header.activeCount == 2)
        #expect(header.activeApps == ["vp"])
        #expect(header.attentionCount == 0)
    }

    @Test("ヘッダ: 停止・未常駐・ポート競合・server:install 常駐の状態を区別する")
    func headerAcrossServerPhases() {
        let off = CockpitHeaderSnapshot.make(
            phase: .off,
            linkState: .idle,
            heartbeat: nil,
            serviceVersion: nil,
            gearRows: [],
            summary: GearSummary(present: 0, releasingStuck: 0, errors: 0)
        )
        #expect(off.tone == .stopped)
        #expect(off.badgeLabel == "未常駐")
        #expect(off.heartbeatLine == nil)

        let conflict = CockpitHeaderSnapshot.make(
            phase: .portTaken(PortListener(pid: 999, command: "lnx-server"), registration: .enabled),
            linkState: .idle,
            heartbeat: nil,
            serviceVersion: nil,
            gearRows: [],
            summary: GearSummary(present: 0, releasingStuck: 0, errors: 0)
        )
        #expect(conflict.tone == .warning)
        #expect(conflict.badgeLabel == "ポート競合")

        let legacyRunning = CockpitHeaderSnapshot.make(
            phase: .legacy(running: true),
            linkState: .connected(Welcome(serverName: "lnx-mac", serverVersion: "0.3.0", serverTimeMs: 0)),
            heartbeat: Heartbeat(seq: 3, uptimeMs: 3_000),
            serviceVersion: "0.3.0",
            gearRows: [],
            summary: GearSummary(present: 0, releasingStuck: 0, errors: 0)
        )
        #expect(legacyRunning.tone == .running)
        #expect(legacyRunning.badgeLabel == "稼働中（server:install）")
        #expect(legacyRunning.identityLine == "lnx-mac · v0.3.0")
    }

    @Test("Rack 分割とライブ状態: rack.order に従って Main Rack（接続中）と Offline Bay（未接続）に分け、各ライブ状態を投影する")
    func rackPartitionAndLiveStateProjection() {
        let rows = gearStatusRows([
            GearFacts(
                id: "roto", name: "Roto", present: true, assignedTo: "vp", revision: 1,
                held: true, phase: "active", currentSetup: 8
            ),
            GearFacts(
                id: "fgdp", name: "FGDP-50", present: true, assignedTo: "ladyland", revision: 2,
                held: false, phase: "waiting", maker: "Yamaha", model: "FGDP-50",
                kind: "pad_controller", capabilities: ["pads", "audio"], usbID: "0499:175d"
            ),
            GearFacts(
                id: "lpd8", name: "LPD8", present: true, assignedTo: "ladyland", revision: 3,
                held: true, phase: "releasing", releasingTo: "vp"
            ),
            GearFacts(
                id: "nanokontrol", name: "nanoKONTROL2", present: true, assignedTo: nil, revision: 0,
                held: false, phase: "off"
            ),
            GearFacts(
                id: "l6max", name: "L6max", present: true, assignedTo: "ladyland", revision: 4,
                held: true, phase: "error", error: "USB fault"
            ),
            GearFacts(
                id: "minilab", name: "MiniLab mkII", present: false, assignedTo: "darknight", revision: 1,
                held: false, phase: "off"
            ),
        ])

        let part = partitionRackUnits(
            rows: rows,
            rackOrder: ["fgdp", "roto", "minilab", "lpd8"]
        )
        // Main Rack は接続中のみが rackOrder 順 -> 未指定の残りの順で並ぶ
        #expect(part.mainRack.map(\.id) == ["fgdp", "roto", "lpd8", "l6max", "nanokontrol"])
        // Offline Bay は未接続のみが分離される
        #expect(part.offlineBay.map(\.id) == ["minilab"])

        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, rackUnitLiveState(for: $0)) })
        #expect(byID["roto"] == .active(holder: "vp"))
        #expect(byID["fgdp"] == .waiting(assignedTo: "ladyland"))
        #expect(byID["lpd8"] == .releasing(to: "vp"))
        #expect(byID["nanokontrol"] == .presentIdle)
        #expect(byID["l6max"] == .attention)
        #expect(byID["minilab"] == .absent)
    }

    @Test("選択とログ絞り込みのトグル動作")
    func selectionAndLogQueryToggle() {
        #expect(cockpitToggledGearID(current: nil, tapped: "roto") == "roto")
        #expect(cockpitToggledGearID(current: "roto", tapped: "roto") == nil)
        #expect(cockpitToggledGearID(current: "roto", tapped: "keystage") == "keystage")

        #expect(cockpitNextLogQuery(current: "", gearID: "roto") == "roto")
        #expect(cockpitNextLogQuery(current: "roto", gearID: "roto") == "")
        #expect(cockpitNextLogQuery(current: "  ROTO ", gearID: "roto") == "")
        #expect(cockpitNextLogQuery(current: "vp", gearID: "roto") == "roto")
    }

    @Test("Registry: 未接続時は古い一覧を見せず disconnected、接続時のみ empty / listed を返す")
    func registryStateDependsOnLinkConnection() {
        let sample = [RemoteServer(id: "ladyland.field", name: "Ladyland Field", kind: "field", host: "127.0.0.1", port: 7879)]
        let welcome = Welcome(serverName: "lnx-mac", serverVersion: "0.3.0", serverTimeMs: 0)

        #expect(CockpitRegistryState.resolve(linkState: .idle, servers: sample) == .disconnected)
        #expect(CockpitRegistryState.resolve(linkState: .reconnecting(attempt: 1, delay: .seconds(1)), servers: sample) == .disconnected)
        #expect(CockpitRegistryState.resolve(linkState: .connected(welcome), servers: []) == .empty)
        #expect(CockpitRegistryState.resolve(linkState: .connected(welcome), servers: sample) == .listed(sample))
    }
}
