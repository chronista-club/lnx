import Foundation
import Testing
@testable import LnxClient

private let sampleSnapshotJSON = #"""
{
  "sequence": 1,
  "protocol_version": 1,
  "server_epoch": "boot",
  "session_id": "a",
  "service": {
    "version": "0.1.0-alpha3",
    "executable": "/Applications/LnxCreare.app/Contents/MacOS/lnx-server"
  },
  "gears": [
    {
      "gear_id": "nanokontrol",
      "profile_id": "nanokontrol",
      "name": "nanoKONTROL2",
      "present": true,
      "assignment": { "client_id": "ladyland", "revision": 1, "expected": true },
      "phase": "active",
      "lease": { "session_id": "a", "token": "boot:1" },
      "releasing_to": null,
      "controls": [{ "id": "fader.0", "kind": "fader" }],
      "native_ports": {
        "inputs": ["Lnx/ladyland/boot:1 | nanoKONTROL2 SLIDER/KNOB"],
        "outputs": []
      },
      "error": null
    },
    {
      "gear_id": "maru",
      "profile_id": "maru",
      "name": "MARU01",
      "present": true,
      "assignment": { "client_id": null, "revision": 0, "expected": true },
      "phase": "off",
      "lease": null,
      "releasing_to": null,
      "controls": [],
      "native_ports": { "inputs": [], "outputs": [] },
      "error": null
    }
  ]
}
"""#

@Test func rustSnapshotDecodesNativeLeaseAndExplicitOff() throws {
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(sampleSnapshotJSON.utf8))
    #expect(snapshot.protocolVersion == 1)
    #expect(snapshot.gears.count == 2)
    #expect(snapshot.gears[0].gearID == "nanokontrol")
    #expect(snapshot.gears[0].phase == "active")
    #expect(snapshot.gears[0].controls[0].outputs.isEmpty)
    #expect(snapshot.gears[0].nativeInputs == ["Lnx/ladyland/boot:1 | nanoKONTROL2 SLIDER/KNOB"])
    #expect(snapshot.gears[1].gearID == "maru")
    #expect(snapshot.gears[1].phase == "off")
}

@Test func nativeAccessRevokesByGearIDOrProfileIDAndNeverAllowsPhysicalOrPeerPorts() throws {
    var snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(sampleSnapshotJSON.utf8))
    snapshot.gears[1].phase = "active"
    snapshot.gears[1].lease = Lease(sessionID: "a", token: "boot:2")
    snapshot.gears[1].nativePorts = NativePorts(inputs: ["maru owned input"], outputs: ["maru owned output"])
    let access = NativeAccess()
    access.update(snapshot)
    let nano = snapshot.gears[0].nativeInputs[0]
    #expect(access.allowsInput(nano))
    #expect(access.allowsOutput("maru owned output"))
    #expect(!access.allowsInput("nanoKONTROL2 SLIDER/KNOB"))
    access.revoke(gearID: "nanokontrol")
    #expect(!access.allowsInput(nano))
    #expect(access.allowsInput("maru owned input"))
    snapshot.gears[1].lease?.sessionID = "peer"
    snapshot.sequence += 1
    access.update(snapshot)
    #expect(!access.allowsOutput("maru owned output"))
    access.clear()
    #expect(!access.allowsInput(nano))
}

@Test func delayedSnapshotCannotReenableARevokedLease() throws {
    let active = try JSONDecoder().decode(Snapshot.self, from: Data(sampleSnapshotJSON.utf8))
    let access = NativeAccess()
    access.update(active)
    var released = active
    released.sequence += 1
    released.gears[0].phase = "releasing"
    access.update(released)
    access.update(active)
    #expect(!access.allowsInput(active.gears[0].nativeInputs[0]))
}

@Test func applyGearSetupRoundTripsAndDecodesOmittedDefaultFields() throws {
    struct Envelope: Codable, Equatable {
        var gearID: String
        var leaseToken: String
        var setup: Int
        var content: SetupContent
        enum CodingKeys: String, CodingKey {
            case gearID = "gear_id", leaseToken = "lease_token", setup, content
        }
    }
    let req = Envelope(
        gearID: "roto",
        leaseToken: "boot:4",
        setup: 6,
        content: SetupContent(
            name: "VP",
            knobs: [
                KnobConfig(
                    control: 0, mode: .cc7, channel: 3, param: 20, max: 127,
                    name: "Lane 1", color: 12, haptics: .smooth(indents: [64])
                ),
                KnobConfig(
                    control: 1, mode: .cc14, channel: 3, param: 21, max: 16383,
                    name: "Mode", color: 5, haptics: .steps(names: ["PIN", "LANE", "FLOW"])
                ),
                KnobConfig(
                    control: 2, mode: .nrpn14, channel: 3, nrpnAddress: 0x0102, max: 16383,
                    name: "Pan", color: 30, haptics: .centreIndent
                ),
            ],
            switches: [
                SwitchConfig(
                    control: 7, mode: .cc7, channel: 3, param: 27, max: 127,
                    name: "TALK", color: 2, ledOn: 2, ledOff: 70, action: .push
                )
            ]
        )
    )
    let encoded = try JSONEncoder().encode(req)
    let decoded = try JSONDecoder().decode(Envelope.self, from: encoded)
    #expect(decoded == req)

    // Rust の #[serde(default)] と同じ最小 JSON もデコードできること
    let minimalJSON = #"""
    {"gear_id":"roto","lease_token":"t","setup":6,"content":{"name":"VP",
     "switches":[{"control":7,"mode":"cc7","channel":3,"param":27,"max":127,"name":"TALK",
     "color":2,"led_on":2,"led_off":70,"action":"push"}]}}
    """#
    let minimal = try JSONDecoder().decode(Envelope.self, from: Data(minimalJSON.utf8))
    #expect(minimal.content.knobs.isEmpty)
    #expect(minimal.content.switches[0].min == 0)
    #expect(minimal.content.switches[0].stepNames.isEmpty)

    let pageReq = SelectGearPageRequest(gearID: "roto", leaseToken: "boot:4", page: 2)
    #expect(SelectGearPageRequest.method == "SelectGearPage")
    let pageData = try JSONEncoder().encode(pageReq)
    let pageObj = try #require(JSONSerialization.jsonObject(with: pageData) as? [String: Any])
    #expect(pageObj["gear_id"] as? String == "roto")
    #expect(pageObj["lease_token"] as? String == "boot:4")
    #expect(pageObj["page"] as? Int == 2)
}

@Test func eventAndReplyAndControlPresentationDecodeProperly() throws {
    let quiesceJSON = #"{"kind":"quiesce","gear_id":"maru","profile_id":"maru","lease_token":"boot:2"}"#
    let quiesce = try JSONDecoder().decode(Event.self, from: Data(quiesceJSON.utf8))
    #expect(quiesce == .quiesce(gearID: "maru", profileID: "maru", leaseToken: "boot:2"))

    let inputJSON = #"{"kind":"input","gear_id":"maru","lease_token":"boot:2","sequence":5,"timestamp_ns":100,"control_id":"knob.0","value_kind":"absolute","value":0.5}"#
    let input = try JSONDecoder().decode(Event.self, from: Data(inputJSON.utf8))
    #expect(
        input == .input(
            gearID: "maru", leaseToken: "boot:2", sequence: 5, timestampNS: 100,
            controlID: "knob.0", valueKind: "absolute", value: 0.5
        )
    )

    let unknownJSON = #"{"kind":"future_event"}"#
    #expect(throws: ProtocolFailure.self) {
        _ = try JSONDecoder().decode(Event.self, from: Data(unknownJSON.utf8))
    }

    let errReplyJSON = #"{"snapshot":null,"error":{"code":"conflict","message":"assigned"}}"#
    let errReply = try JSONDecoder().decode(Reply.self, from: Data(errReplyJSON.utf8))
    #expect(throws: ProtocolFailure(code: "conflict", message: "assigned")) {
        _ = try errReply.value()
    }

    let pres = ControlPresentation(id: "knob.0", name: "Cutoff", value: 0.75, color: "#FF8000")
    let presBack = try JSONDecoder().decode(ControlPresentation.self, from: JSONEncoder().encode(pres))
    #expect(presBack == pres)
}

@Test func endpointPidAndAppGroupPathResolution() throws {
    let legacyJSON = #"{"protocol_version":1,"port":54321,"server_epoch":"e1","certificate_der":[1,2],"auth_token":"t1"}"#
    let legacy = try JSONDecoder().decode(ServiceEndpoint.self, from: Data(legacyJSON.utf8))
    #expect(legacy.pid == nil)

    let withPidJSON = #"{"protocol_version":1,"port":54321,"server_epoch":"e1","certificate_der":[1,2],"auth_token":"t1","pid":4242}"#
    let withPid = try JSONDecoder().decode(ServiceEndpoint.self, from: Data(withPidJSON.utf8))
    #expect(withPid.pid == 4242)

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lnx-paths-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let realHome = root.appendingPathComponent("Users/makomac", isDirectory: true)
    let sandboxHome = realHome.appendingPathComponent("Library/Containers/tech.anycreative.ladyland/Data", isDirectory: true)
    #expect(LnxPaths.realUserHome(from: sandboxHome).standardizedFileURL == realHome.standardizedFileURL)
    #expect(LnxPaths.realUserHome(from: realHome).standardizedFileURL == realHome.standardizedFileURL)

    let groupEp = realHome
        .appendingPathComponent("Library/Group Containers/\(LnxPaths.macOSAppGroup)/endpoint.json")
    let stdEp = realHome.appendingPathComponent(LnxPaths.endpointRelativePath)
    try FileManager.default.createDirectory(at: sandboxHome, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: groupEp.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: stdEp.deletingLastPathComponent(), withIntermediateDirectories: true)

    // 1. Explicit LNX_ENDPOINT_PATH wins
    let explicit = root.appendingPathComponent("custom-endpoint.json")
    #expect(
        LnxPaths.resolveEndpointURL(
            home: sandboxHome, sandboxed: true, environment: ["LNX_ENDPOINT_PATH": explicit.path]
        ).standardizedFileURL == explicit.standardizedFileURL
    )

    // 2. Only App Group endpoint exists -> sandboxed client finds it
    try Data("{}".utf8).write(to: groupEp)
    #expect(
        LnxPaths.resolveEndpointURL(home: sandboxHome, sandboxed: true, environment: [:])
            .standardizedFileURL == groupEp.standardizedFileURL
    )

    // 3. Newer mtime wins when both exist
    Thread.sleep(forTimeInterval: 0.03)
    try Data("{}".utf8).write(to: stdEp)
    #expect(
        LnxPaths.resolveEndpointURL(home: realHome, sandboxed: false, environment: [:])
            .standardizedFileURL == stdEp.standardizedFileURL
    )
    Thread.sleep(forTimeInterval: 0.03)
    try Data("{}".utf8).write(to: groupEp)
    #expect(
        LnxPaths.resolveEndpointURL(home: realHome, sandboxed: false, environment: [:])
            .standardizedFileURL == groupEp.standardizedFileURL
    )

    #if os(macOS)
    let lockDir = root.appendingPathComponent("lock-test", isDirectory: true)
    try FileManager.default.createDirectory(at: lockDir, withIntermediateDirectories: true)
    #expect(!LnxPaths.isRuntimeLocked(stateDirectory: lockDir))
    let lockPath = lockDir.appendingPathComponent("runtime.lock").path
    let fd = Darwin.open(lockPath, O_CREAT | O_RDWR, 0o600)
    #expect(fd >= 0)
    defer { Darwin.close(fd) }
    #expect(!LnxPaths.isRuntimeLocked(stateDirectory: lockDir))
    #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
    #expect(LnxPaths.isRuntimeLocked(stateDirectory: lockDir))
    _ = flock(fd, LOCK_UN)
    #expect(!LnxPaths.isRuntimeLocked(stateDirectory: lockDir))
    #endif
}
