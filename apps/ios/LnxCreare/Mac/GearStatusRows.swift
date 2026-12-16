#if os(macOS)
import Foundation

// Gear ステータス一覧の純粋計算層（[calculations]）。
// 「挿さっている（presence）」と「担当（assignment）」と「握っている（holder）」と「phase」は別の事実なので別の列に出し、潰さない。

/// Snapshot の GearView から一覧表示に要る事実だけを写した値型
struct GearFacts: Sendable, Equatable {
    var id: String
    var name: String
    var present: Bool
    var assignedTo: String?
    var revision: UInt64
    var held: Bool
    var heldByMe: Bool
    var phase: String
    var releasingTo: String?
    var error: String?
    var releasingStuck: Bool
    var hasGearAsset: Bool
    var maker: String?
    var model: String?
    var configuring: Bool
    var currentSetup: Int?
    var configError: String?
    var kind: String
    var capabilities: [String]
    var usbID: String?
    var serial: String?
    var firmware: String?
    var midiCiPe: Bool
    var lastMidiSummary: String?

    init(
        id: String,
        name: String,
        present: Bool,
        assignedTo: String?,
        revision: UInt64,
        held: Bool,
        heldByMe: Bool = false,
        phase: String,
        releasingTo: String? = nil,
        error: String? = nil,
        releasingStuck: Bool = false,
        hasGearAsset: Bool = true,
        maker: String? = nil,
        model: String? = nil,
        configuring: Bool = false,
        currentSetup: Int? = nil,
        configError: String? = nil,
        kind: String = "custom",
        capabilities: [String] = [],
        usbID: String? = nil,
        serial: String? = nil,
        firmware: String? = nil,
        midiCiPe: Bool = false,
        lastMidiSummary: String? = nil
    ) {
        self.id = id
        self.name = name
        self.present = present
        self.assignedTo = assignedTo
        self.revision = revision
        self.held = held
        self.heldByMe = heldByMe
        self.phase = phase
        self.releasingTo = releasingTo
        self.error = error
        self.releasingStuck = releasingStuck
        self.hasGearAsset = hasGearAsset
        self.maker = maker
        self.model = model
        self.configuring = configuring
        self.currentSetup = currentSetup
        self.configError = configError
        self.kind = kind
        self.capabilities = capabilities
        self.usbID = usbID
        self.serial = serial
        self.firmware = firmware
        self.midiCiPe = midiCiPe
        self.lastMidiSummary = lastMidiSummary
    }

    /// 一覧に出す名前: 「KORG Keystage 61」のように「どこの何か」。gear.json が無ければ snapshot の名前
    var displayName: String {
        if let maker, let model { return "\(maker) \(model)" }
        return model ?? name
    }
}

enum GearRowTone: Sendable, Equatable {
    case normal
    case quiet
    case attention

    var rank: Int {
        switch self {
        case .attention: 0
        case .normal: 1
        case .quiet: 2
        }
    }
}

/// Gear ステータス一覧の 1 行。文言と並べ順はここで決める（画面は並べるだけ）
struct GearRow: Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    var maker: String?
    var model: String
    var kind: String
    var capabilities: [String]
    var usbID: String?
    var serial: String?
    var firmware: String?
    var midiCiPe: Bool
    var lastMidiSummary: String?
    var presence: String
    var assignment: String
    var holder: String
    var phase: String
    var note: String?
    var tone: GearRowTone
    var revision: UInt64
}

