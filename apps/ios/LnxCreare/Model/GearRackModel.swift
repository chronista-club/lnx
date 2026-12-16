import Foundation

// Gear カタログ（gear/<id>/gear.json の意味の層）と Rack プロファイル（rack.kdl）の純粋データ・計算層（[data + calculations]）。
// Mac と iPad / iPhone の両方で共有する（spec 05 / design 07）。

struct GearCatalogEntry: Sendable, Equatable, Identifiable {
    var id: String
    var maker: String
    var model: String
    var kind: String
    var capabilities: [String]
    /// 幅 W (mm) — 将来の 3D フェイスプレート / XR 用資産メタデータ
    var widthMM: Double
    /// 奥行き D (mm)
    var depthMM: Double
    /// 高さ H (mm)
    var heightMM: Double
    /// 3D 資産（gear/<id>/<id>.blend）が存在するか
    var hasModel3D: Bool

    var displayName: String { "\(maker) \(model)" }
}

enum GearCatalog {
    static let entries: [GearCatalogEntry] = [
        GearCatalogEntry(
            id: "roto", maker: "Melbourne Instruments", model: "ROTO-CONTROL",
            kind: "knob_controller", capabilities: ["knobs", "buttons", "display", "motorized"],
            widthMM: 341, depthMM: 99, heightMM: 44, hasModel3D: true
        ),
        GearCatalogEntry(
            id: "lpd8", maker: "AKAI", model: "LPD8 mk2",
            kind: "pad_controller", capabilities: ["pads", "knobs"],
            widthMM: 306, depthMM: 81, heightMM: 34, hasModel3D: true
        ),
        GearCatalogEntry(
            id: "nanokontrol", maker: "KORG", model: "nanoKONTROL2",
            kind: "fader_controller", capabilities: ["faders", "knobs", "buttons"],
            widthMM: 325, depthMM: 83, heightMM: 30, hasModel3D: true
        ),
        GearCatalogEntry(
            id: "keystage", maker: "KORG", model: "Keystage 61",
            kind: "keyboard", capabilities: ["keys", "knobs", "display", "audio"],
            widthMM: 979, depthMM: 234, heightMM: 82, hasModel3D: true
        ),
        GearCatalogEntry(
            id: "numa", maker: "Studiologic", model: "Numa Compact X SE",
            kind: "keyboard", capabilities: ["keys", "faders", "display", "audio"],
            widthMM: 1270, depthMM: 224, heightMM: 100, hasModel3D: true
        ),
        GearCatalogEntry(
            id: "minilab", maker: "Arturia", model: "MiniLab mkII",
            kind: "keyboard", capabilities: ["keys", "pads", "knobs"],
            widthMM: 355, depthMM: 220, heightMM: 50, hasModel3D: true
        ),
        GearCatalogEntry(
            id: "fgdp", maker: "Yamaha", model: "FGDP-50",
            kind: "pad_controller", capabilities: ["pads", "buttons", "display", "audio"],
            widthMM: 223, depthMM: 223, heightMM: 51, hasModel3D: true
        ),
        GearCatalogEntry(
            id: "xtouch", maker: "Behringer", model: "X-TOUCH",
            kind: "mixer", capabilities: ["faders", "knobs", "buttons", "display", "motorized"],
            widthMM: 452, depthMM: 301, heightMM: 100, hasModel3D: true
        ),
        GearCatalogEntry(
            id: "l6max", maker: "ZOOM", model: "LiveTrak L6max",
            kind: "mixer", capabilities: ["faders", "knobs", "pads", "buttons", "display", "audio"],
            widthMM: 284, depthMM: 114, heightMM: 46.5, hasModel3D: true
        ),
        GearCatalogEntry(
            id: "zenith2", maker: "Antelope Audio", model: "Zenith 2",
            kind: "audio_interface", capabilities: ["knobs", "buttons", "audio"],
            widthMM: 135, depthMM: 130, heightMM: 60, hasModel3D: true
        ),
        GearCatalogEntry(
            id: "maru", maker: "Chronista", model: "maru",
            kind: "knob_controller", capabilities: ["knobs", "buttons", "display"],
            widthMM: 90, depthMM: 90, heightMM: 45, hasModel3D: false
        ),
    ]

