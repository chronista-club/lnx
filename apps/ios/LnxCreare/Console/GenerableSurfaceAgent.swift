import Foundation
import FoundationModels

// MARK: - Apple FoundationModels @Generable Surface Planner (design 05)

@Generable
struct GenerableControlEdit: Equatable, Sendable {
    @Guide(description: "Exact control_id from the active Gear Surface schema (for example: track.1.volume, track.2.mute, track.3.eq_low, master.volume, scene)")
    var controlId: String

    @Guide(description: "Use 'delta' for relative changes like +3 dB or -2 dB, and 'set' for absolute targets like -6 dB, mute ON (1) / OFF (0), or scene 2", .anyOf(["set", "delta"]))
    var mode: String

    @Guide(description: "Numeric amount in the control's unit (e.g. 3.0 for +3 dB, -3.0 for -3 dB, 1.0 for Mute ON, 0.0 for Mute OFF, 2.0 for Scene 2)")
    var value: Double
}

@Generable
struct GenerableSurfacePlan: Equatable, Sendable {
    @Guide(description: "Ordered list of control edits to apply to the Gear Surface. Empty if the user is only asking a status question.")
    var edits: [GenerableControlEdit]

    @Guide(description: "Short, friendly spoken/chat reply in the user's language confirming what was changed or answering their question.")
    var reply: String
}

enum SurfacePlanSanitizer {
    static func instructions(for snapshot: ConsoleSnapshot, locale: String) -> String {
        var lines: [String] = []
        lines.append("You are 'リンク' (Link), the on-device mixer engineer agent for lnx (\(snapshot.spec.title)).")
        lines.append("Translate the musician's natural voice or text request into exact control edits using ONLY the control_ids listed below.")
        lines.append("Rules:")
        lines.append("- Never output raw MIDI CC numbers (0..127); always use the control's semantic unit (e.g. dB, 1/0 for toggle, 1..8 for scene).")
        lines.append("- For relative phrasing ('3dB上げて', 'up 3 dB', '少し下げて' = -1.5 dB, 'もう少し上げて' = +1.5 dB), set mode = 'delta'.")
        lines.append("- For absolute phrasing ('-6dBにして', 'mute track 2' = 1.0, 'unmute' = 0.0, 'scene 3' = 3.0), set mode = 'set'.")
        lines.append("- Reply concisely in language code '\(locale)'.")
        lines.append("")
        lines.append("Active Gear Surface Controls & Live Hardware-Synced Values:")

        for strip in snapshot.spec.strips {
            lines.append("[\(strip.label) (strip \(strip.index))]")
            for ctrl in strip.controls {
                let cur = snapshot.value(for: ctrl)
                let unitSuffix = ctrl.unit.map { " \($0)" } ?? ""
                lines.append(
                    "  - \(ctrl.id) (\(ctrl.kind.rawValue), \(ctrl.label), range \(ctrl.min)..\(ctrl.max)\(unitSuffix)): current = \(String(format: "%.1f", cur))\(unitSuffix)"
                )
            }
        }
        if let master = snapshot.spec.master {
            lines.append("[\(master.label ?? "Master")]")
            for ctrl in master.controls {
                let cur = snapshot.value(for: ctrl)
                let unitSuffix = ctrl.unit.map { " \($0)" } ?? ""
                lines.append(
                    "  - \(ctrl.id) (\(ctrl.kind.rawValue), \(ctrl.label), range \(ctrl.min)..\(ctrl.max)\(unitSuffix)): current = \(String(format: "%.1f", cur))\(unitSuffix)"
                )
            }
        }
        return lines.joined(separator: "\n")
    }

    static func sanitize(_ plan: GenerableSurfacePlan, against spec: SurfaceSpec) -> [ControlEdit] {
        var valid: [ControlEdit] = []
        for item in plan.edits {
            guard item.value.isFinite else { continue }
            guard let ctrl = spec.control(id: item.controlId) else { continue }
            let editMode: ControlEditMode = item.mode.lowercased() == "delta" ? .delta : .set
            let boundedVal: Double
            switch editMode {
            case .set:
                if ctrl.taper == .l6Audio && item.value <= -65.0 {
                    boundedVal = -90.0
                } else {
                    boundedVal = min(max(item.value, ctrl.min), ctrl.max)
                }
            case .delta:
                let span = abs(ctrl.max - ctrl.min)
                boundedVal = min(max(item.value, -span), span)
            }
            valid.append(ControlEdit(controlId: ctrl.id, mode: editMode, value: boundedVal))
        }
        return valid
    }
}

enum GenerableSurfaceAgentError: LocalizedError {
    case modelUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .modelUnavailable(let detail):
            return detail
        }
    }
}

enum GenerableSurfaceAgent {
    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability {
            return true
        }
        return false
    }

    static func availabilityDetail(language: AppLanguage) -> String {
        switch SystemLanguageModel.default.availability {
        case .available:
            return switch language {
            case .en: "On-device Apple Intelligence (@Generable) ready"
            case .ja: "オンデバイス Apple Intelligence (@Generable) 準備完了"
            case .de: "On-Device Apple Intelligence (@Generable) bereit"
            }
        case .unavailable(let reason):
            return switch language {
            case .en: "Apple Intelligence is unavailable (\(reason)). Enable Apple Intelligence in System Settings to use voice/chat AI."
            case .ja: "Apple Intelligence が現在利用できません（\(reason)）。システム設定で Apple Intelligence を有効にすると声・チャット AI が動作します。"
            case .de: "Apple Intelligence ist nicht verfügbar (\(reason)). Bitte in den Systemeinstellungen aktivieren."
            }
        }
    }

    static func plan(
        prompt: String,
        snapshot: ConsoleSnapshot,
        locale: String
    ) async throws -> (edits: [ControlEdit], reply: String) {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            let lang = AppLanguage(rawValue: locale) ?? .ja
            throw GenerableSurfaceAgentError.modelUnavailable(availabilityDetail(language: lang))
        }
        let instructions = SurfacePlanSanitizer.instructions(for: snapshot, locale: locale)
        let session = LanguageModelSession(model: model, instructions: instructions)
        let response = try await session.respond(to: prompt, generating: GenerableSurfacePlan.self)
        let generated = response.content
        let edits = SurfacePlanSanitizer.sanitize(generated, against: snapshot.spec)
        return (edits, generated.reply)
    }
}
