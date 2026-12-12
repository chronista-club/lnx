import Foundation
import UnisonClient

// MARK: - Gear Surface Spec & Live Console Models (mirrors crates/lnx-surface & crates/lnx-server/src/console.rs)

enum SurfaceControlKind: String, Codable, Sendable, Equatable {
    case fader
    case toggle
    case knob
    case selector
    case trigger
}

enum SurfaceTaperKind: String, Codable, Sendable, Equatable {
    case linear
    case l6Audio = "l6_audio"
    case centerEq = "center_eq"
    case centerPan = "center_pan"
}

struct SurfaceControlSpec: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var kind: SurfaceControlKind
    var section: String
    var label: String
    var unit: String?
    var min: Double
    var max: Double
    var step: Double
    var defaultValue: Double
    var cc: UInt8?
    var note: UInt8?
    var programChange: Bool
    var taper: SurfaceTaperKind
    var accent: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, kind, section, label, unit, min, max, step, cc, note, taper, accent
        case defaultValue = "default_value"
        case programChange = "program_change"
    }

    func formattedValue(_ raw: Double) -> String {
        switch kind {
        case .toggle:
            return raw >= 0.5 ? "ON" : "OFF"
        case .selector, .trigger:
            return String(Int(raw.rounded()))
        case .fader, .knob:
            if taper == .l6Audio && raw <= -65.0 {
                return "-∞ dB"
            }
            if let unit {
                if unit == "dB" && raw > 0.04 {
                    return String(format: "+%.1f %@", raw, unit)
                }
                return String(format: "%.1f %@", raw, unit)
            }
            if taper == .centerPan {
                let p = Int(raw.rounded())
                if p == 0 { return "C" }
                return p < 0 ? "L\(abs(p))" : "R\(p)"
            }
            return String(format: "%.0f", raw)
        }
    }
}

struct SurfaceStripSpec: Codable, Sendable, Equatable, Identifiable {
    var index: UInt8
    var label: String
    var accent: String?
    var controls: [SurfaceControlSpec]

    var id: UInt8 { index }
}

struct SurfaceMasterSpec: Codable, Sendable, Equatable {
    var label: String?
    var controls: [SurfaceControlSpec]
}

struct SurfaceSpec: Codable, Sendable, Equatable {
    var id: String
    var title: String
    var midiChannel: UInt8
    var strips: [SurfaceStripSpec]
    var master: SurfaceMasterSpec?

    enum CodingKeys: String, CodingKey {
        case id, title, strips, master
        case midiChannel = "midi_channel"
    }

    var allControls: [SurfaceControlSpec] {
        strips.flatMap(\.controls) + (master?.controls ?? [])
    }

    func control(id: String) -> SurfaceControlSpec? {
        allControls.first { $0.id == id }
    }
}

enum ControlEditMode: String, Codable, Sendable, Equatable {
    case set
    case delta
}

struct ControlEdit: Codable, Sendable, Equatable {
    var controlId: String
    var mode: ControlEditMode
    var value: Double

    enum CodingKeys: String, CodingKey {
        case controlId = "control_id"
        case mode, value
    }
}

struct ConsoleSnapshot: Codable, Sendable, Equatable {
    var gearId: String
    var spec: SurfaceSpec
    var values: [String: Double]
    var hardwarePresent: Bool
    var leasedByOther: String?
    var agentAvailable: Bool
    var revision: UInt64
    var scriptError: String?

    enum CodingKeys: String, CodingKey {
        case gearId = "gear_id"
        case spec, values, revision
        case hardwarePresent = "hardware_present"
        case leasedByOther = "leased_by_other"
        case agentAvailable = "agent_available"
        case scriptError = "script_error"
    }

    func value(for control: SurfaceControlSpec) -> Double {
        values[control.id] ?? control.defaultValue
    }
}

// MARK: - Unison `console` channel definitions (crates/lnx-server/schemas/lnx.kdl)

struct ConsoleChannel: StreamChannelMeta {
    static let name = "console"
    typealias Event = ConsoleWireEventEnvelope
}

struct ConsoleWireEventEnvelope: Codable, Sendable, Equatable {
    var kind: String
    var payload: ConsoleWireEventPayload
}

struct ConsoleWireEventPayload: Codable, Sendable, Equatable {
    var snapshot: ConsoleSnapshot?
    var summary: String?
    var requestId: String?
    var gearId: String?
    var prompt: String?
    var prefix: String?
    var locale: String?

    enum CodingKeys: String, CodingKey {
        case snapshot, summary, prompt, prefix, locale
        case requestId = "request_id"
        case gearId = "gear_id"
    }
}

struct GetSurfaceRequest: UnisonRequest {
    static let method = "GetSurface"
    typealias Response = GetSurfaceResponse
    var gearId: String

    enum CodingKeys: String, CodingKey {
        case gearId = "gear_id"
    }
}

struct GetSurfaceResponse: Codable, Sendable, Equatable {
    var snapshot: ConsoleSnapshot?
    var error: String?
}

struct ApplyEditsRequest: UnisonRequest {
    static let method = "ApplyEdits"
    typealias Response = ApplyEditsResponse
    var gearId: String
    var edits: [ControlEdit]
    var source: String?

    enum CodingKeys: String, CodingKey {
        case gearId = "gear_id"
        case edits, source
    }
}

struct ApplyEditsResponse: Codable, Sendable, Equatable {
    var ok: Bool
    var summary: String
    var error: String?
    var snapshot: ConsoleSnapshot?
}

struct AskAgentRequest: UnisonRequest {
    static let method = "AskAgent"
    typealias Response = AskAgentResponse
    var gearId: String
    var prompt: String
    var locale: String

    enum CodingKeys: String, CodingKey {
        case gearId = "gear_id"
        case prompt, locale
    }
}

struct AskAgentResponse: Codable, Sendable, Equatable {
    var ok: Bool
    var reply: String
    var summary: String
    var error: String?
    var snapshot: ConsoleSnapshot?
}

struct RegisterAgentRequest: UnisonRequest {
    static let method = "RegisterAgent"
    typealias Response = RegisterAgentResponse
    var name: String
}

struct RegisterAgentResponse: Codable, Sendable, Equatable {
    var ok: Bool
}

struct SubmitAgentPlanRequest: UnisonRequest {
    static let method = "SubmitAgentPlan"
    typealias Response = SubmitAgentPlanResponse
    var requestId: String
    var ok: Bool
    var reply: String
    var edits: [ControlEdit]
    var error: String?

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case ok, reply, edits, error
    }
}

struct SubmitAgentPlanResponse: Codable, Sendable, Equatable {
    var ok: Bool
}

struct CheckCallRequest: UnisonRequest {
    static let method = "CheckCall"
    typealias Response = CheckCallResponse
    var prefix: String
    var locale: String
}

struct CheckCallResponse: Codable, Sendable, Equatable {
    var ok: Bool
    var addressed: Bool
    var probability: Double?
    var provider: String
    var error: String?
}

struct SubmitCallCheckRequest: UnisonRequest {
    static let method = "SubmitCallCheck"
    typealias Response = SubmitCallCheckResponse
    var requestId: String
    var ok: Bool
    var addressed: Bool
    var probability: Double?
    var provider: String
    var error: String?

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case ok, addressed, probability, provider, error
    }
}

struct SubmitCallCheckResponse: Codable, Sendable, Equatable {
    var ok: Bool
}