    static func entry(for id: String) -> GearCatalogEntry? {
        let base = id.split(separator: "#").first.map(String.init) ?? id
        return entries.first { $0.id == base }
    }

    static func kindDisplayName(_ kind: String, in lang: AppLanguage) -> String {
        switch kind {
        case "keyboard":
            L10n.tr(lang, en: "Keyboard", ja: "キーボード", de: "Keyboard")
        case "pad_controller":
            L10n.tr(lang, en: "Pad Controller", ja: "パッド", de: "Pad-Controller")
        case "mixer":
            L10n.tr(lang, en: "Mixer", ja: "ミキサー", de: "Mixer")
        case "knob_controller":
            L10n.tr(lang, en: "Knob Controller", ja: "ノブ", de: "Knob-Controller")
        case "fader_controller":
            L10n.tr(lang, en: "Fader Controller", ja: "フェーダー", de: "Fader-Controller")
        case "audio_interface":
            L10n.tr(lang, en: "Audio Interface", ja: "オーディオ IF", de: "Audio-Interface")
        default:
            L10n.tr(lang, en: "Studio Gear", ja: "MIDI 機材", de: "Studio-Gerät")
        }
    }
}

struct RackSlotSpec: Sendable, Equatable, Identifiable {
    var gearID: String
    var assignedTo: String?

    var id: String { gearID }
}

struct RackProfileSpec: Sendable, Equatable, Identifiable {
    var name: String
    var slots: [RackSlotSpec]

    var id: String { name }
}

struct RackDocumentSpec: Sendable, Equatable {
    var activeProfile: String
    var profiles: [RackProfileSpec]

    func profile(named name: String) -> RackProfileSpec? {
        profiles.first { $0.name == name }
    }
}

enum RackKdlError: LocalizedError, Equatable {
    case missingRackHeader
    case missingActiveProfile(String)
    case invalidNode(String)

    var errorDescription: String? {
        switch self {
        case .missingRackHeader: "rack ノードが見つかりません"
        case .missingActiveProfile(let p): "指定された active プロファイルが見つかりません: \(p)"
        case .invalidNode(let line): "Rack 定義の行を解釈できません: \(line)"
        }
    }
}

