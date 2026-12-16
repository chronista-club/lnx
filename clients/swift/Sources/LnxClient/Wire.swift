import Foundation

public struct Assignment: Codable, Sendable, Equatable {
    public var clientID: String?
    public var revision: UInt64
    public var expected: Bool
    public init(clientID: String? = nil, revision: UInt64 = 0, expected: Bool = false) {
        self.clientID = clientID
        self.revision = revision
        self.expected = expected
    }
    enum CodingKeys: String, CodingKey { case clientID = "client_id", revision, expected }
}

public struct Lease: Codable, Sendable, Equatable {
    public var sessionID: String
    public var token: String
    public init(sessionID: String, token: String) {
        self.sessionID = sessionID
        self.token = token
    }
    enum CodingKeys: String, CodingKey { case sessionID = "session_id", token }
}

public struct Control: Codable, Sendable, Equatable {
    public var id: String
    public var kind: String
    public var outputs: [String]
    public init(id: String, kind: String, outputs: [String] = []) {
        self.id = id
        self.kind = kind
        self.outputs = outputs
    }
    enum CodingKeys: String, CodingKey { case id, kind, outputs }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.kind = try c.decode(String.self, forKey: .kind)
        self.outputs = try c.decodeIfPresent([String].self, forKey: .outputs) ?? []
    }
}

public struct ControlPresentation: Codable, Sendable, Equatable {
    public var id: String
    public var name: String?
    public var value: Float?
    public var color: String?
    public init(id: String, name: String? = nil, value: Float? = nil, color: String? = nil) {
        self.id = id
        self.name = name
        self.value = value
        self.color = color
    }
}

public struct NativePorts: Codable, Sendable, Equatable {
    public var inputs: [String]
    public var outputs: [String]
    public init(inputs: [String] = [], outputs: [String] = []) {
        self.inputs = inputs
        self.outputs = outputs
    }
}

public struct GearView: Codable, Sendable, Equatable, Identifiable {
    public var gearID: String
    public var profileID: String
    public var name: String
    public var present: Bool
    public var assignment: Assignment
    public var phase: String
    public var lease: Lease?
    public var releasingTo: String?
    public var controls: [Control]
    public var nativePorts: NativePorts
    public var error: String?
    /// 設定ポート（Roto の Serial 等）を開いて用事をしている間 true。その間 MIDI は止まる
    public var configuring: Bool?
    /// lnx が最後に選んだ setup
    public var currentSetup: Int?
    /// setup の持ち主（client_id → setup）
    public var setupOwners: [String: [Int]]?
    /// 設定ポートの用事が失敗した理由
    public var configError: String?
    public var maker: String?
    public var model: String?
    public var kind: String?
    public var capabilities: [String]?
    public var usbID: String?
    public var serial: String?
    public var firmware: String?
    public var assetID: String?
    public var midiCiPE: Bool?
    public var lastMIDISummary: String?

    public var id: String { gearID }
    public var nativeInputs: [String] { nativePorts.inputs }
    public var nativeOutputs: [String] { nativePorts.outputs }

    public var displayTitle: String {
        let mk = (maker ?? "").trimmingCharacters(in: .whitespaces)
        let md = (model ?? "").trimmingCharacters(in: .whitespaces)
        if !mk.isEmpty && !md.isEmpty {
            if md.lowercased().hasPrefix(mk.lowercased()) {
                return md
            }
            return "\(mk) \(md)"
        }
        return !md.isEmpty ? md : name
    }

    enum CodingKeys: String, CodingKey {
        case gearID = "gear_id", profileID = "profile_id", name, present, assignment, phase, lease
        case releasingTo = "releasing_to", controls, nativePorts = "native_ports", error
        case configuring, currentSetup = "current_setup", setupOwners = "setup_owners", configError = "config_error"
        case maker, model, kind, capabilities, usbID = "usb_id", serial, firmware
        case assetID = "asset_id", midiCiPE = "midi_ci_pe", lastMIDISummary = "last_midi_summary"
    }
}

public enum ControlMode: String, Codable, Sendable, Equatable {
    case cc7, cc14, nrpn7, nrpn14, programChange = "program_change", note
}

public enum KnobHaptics: Codable, Sendable, Equatable {
    case smooth(indents: [Int])
    case steps(names: [String])
    case centreIndent

    enum CodingKeys: String, CodingKey { case kind, indents, names }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "smooth":
            self = .smooth(indents: try c.decodeIfPresent([Int].self, forKey: .indents) ?? [])
        case "steps":
            self = .steps(names: try c.decode([String].self, forKey: .names))
        case "centre_indent":
            self = .centreIndent
        case let other:
            throw ProtocolFailure(code: "invalid_request", message: "unknown haptics kind \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .smooth(let indents):
            try c.encode("smooth", forKey: .kind)
            try c.encode(indents, forKey: .indents)
        case .steps(let names):
            try c.encode("steps", forKey: .kind)
            try c.encode(names, forKey: .names)
        case .centreIndent:
            try c.encode("centre_indent", forKey: .kind)
        }
    }
}