func gearStatusRows(_ gears: [GearFacts]) -> [GearRow] {
    var nameCount: [String: Int] = [:]
    for g in gears { nameCount[g.displayName, default: 0] += 1 }
    return gears.map { g in
        var notes: [String] = []
        var tone: GearRowTone = .normal
        if g.phase == "error" || g.error != nil {
            tone = .attention
            notes.append(g.error ?? "エラー")
        }
        if let configError = g.configError {
            tone = .attention
            notes.append("設定エラー: \(configError)")
        }
        if g.configuring {
            notes.append("設定中…")
        }
        if let setup = g.currentSetup {
            notes.append(String(format: "SETUP %02d", setup + 1))
        }
        if g.releasingStuck {
            tone = .attention
            notes.append("引き継ぎが止まっています（\(g.releasingTo ?? "?") へ）")
        }
        if let to = g.assignedTo, g.present, !g.held, g.phase == "waiting" {
            notes.append("\(to) が接続していません")
        }
        if !g.present {
            tone = tone == .attention ? .attention : .quiet
        }
        if !g.hasGearAsset {
            notes.append("模型なし")
        }

        let holder: String
        if g.held {
            holder = g.heldByMe ? "この画面" : (g.assignedTo ?? "？")
        } else {
            holder = "—"
        }
        let phase = g.phase == "releasing" ? "releasing → \(g.releasingTo ?? "?")" : g.phase
        let dup = (nameCount[g.displayName] ?? 0) > 1
        let shownName = dup ? "\(g.displayName)（\(g.id)）" : g.displayName
        let baseModel = g.model ?? g.name
        return GearRow(
            id: g.id,
            name: shownName,
            maker: g.maker,
            model: dup ? "\(baseModel)（\(g.id)）" : baseModel,
            kind: g.kind,
            capabilities: g.capabilities,
            usbID: g.usbID,
            serial: g.serial,
            firmware: g.firmware,
            midiCiPe: g.midiCiPe,
            lastMidiSummary: g.lastMidiSummary,
            presence: g.present ? "挿さっている" : "見当たらない",
            assignment: g.assignedTo ?? "なし",
            holder: holder,
            phase: phase,
            note: notes.isEmpty ? nil : notes.joined(separator: " / "),
            tone: tone,
            revision: g.revision
        )
    }
    .sorted { a, b in
        if a.tone != b.tone { return a.tone.rank < b.tone.rank }
        if (a.presence == "挿さっている") != (b.presence == "挿さっている") {
            return a.presence == "挿さっている"
        }
        return a.name < b.name
    }
}

/// gear.json から maker / model を読む純粋関数
func makerAndModel(fromGearJSON json: [String: Any]) -> (maker: String?, model: String?) {
    (json["maker"] as? String, json["model"] as? String)
}

enum GearPhaseTone: Sendable, Equatable {
    case off, waiting, active, releasing, error
}

func gearPhaseTone(_ phase: String) -> GearPhaseTone {
    switch phase {
    case "active": return .active
    case "waiting": return .waiting
    case "error": return .error
    default:
        return phase.hasPrefix("releasing") ? .releasing : .off
    }
}

/// client_id（`vp` / `ladyland`）と bundle id の末尾（`tech.anycreative.vp` / `club.chronista.ladyland`）を照合する
func bundleMatchesClient(bundleID: String, clientID: String) -> Bool {
    let last = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    return last.lowercased() == clientID.lowercased()
}

extension GearRow {
    func displayAssignment(in lang: AppLanguage) -> String {
        if assignment == "なし" {
            return L10n.tr(lang, en: "None", ja: "なし", de: "Keine")
        }
        return assignment
    }

    func displayHolder(in lang: AppLanguage) -> String {
        if holder == "この画面" {
            return L10n.tr(lang, en: "This window", ja: "この画面", de: "Dieses Fenster")
        }
        return holder
    }

    func displayNote(in lang: AppLanguage) -> String? {
        guard let note, lang != .ja else { return note }
        let parts = note.components(separatedBy: " / ").map { part -> String in
            if part == "エラー" {
                return L10n.tr(lang, en: "Error", ja: part, de: "Fehler")
            }
            if part == "設定中…" {
                return L10n.tr(lang, en: "Configuring…", ja: part, de: "Konfiguriere…")
            }
            if part == "模型なし" {
                return L10n.tr(lang, en: "No 3D model", ja: part, de: "Kein 3D-Modell")
            }
            if part.hasPrefix("設定エラー: ") {
                let detail = String(part.dropFirst("設定エラー: ".count))
                return L10n.tr(lang, en: "Config error: \(detail)", ja: part, de: "Konfig.-Fehler: \(detail)")
            }
            if part.hasSuffix(" が接続していません") {
                let app = String(part.dropLast(" が接続していません".count))
                return L10n.tr(lang, en: "\(app) not connected", ja: part, de: "\(app) nicht verbunden")
            }
            if part.hasPrefix("引き継ぎが止まっています（"), part.hasSuffix(" へ）") {
                let mid = part.dropFirst("引き継ぎが止まっています（".count).dropLast(" へ）".count)
                return L10n.tr(lang, en: "Handoff stalled (to \(mid))", ja: part, de: "Übergabe hängt (an \(mid))")
            }
            return part
        }
        return parts.joined(separator: " / ")
    }
}
#endif