/// rack.kdl / config/examples/rack-default.kdl を解釈する純粋パーサ
enum RackKdlParser {
    static func parse(_ source: String) throws -> RackDocumentSpec {
        var sawHeaderOrProfile = false
        var activeName = "default"
        var profiles: [RackProfileSpec] = []
        var currentProfileName: String?
        var currentSlots: [RackSlotSpec] = []
        var insideRackBlock = false

        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = stripLineComment(String(rawLine)).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line == "}" {
                if let pname = currentProfileName {
                    profiles.append(RackProfileSpec(name: pname, slots: currentSlots))
                    currentProfileName = nil
                    currentSlots = []
                } else if insideRackBlock {
                    insideRackBlock = false
                } else {
                    throw RackKdlError.invalidNode(line)
                }
                continue
            }

            let opensBlock = line.hasSuffix("{")
            let bodyLine = opensBlock
                ? String(line.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                : line
            let tokens = try tokenize(bodyLine)
            guard let head = tokens.first else { continue }

            switch head {
            case "active-profile" where currentProfileName == nil:
                guard !opensBlock, tokens.count == 2 else { throw RackKdlError.invalidNode(line) }
                let act = try requireQuotedOrBare(tokens[1], rawLine: line)
                guard !act.isEmpty else { throw RackKdlError.invalidNode(line) }
                activeName = act
                sawHeaderOrProfile = true
            case "rack" where currentProfileName == nil && !insideRackBlock:
                guard opensBlock else { throw RackKdlError.invalidNode(line) }
                let props = try parseProps(Array(tokens.dropFirst()), rawLine: line)
                if let act = props["active"] {
                    guard !act.isEmpty else { throw RackKdlError.invalidNode(line) }
                    activeName = act
                }
                insideRackBlock = true
                sawHeaderOrProfile = true
            case "profile" where currentProfileName == nil:
                guard opensBlock, tokens.count == 2 else { throw RackKdlError.invalidNode(line) }
                let pname = try requireQuotedOrBare(tokens[1], rawLine: line)
                guard !pname.isEmpty, !profiles.contains(where: { $0.name == pname }) else {
                    throw RackKdlError.invalidNode(line)
                }
                currentProfileName = pname
                currentSlots = []
                sawHeaderOrProfile = true
            case "unit" where currentProfileName != nil, "slot" where currentProfileName != nil:
                guard !opensBlock, tokens.count >= 2 else { throw RackKdlError.invalidNode(line) }
                let gid = try requireQuotedOrBare(tokens[1], rawLine: line)
                guard !gid.isEmpty, !currentSlots.contains(where: { $0.gearID == gid }) else {
                    throw RackKdlError.invalidNode(line)
                }
                let props = try parseProps(Array(tokens.dropFirst(2)), rawLine: line)
                let assign = props["assign"].flatMap { $0.isEmpty ? nil : $0 }
                currentSlots.append(RackSlotSpec(gearID: gid, assignedTo: assign))
            default:
                throw RackKdlError.invalidNode(line)
            }
        }

        guard sawHeaderOrProfile, currentProfileName == nil, !insideRackBlock else {
            throw sawHeaderOrProfile ? RackKdlError.invalidNode("unclosed block") : RackKdlError.missingRackHeader
        }
        if profiles.isEmpty {
            profiles.append(RackProfileSpec(name: "default", slots: []))
        }
        guard profiles.contains(where: { $0.name == activeName }) else {
            throw RackKdlError.missingActiveProfile(activeName)
        }
        return RackDocumentSpec(activeProfile: activeName, profiles: profiles)
    }

    private static func stripLineComment(_ line: String) -> String {
        var inQuotes = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            if chars[i] == "\"" { inQuotes.toggle() }
            if !inQuotes, i + 1 < chars.count, chars[i] == "/", chars[i + 1] == "/" {
                return String(chars[..<i])
            }
            i += 1
        }
        return line
    }

    private static func tokenize(_ line: String) throws -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if inQuotes { throw RackKdlError.invalidNode(line) }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static func parseProps(_ tokens: [String], rawLine: String) throws -> [String: String] {
        var out: [String: String] = [:]
        for tok in tokens {
            guard let eq = tok.firstIndex(of: "=") else {
                throw RackKdlError.invalidNode(rawLine)
            }
            let key = String(tok[..<eq])
            let val = try requireQuotedOrBare(String(tok[tok.index(after: eq)...]), rawLine: rawLine)
            guard !key.isEmpty else { throw RackKdlError.invalidNode(rawLine) }
            out[key] = val
        }
        return out
    }

    private static func requireQuotedOrBare(_ s: String, rawLine: String) throws -> String {
        if s.hasPrefix("\"") || s.hasSuffix("\"") {
            guard s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") else {
                throw RackKdlError.invalidNode(rawLine)
            }
            return String(s.dropFirst().dropLast())
        }
        return s
    }
}

enum RackPresets {
    static let exampleKDL = """
        // lnx Rack — スロット並び順とプロファイル別アプリ割り当て（KDL v2 / rack.kdl 設定例）
        active-profile "default"

        profile "default" {
            unit "fgdp" assign="vantage-point"
            unit "roto" assign="ladyland"
            unit "keystage" assign="ladyland"
            unit "l6max"
            unit "xtouch"
            unit "nanokontrol"
            unit "maru"
        }

        profile "Studio" {
            unit "l6max"
            unit "roto" assign="vantage-point"
            unit "fgdp" assign="ladyland"
            unit "keystage" assign="darknight"
            unit "xtouch" assign="ladyland"
        }
        """

    static let example: RackDocumentSpec = try! RackKdlParser.parse(exampleKDL)
}