public enum SwitchAction: String, Codable, Sendable, Equatable { case push, toggle }

public struct KnobConfig: Codable, Sendable, Equatable {
    public var control: Int
    public var mode: ControlMode
    public var channel: Int
    public var param: Int
    public var nrpnAddress: Int
    public var min: Int
    public var max: Int
    public var name: String
    public var color: Int
    public var haptics: KnobHaptics

    public init(
        control: Int, mode: ControlMode, channel: Int, param: Int = 0, nrpnAddress: Int = 0,
        min: Int = 0, max: Int, name: String, color: Int, haptics: KnobHaptics
    ) {
        self.control = control
        self.mode = mode
        self.channel = channel
        self.param = param
        self.nrpnAddress = nrpnAddress
        self.min = min
        self.max = max
        self.name = name
        self.color = color
        self.haptics = haptics
    }

    enum CodingKeys: String, CodingKey {
        case control, mode, channel, param, nrpnAddress = "nrpn_address", min, max, name, color, haptics
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.control = try c.decode(Int.self, forKey: .control)
        self.mode = try c.decode(ControlMode.self, forKey: .mode)
        self.channel = try c.decode(Int.self, forKey: .channel)
        self.param = try c.decodeIfPresent(Int.self, forKey: .param) ?? 0
        self.nrpnAddress = try c.decodeIfPresent(Int.self, forKey: .nrpnAddress) ?? 0
        self.min = try c.decodeIfPresent(Int.self, forKey: .min) ?? 0
        self.max = try c.decode(Int.self, forKey: .max)
        self.name = try c.decode(String.self, forKey: .name)
        self.color = try c.decode(Int.self, forKey: .color)
        self.haptics = try c.decode(KnobHaptics.self, forKey: .haptics)
    }
}

public struct SwitchConfig: Codable, Sendable, Equatable {
    public var control: Int
    public var mode: ControlMode
    public var channel: Int
    public var param: Int
    public var nrpnAddress: Int
    public var min: Int
    public var max: Int
    public var name: String
    public var color: Int
    public var ledOn: Int
    public var ledOff: Int
    public var action: SwitchAction
    public var stepNames: [String]

    public init(
        control: Int, mode: ControlMode, channel: Int, param: Int = 0, nrpnAddress: Int = 0,
        min: Int = 0, max: Int, name: String, color: Int, ledOn: Int, ledOff: Int,
        action: SwitchAction, stepNames: [String] = []
    ) {
        self.control = control
        self.mode = mode
        self.channel = channel
        self.param = param
        self.nrpnAddress = nrpnAddress
        self.min = min
        self.max = max
        self.name = name
        self.color = color
        self.ledOn = ledOn
        self.ledOff = ledOff
        self.action = action
        self.stepNames = stepNames
    }

    enum CodingKeys: String, CodingKey {
        case control, mode, channel, param, nrpnAddress = "nrpn_address", min, max, name, color
        case ledOn = "led_on", ledOff = "led_off", action, stepNames = "step_names"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.control = try c.decode(Int.self, forKey: .control)
        self.mode = try c.decode(ControlMode.self, forKey: .mode)
        self.channel = try c.decode(Int.self, forKey: .channel)
        self.param = try c.decodeIfPresent(Int.self, forKey: .param) ?? 0
        self.nrpnAddress = try c.decodeIfPresent(Int.self, forKey: .nrpnAddress) ?? 0
        self.min = try c.decodeIfPresent(Int.self, forKey: .min) ?? 0
        self.max = try c.decode(Int.self, forKey: .max)
        self.name = try c.decode(String.self, forKey: .name)
        self.color = try c.decode(Int.self, forKey: .color)
        self.ledOn = try c.decode(Int.self, forKey: .ledOn)
        self.ledOff = try c.decode(Int.self, forKey: .ledOff)
        self.action = try c.decode(SwitchAction.self, forKey: .action)
        self.stepNames = try c.decodeIfPresent([String].self, forKey: .stepNames) ?? []
    }
}

public struct SetupContent: Codable, Sendable, Equatable {
    public var name: String
    public var knobs: [KnobConfig]
    public var switches: [SwitchConfig]
    public init(name: String, knobs: [KnobConfig] = [], switches: [SwitchConfig] = []) {
        self.name = name
        self.knobs = knobs
        self.switches = switches
    }
    enum CodingKeys: String, CodingKey { case name, knobs, switches }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        self.knobs = try c.decodeIfPresent([KnobConfig].self, forKey: .knobs) ?? []
        self.switches = try c.decodeIfPresent([SwitchConfig].self, forKey: .switches) ?? []
    }
}

