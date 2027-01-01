import Foundation
import LnxClient
import Testing
@testable import LnxCreare

@Suite("iOS / Mac 共通 Rack 投影とコンパニオンヘッダ")
struct RackCompanionTests {
    @Test("GearSnapshotProjector は LnxClient.Snapshot から型番・種別・Main Rack/Offline Bay を導出する")
    func projectsSnapshotIntoRackRowsAndSummary() throws {
        let json = """
        {
          "sequence": 42,
          "protocol_version": 1,
          "server_epoch": "epoch-1",
          "session_id": "",
          "service": { "version": "0.4.1", "executable": "/usr/local/bin/lnx-server" },
          "clients": [
            { "client_id": "ladyland", "display_name": "Ladyland", "connected": true }
          ],
          "rack": {
            "active_profile": "anycreative-hq",
            "profiles": ["default", "anycreative-hq"],
            "order": ["roto", "keystage", "minilab"]
          },
          "gears": [
            {
              "gear_id": "keystage",
              "profile_id": "keystage",
              "name": "KORG Keystage 61",
              "present": true,
              "assignment": { "client_id": "ladyland", "revision": 2, "expected": true },
              "phase": "active",
              "lease": { "session_id": "sess-1", "token": "tok-1" },
              "controls": [],
              "native_ports": { "inputs": [], "outputs": [] },
              "maker": "KORG",
              "model": "Keystage 61",
              "kind": "keyboard",
              "capabilities": ["keys", "knobs"],
              "midi_ci_pe": true,
              "last_midi_summary": "Note C3"
            },
            {
              "gear_id": "roto",
              "profile_id": "roto",
              "name": "ROTO-CONTROL",
              "present": true,
              "assignment": { "client_id": null, "revision": 0, "expected": false },
              "phase": "off",
              "controls": [],
              "native_ports": { "inputs": [], "outputs": [] },
              "maker": "Melbourne Instruments",
              "model": "ROTO-CONTROL",
              "kind": "knob_controller",
              "capabilities": ["knobs"]
            },
            {
              "gear_id": "minilab",
              "profile_id": "minilab",
              "name": "MiniLab mkII",
              "present": false,
              "assignment": { "client_id": null, "revision": 0, "expected": false },
              "phase": "off",
              "controls": [],
              "native_ports": { "inputs": [], "outputs": [] },
              "maker": "Arturia",
              "model": "MiniLab mkII",
              "kind": "keyboard",
              "capabilities": ["keys", "pads"]
            }
          ]
        }
        """
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        let projected = GearSnapshotProjector.project(snapshot)

        #expect(projected.summary == GearSummary(present: 2, releasingStuck: 0, errors: 0))
        let partition = partitionRackUnits(rows: projected.rows, rackOrder: snapshot.rack?.order ?? [])
        #expect(partition.mainRack.map(\.id) == ["roto", "keystage"])
        #expect(partition.offlineBay.map(\.id) == ["minilab"])
        #expect(partition.mainRack[1].maker == "KORG")
        #expect(partition.mainRack[1].model == "Keystage 61")
        #expect(partition.mainRack[1].midiCiPe == true)
        #expect(partition.mainRack[1].lastMidiSummary == "Note C3")

        let header = CompanionHeaderSnapshot.make(
            linkState: .connected(Welcome(serverName: "lnx-mac", serverVersion: "0.4.1", serverTimeMs: 0)),
            heartbeat: Heartbeat(seq: 7, uptimeMs: 70_000),
            gearRows: projected.rows,
            summary: projected.summary,
            in: .ja
        )
        #expect(header.serverName == "lnx-mac")
        #expect(header.versionLabel == "v0.4.1")
        #expect(header.presentCount == 2)
        #expect(header.activeCount == 1)
        #expect(header.attentionCount == 0)
        #expect(header.heartbeatLine.contains("heartbeat #7"))
    }

    @Test("UnisonRackBridge は要求開始時と現在世代が一致するときだけ失敗時切断を許可する")
    func rackBridgeGenerationGuard() {
        #expect(UnisonRackBridge.shouldDisconnectAfterFailure(requestGeneration: 4, currentGeneration: 4))
        #expect(!UnisonRackBridge.shouldDisconnectAfterFailure(requestGeneration: 4, currentGeneration: 5))
    }

    @Test("QR 連携ボタン文言とガイド文言が 3 言語で揃う")
    func qrPairingButtonAndGuide() {
        for lang in AppLanguage.allCases {
            let label = L10n.qrPairingButton(lang)
            #expect(!label.isEmpty)
            let guide = L10n.pairingGuide(serverName: "lnx-mac", in: lang)
            #expect(guide.contains("QR"))
            #expect(!guide.contains("設定 › QR 連携"))
            #expect(!guide.contains("Settings › QR Pairing"))
        }
    }
}