public struct ServiceInfo: Codable, Sendable, Equatable {
    public var version: String
    public var executable: String
    public init(version: String, executable: String) {
        self.version = version
        self.executable = executable
    }
}

public struct ClientEntry: Codable, Sendable, Equatable, Identifiable {
    public var clientID: String
    public var displayName: String
    public var connected: Bool
    public var id: String { clientID }
    public init(clientID: String, displayName: String, connected: Bool) {
        self.clientID = clientID
        self.displayName = displayName
        self.connected = connected
    }
    enum CodingKeys: String, CodingKey {
        case clientID = "client_id", displayName = "display_name", connected
    }
}

public struct RackView: Codable, Sendable, Equatable {
    public var activeProfile: String
    public var profiles: [String]
    public var order: [String]
    public init(activeProfile: String = "default", profiles: [String] = ["default"], order: [String] = []) {
        self.activeProfile = activeProfile
        self.profiles = profiles
        self.order = order
    }
    enum CodingKeys: String, CodingKey {
        case activeProfile = "active_profile", profiles, order
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.activeProfile = try c.decodeIfPresent(String.self, forKey: .activeProfile) ?? "default"
        self.profiles = try c.decodeIfPresent([String].self, forKey: .profiles) ?? ["default"]
        self.order = try c.decodeIfPresent([String].self, forKey: .order) ?? []
    }
}

public struct Snapshot: Codable, Sendable, Equatable {
    public var sequence: UInt64
    public var protocolVersion: UInt32
    public var serverEpoch: String
    public var sessionID: String
    public var gears: [GearView]
    public var service: ServiceInfo?
    public var clients: [ClientEntry]?
    public var rack: RackView?

    enum CodingKeys: String, CodingKey {
        case sequence, protocolVersion = "protocol_version", serverEpoch = "server_epoch"
        case sessionID = "session_id", gears, service, clients, rack
    }

    public func owns(_ gear: GearView) -> Bool {
        gear.phase == "active" && gear.lease?.sessionID == sessionID
    }
}

public struct ServiceEndpoint: Codable, Sendable {
    public var protocolVersion: UInt32
    public var port: UInt16
    public var serverEpoch: String
    public var certificateDER: [UInt8]
    public var authToken: String
    public var pid: UInt32?
    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version", port, serverEpoch = "server_epoch"
        case certificateDER = "certificate_der", authToken = "auth_token", pid
    }
}

public struct ProtocolFailure: Codable, Sendable, Error, LocalizedError, Equatable {
    public var code: String
    public var message: String
    public var errorDescription: String? { "\(code): \(message)" }
}

public struct Reply: Decodable, Sendable {
    public var snapshot: Snapshot?
    public var error: ProtocolFailure?
    public func value() throws -> Snapshot {
        if let error { throw error }
        guard let snapshot else {
            throw ProtocolFailure(code: "invalid_reply", message: "snapshot missing")
        }
        return snapshot
    }
}

public enum Event: Decodable, Sendable, Equatable {
    case state(Snapshot)
    case quiesce(gearID: String, profileID: String, leaseToken: String)
    case input(
        gearID: String, leaseToken: String, sequence: UInt64, timestampNS: UInt64,
        controlID: String, valueKind: String, value: Double
    )

    enum CodingKeys: String, CodingKey {
        case kind, snapshot, gearID = "gear_id", profileID = "profile_id", leaseToken = "lease_token"
        case sequence, timestampNS = "timestamp_ns", controlID = "control_id", valueKind = "value_kind", value
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "state":
            self = .state(try c.decode(Snapshot.self, forKey: .snapshot))
        case "quiesce":
            self = .quiesce(
                gearID: try c.decode(String.self, forKey: .gearID),
                profileID: try c.decode(String.self, forKey: .profileID),
                leaseToken: try c.decode(String.self, forKey: .leaseToken)
            )
        case "input":
            self = .input(
                gearID: try c.decode(String.self, forKey: .gearID),
                leaseToken: try c.decode(String.self, forKey: .leaseToken),
                sequence: try c.decode(UInt64.self, forKey: .sequence),
                timestampNS: try c.decode(UInt64.self, forKey: .timestampNS),
                controlID: try c.decode(String.self, forKey: .controlID),
                valueKind: try c.decode(String.self, forKey: .valueKind),
                value: try c.decode(Double.self, forKey: .value)
            )
        default:
            throw ProtocolFailure(code: "unknown_event", message: "unsupported event kind")
        }
    }
}
