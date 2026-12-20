import CoreGraphics
import Foundation
import UnisonClient

// MARK: - 4-Tier Field Address & Scope (mirrors crates/lnx-server/src/field_hub.rs)

enum FieldScope: String, Codable, Sendable, Equatable, CaseIterable {
    case loopback
    case lan
    case hubShared = "hub_shared"
    case hubPublic = "hub_public"

    var isHubPublishable: Bool {
        switch self {
        case .loopback, .lan: false
        case .hubShared, .hubPublic: true
        }
    }

    func badgeLabel(in lang: AppLanguage) -> String {
        switch self {
        case .loopback:
            L10n.tr(lang, en: "Local Loopback", ja: "手元限定 (Loopback)", de: "Lokal (Loopback)")
        case .lan:
            L10n.tr(lang, en: "Studio LAN", ja: "スタジオ LAN 招待", de: "Studio-LAN")
        case .hubShared:
            L10n.tr(lang, en: "Hub Shared", ja: "Hub 招待制", de: "Hub Geteilt")
        case .hubPublic:
            L10n.tr(lang, en: "Hub Public", ja: "Hub 公開ワールド", de: "Hub Öffentlich")
        }
    }
}

struct FieldAddress: Sendable, Equatable, Hashable {
    var owner: String
    var name: String

    static let defaultStudio = FieldAddress(owner: "", name: "studio")

    static func parse(_ raw: String) -> FieldAddress? {
        guard !raw.isEmpty,
              !raw.unicodeScalars.contains(where: { $0.properties.isWhitespace })
        else { return nil }
        let scalars = Array(raw.unicodeScalars)
        let hashIndices = scalars.indices.filter { scalars[$0] == "#" }
        guard hashIndices.count == 1 else { return nil }
        let idx = hashIndices[0]
        let prefix = String(String.UnicodeScalarView(scalars[..<idx]))
        let name = String(String.UnicodeScalarView(scalars[(idx + 1)...]))
        guard !name.isEmpty, !name.unicodeScalars.contains("@") else { return nil }

        let owner: String
        if prefix.isEmpty {
            owner = ""
        } else if prefix.unicodeScalars.first == "@" {
            let stripped = String(prefix.unicodeScalars.dropFirst())
            guard !stripped.isEmpty, !stripped.unicodeScalars.contains("@") else { return nil }
            owner = stripped
        } else {
            return nil
        }
        return FieldAddress(owner: owner, name: name)
    }

    var canonical: String {
        owner.isEmpty ? "#\(name)" : "@\(owner)#\(name)"
    }

    var scope: FieldScope {
        if owner.isEmpty { return .loopback }
        if owner == "world" { return .hubPublic }
        let lower = owner.lowercased()
        if lower.hasSuffix(".local") || !Self.matchesHubHandle(owner) {
            return .lan
        }
        return .hubShared
    }

    var isHubPublishable: Bool { scope.isHubPublishable }

    private static func matchesHubHandle(_ owner: String) -> Bool {
        let utf8 = Array(owner.utf8)
        guard (1...31).contains(utf8.count) else { return false }
        let first = utf8[0]
        let isLowerOrDigit = { (b: UInt8) in (b >= 97 && b <= 122) || (b >= 48 && b <= 57) }
        guard isLowerOrDigit(first) else { return false }
        return utf8.dropFirst().allSatisfy { isLowerOrDigit($0) || $0 == 45 }
    }
}

// MARK: - Dynamic JSON Value for `club-field` SSOT Slots

indirect enum FieldJSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([FieldJSONValue])
    case object([String: FieldJSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let d = try? container.decode(Double.self) {
            self = .number(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([FieldJSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: FieldJSONValue].self) {
            self = .object(obj)
        } else {
            self = .null
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let b):
            try container.encode(b)
        case .number(let d):
            if let exact = Int64(exactly: d) {
                try container.encode(exact)
            } else {
                try container.encode(d)
            }
        case .string(let s):
            try container.encode(s)
        case .array(let arr):
            try container.encode(arr)
        case .object(let obj):
            try container.encode(obj)
        }
    }

    static func parseUserInput(_ text: String) -> FieldJSONValue {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return .string(text)
        }
        if let decoded = try? JSONDecoder().decode(FieldJSONValue.self, from: data) {
            return decoded
        }
        return .string(trimmed)
    }

    var compactJSONString: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
              let str = String(data: data, encoding: .utf8)
        else {
            return "null"
        }
        return str
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let d) = self { return d }
        return nil
    }

    var intValue: Int? {
        if case .number(let d) = self, d.isFinite {
            return Int(exactly: d.rounded(.towardZero))
        }
        return nil
    }

    var uint64Value: UInt64? {
        if case .number(let d) = self, d.isFinite, d >= 0 {
            return UInt64(exactly: d.rounded(.towardZero))
        }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var objectValue: [String: FieldJSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }
}

// MARK: - Wire Models for `field` channel (`crates/lnx-server/schemas/lnx.kdl`)

struct FieldSlotView: Codable, Sendable, Equatable {
    var rev: UInt64
    var value: FieldJSONValue
}

struct FieldViewSnapshot: Codable, Sendable, Equatable {
    var target: String
    var scope: FieldScope
    var hubPublishable: Bool
    var endpoint: String
    var lanInviteAddress: String
    var connected: Bool
    var place: String?
    var life: UInt64?
    var daemonInstalled: Bool
    var daemonRunning: Bool
    var slots: [String: FieldSlotView]
    var lastError: String?

    enum CodingKeys: String, CodingKey {
        case target, scope, endpoint, connected, place, life, slots
        case hubPublishable = "hub_publishable"
        case lanInviteAddress = "lan_invite_address"
        case daemonInstalled = "daemon_installed"
        case daemonRunning = "daemon_running"
        case lastError = "last_error"
    }

    static func empty(target: String = "#studio") -> FieldViewSnapshot {
        let addr = FieldAddress.parse(target) ?? .defaultStudio
        return FieldViewSnapshot(
            target: addr.canonical,
            scope: addr.scope,
            hubPublishable: addr.isHubPublishable,
            endpoint: "[::1]:7879",
            lanInviteAddress: "@mac.local#\(addr.name)",
            connected: false,
            place: nil,
            life: nil,
            daemonInstalled: false,
            daemonRunning: false,
            slots: [:],
            lastError: nil
        )
    }
}

// MARK: - `club-field` SSOT Domain Model (Sound 4 Stems × Vision 2 Nodes -> Field SSOT)

enum FieldSoundStem: String, CaseIterable, Identifiable, Sendable {
    case guitar
    case bass
    case drums
    case kbd

    var id: String { rawValue }
    var slotName: String { "sound.\(rawValue)" }

    var title: String {
        switch self {
        case .guitar: "Guitar"
        case .bass: "Bass"
        case .drums: "Drums"
        case .kbd: "Kbd"
        }
    }

    var accentHex: String {
        switch self {
        case .guitar: "#F59E0B"
        case .bass: "#8B5CF6"
        case .drums: "#EF4444"
        case .kbd: "#06B6D4"
        }
    }
}

struct FieldStemState: Identifiable, Sendable, Equatable {
    var stem: FieldSoundStem
    var level: Double
    var peak: Double
    var muted: Bool
    var voices: Int
    var activeName: String?
    var rev: UInt64?

    var id: String { stem.id }
    var isPresent: Bool { rev != nil }
}

enum FieldVisionKind: String, CaseIterable, Identifiable, Sendable {
    case camera
    case light

    var id: String { rawValue }
    var slotName: String { "vision.\(rawValue)" }

    var title: String {
        switch self {
        case .camera: "Camera"
        case .light: "Light"
        }
    }
}

struct FieldSSOTProjection: Sendable, Equatable {
    var stems: [FieldStemState]
    var bpm: Double?
    var isPlaying: Bool?
    var storyBeat: Double?
    var cameraRig: String?
    var cameraRev: UInt64?
    var lightCeiling: Double?
    var lightFloor: Double?
    var lightBlackout: Bool
    var lightReleased: Bool
    var lightRev: UInt64?
    var latestCueSeq: UInt64?
    var latestCueKind: String?
    var latestCueLabel: String?

    func stem(_ kind: FieldSoundStem) -> FieldStemState {
        stems.first { $0.stem == kind }
            ?? FieldStemState(stem: kind, level: 0, peak: 0, muted: false, voices: 0, activeName: nil, rev: nil)
    }

    static func extract(from slots: [String: FieldSlotView]) -> FieldSSOTProjection {
        let stems: [FieldStemState] = FieldSoundStem.allCases.map { stem in
            guard let slot = slots[stem.slotName],
                  let obj = slot.value.objectValue
            else {
                return FieldStemState(
                    stem: stem,
                    level: 0,
                    peak: 0,
                    muted: false,
                    voices: 0,
                    activeName: nil,
                    rev: nil
                )
            }
            let level = max(0, min(1, obj["level"]?.doubleValue ?? 0))
            let peak = max(0, min(1, obj["peak"]?.doubleValue ?? level))
            let muted = obj["muted"]?.boolValue ?? false
            let voices = max(0, obj["voices"]?.intValue ?? 0)
            let active = obj["active"]?.stringValue
            return FieldStemState(
                stem: stem,
                level: level,
                peak: peak,
                muted: muted,
                voices: voices,
                activeName: active,
                rev: slot.rev
            )
        }

        var bpm: Double?
        var isPlaying: Bool?
        var storyBeat: Double?
        if let pulse = slots[".pulse"]?.value.objectValue {
            if let rawBPM = pulse["bpm"]?.doubleValue, rawBPM > 0, rawBPM <= 1000 {
                bpm = rawBPM
            }
            isPlaying = pulse["playing"]?.boolValue
            storyBeat = pulse["story_beat"]?.doubleValue
        }

        let camSlot = slots["vision.camera"]
        let cameraRig = camSlot?.value.objectValue?["rig"]?.stringValue ?? camSlot?.value.stringValue

        let lightSlot = slots["vision.light"]
        let lightObj = lightSlot?.value.objectValue
        let lightReleased = lightObj?["released"]?.boolValue ?? false
        let lightBlackout = lightObj?["blackout"]?.boolValue ?? false
        let lightCeiling = lightObj?["ceiling"]?.doubleValue
        let lightFloor = lightObj?["floor"]?.doubleValue

        var cueSeq: UInt64?
        var cueKind: String?
        var cueLabel: String?
        if let cue = slots[".cue"]?.value.objectValue {
            cueSeq = cue["seq"]?.uint64Value
            cueKind = cue["kind"]?.stringValue
            cueLabel = cue["label"]?.stringValue
        }

        return FieldSSOTProjection(
            stems: stems,
            bpm: bpm,
            isPlaying: isPlaying,
            storyBeat: storyBeat,
            cameraRig: cameraRig,
            cameraRev: camSlot?.rev,
            lightCeiling: lightCeiling,
            lightFloor: lightFloor,
            lightBlackout: lightBlackout,
            lightReleased: lightReleased,
            lightRev: lightSlot?.rev,
            latestCueSeq: cueSeq,
            latestCueKind: cueKind,
            latestCueLabel: cueLabel
        )
    }

    /// 次の `.cue` 送出用の単調増加 `seq` を採番する（固定値や 0 を送らない）
    func nextCueSequence(localFloor: UInt64) -> UInt64 {
        max(latestCueSeq ?? 0, localFloor) + 1
    }
}

// MARK: - Pure Orthogonal Harness Layout (`FieldFlowLayoutMath`)

enum FieldFlowNodeID: Hashable, Sendable {
    case sound(FieldSoundStem)
    case vision(FieldVisionKind)
    case fieldSSOT
}

struct FieldFlowCable: Identifiable, Sendable, Equatable {
    var id: String
    var source: FieldFlowNodeID
    /// 4 orthogonal waypoints: [outputPort, (laneX, outY), (laneX, inY), inputPort]
    var points: [CGPoint]
    var isVision: Bool
}

struct FieldFlowLayout: Sendable, Equatable {
    var canvasSize: CGSize
    var sourceFrames: [FieldFlowNodeID: CGRect]
    var destinationFrame: CGRect
    var soundHeaderOrigin: CGPoint
    var visionHeaderOrigin: CGPoint
    var cables: [FieldFlowCable]
    var bendRadius: CGFloat
}

enum FieldFlowLayoutMath {
    static let lanePitch: CGFloat = 8.0
    static let bendRadius: CGFloat = 6.0

    /// 左列（Sound 4 パート + Vision 2 ノード）──中央直交ダクト（6 本）──▶ 右列（`club-field` SSOT ノード）の純粋幾何計算
    static func compute(availableWidth: CGFloat) -> FieldFlowLayout {
        let width = max(availableWidth, 560)
        let horizontalPad: CGFloat = 16
        let ductMinWidth: CGFloat = 88
        let usable = width - horizontalPad * 2 - ductMinWidth
        let sourceWidth = min(256, max(176, floor(usable * 0.44 / 8) * 8))
        let destWidth = min(336, max(224, floor(usable * 0.56 / 8) * 8))

        let leftX = horizontalPad
        let rightX = width - horizontalPad - destWidth

        let cardHeight: CGFloat = 56
        let rowGap: CGFloat = 10
        let headerHeight: CGFloat = 20

        var frames: [FieldFlowNodeID: CGRect] = [:]
        var orderedSources: [(id: FieldFlowNodeID, isVision: Bool)] = []

        var y: CGFloat = 16
        let soundHeaderOrigin = CGPoint(x: leftX, y: y)
        y += headerHeight + 6

        for stem in FieldSoundStem.allCases {
            let id = FieldFlowNodeID.sound(stem)
            frames[id] = CGRect(x: leftX, y: y, width: sourceWidth, height: cardHeight)
            orderedSources.append((id, false))
            y += cardHeight + rowGap
        }

        y += 14
        let visionHeaderOrigin = CGPoint(x: leftX, y: y)
        y += headerHeight + 6

        for vis in FieldVisionKind.allCases {
            let id = FieldFlowNodeID.vision(vis)
            frames[id] = CGRect(x: leftX, y: y, width: sourceWidth, height: cardHeight)
            orderedSources.append((id, true))
            y += cardHeight + rowGap
        }

        let totalLeftBottom = y - rowGap + 16
        let destHeight: CGFloat = 264
        let canvasHeight = max(totalLeftBottom, destHeight + 32)
        let destY = floor(((canvasHeight - destHeight) * 0.5) / 8) * 8
        let destinationFrame = CGRect(x: rightX, y: destY, width: destWidth, height: destHeight)

        // 右列 SSOT ノード左端の入力ポート（上流 Y 昇順で 12pt ピッチ整列 → ねじれ交差ゼロ）
        let portCount = orderedSources.count
        let portPitch: CGFloat = 12
        let portGroupHeight = CGFloat(portCount - 1) * portPitch
        let firstPortY = destinationFrame.midY - portGroupHeight * 0.5
        let inputPortYs: [CGFloat] = (0..<portCount).map { idx in
            firstPortY + CGFloat(idx) * portPitch
        }

        // ダクト中央に垂直レーンを配置。下り (outY <= inY) は左から外へ、上り (outY > inY) も重ならない独立レーンを割当
        // 入れ子括弧順: 下りは下にあるソースほど内側（右寄り）、上りは上にあるソースほど内側（右寄り）にすると直交線が 0 交差になる！
        let ductLeft = leftX + sourceWidth
        let ductRight = rightX
        let ductCenter = (ductLeft + ductRight) * 0.5

        var downIndices: [Int] = []
        var upIndices: [Int] = []
        for idx in 0..<portCount {
            let srcRect = frames[orderedSources[idx].id]!
            let outY = srcRect.midY
            let inY = inputPortYs[idx]
            if outY <= inY {
                downIndices.append(idx)
            } else {
                upIndices.append(idx)
            }
        }

        // 下りケーブル: idx が大きい（下側）ほど右（destination 寄り）、idx が小さい（上側）ほど左
        // 上りケーブル: idx が小さい（上側）ほど右（destination 寄り）、idx が大きい（下側）ほど左
        // これにより全ケーブルが完全な入れ子 (( )) になり、交差数 = 0 かつ平行線クリアランス >= lanePitch が保証される！
        var laneXByIndex: [Int: CGFloat] = [:]
        let totalLanes = portCount
        let firstLaneX = ductCenter - CGFloat(totalLanes - 1) * lanePitch * 0.5

        // 左側のレーン群を下りの外側→内側、右側のレーン群を上りの外側→内側ではなく、
        // 下りと上りの Y 区間は互いに素（下りはすべて midY より上、上りはすべて midY より下）なので、
        // 6 本すべてにユニークな X レーンを割り当てつつ、下りは昇順 X = 昇順 idx、上りは昇順 X = 降順 idx にする！
        var orderedForLanes: [Int] = []
        orderedForLanes.append(contentsOf: downIndices) // idx 0, 1, 2 -> 左から右へ (外側が左、内側が右)
        orderedForLanes.append(contentsOf: upIndices.reversed()) // 最下段が左、内側が右... wait: let's verify!
        // Let's check upIndices (outY > inY):
        // Suppose idx 4 has outY=340, inY=220. idx 5 has outY=406, inY=232.
        // At y=340, idx 4 goes horizontally from leftX+w to laneX(4), while idx 5's vertical segment runs from y=406 up to y=232 at laneX(5)!
        // For idx 4's horizontal segment (leftX+w -> laneX(4) at y=340) NOT to cross idx 5's vertical segment (y=232..406 at laneX(5)),
        // we MUST have laneX(4) < laneX(5)! Because idx 4 enters from the LEFT!
        // Let's check idx 5's incoming horizontal segment (laneX(5) -> rightX at y=232): at y=232, idx 4's vertical segment only runs y=220..340!
        // Wait: y=232 IS inside 220..340! So at y=232, idx 5 goes horizontally from laneX(5) to rightX, while idx 4's vertical segment is at laneX(4) (covering 220..340)!
        // For idx 5's horizontal segment (laneX(5) -> rightX) NOT to cross idx 4's vertical segment at laneX(4), we MUST have laneX(4) < laneX(5)!
        // BOTH conditions require laneX(4) < laneX(5)!!
        // Let's check downIndices (outY <= inY) too!
        // Suppose idx 0 has outY=60, inY=172. idx 1 has outY=126, inY=184.
        // Condition A (exit from source): At y=126, idx 1 goes horizontally from leftX+w to laneX(1), while idx 0's vertical segment covers y=60..172 at laneX(0).
        // To NOT cross at y=126, we need laneX(1) < laneX(0)!
        // Condition B (entry into destination): At y=172, idx 0 goes horizontally from laneX(0) to rightX, while idx 1's vertical segment covers y=126..184 at laneX(1).
        // To NOT cross at y=172, we ALSO need laneX(1) < laneX(0)!
        // BINGO!! Look at that mathematical beauty:
        // - For down-going cables (0, 1, 2): BOTH ends require laneX(2) < laneX(1) < laneX(0) (descending idx -> ascending X)!
        // - For up-going cables (3, 4, 5): BOTH ends require laneX(3) < laneX(4) < laneX(5) (ascending idx -> ascending X)!
        // - And since max(inY of down) < min(inY of up) AND max(outY of down) < min(outY of up), down cables and up cables NEVER overlap in Y at all!
        orderedForLanes.removeAll()
        orderedForLanes.append(contentsOf: downIndices.reversed())
        orderedForLanes.append(contentsOf: upIndices)

        for (slot, cableIdx) in orderedForLanes.enumerated() {
            laneXByIndex[cableIdx] = firstLaneX + CGFloat(slot) * lanePitch
        }

        var cables: [FieldFlowCable] = []
        for idx in 0..<portCount {
            let entry = orderedSources[idx]
            let srcRect = frames[entry.id]!
            let outPt = CGPoint(x: srcRect.maxX, y: srcRect.midY)
            let inPt = CGPoint(x: destinationFrame.minX, y: inputPortYs[idx])
            let laneX = laneXByIndex[idx] ?? ductCenter
            let pts = [
                outPt,
                CGPoint(x: laneX, y: outPt.y),
                CGPoint(x: laneX, y: inPt.y),
                inPt,
            ]
            cables.append(
                FieldFlowCable(
                    id: "cable.\(idx)",
                    source: entry.id,
                    points: pts,
                    isVision: entry.isVision
                )
            )
        }

        return FieldFlowLayout(
            canvasSize: CGSize(width: width, height: canvasHeight),
            sourceFrames: frames,
            destinationFrame: destinationFrame,
            soundHeaderOrigin: soundHeaderOrigin,
            visionHeaderOrigin: visionHeaderOrigin,
            cables: cables,
            bendRadius: bendRadius
        )
    }
}

// MARK: - Unison `field` Channel Requests & Events

struct FieldChannel: StreamChannelMeta {
    static let name = "field"
    typealias Event = FieldWireEventEnvelope
}

struct FieldWireEventEnvelope: Codable, Sendable, Equatable {
    var kind: String
    var snapshot: FieldViewSnapshot
}

struct GetFieldStateRequest: UnisonRequest {
    static let method = "GetState"
    typealias Response = GetFieldStateResponse
}

struct GetFieldStateResponse: Codable, Sendable, Equatable {
    var snapshot: FieldViewSnapshot
}

struct SwitchFieldTargetRequest: UnisonRequest {
    static let method = "SwitchTarget"
    typealias Response = FieldActionResponse
    var target: String
    var endpoint: String?
}

struct SetFieldSlotRequest: UnisonRequest {
    static let method = "SetSlot"
    typealias Response = FieldActionResponse
    var slot: String
    var value: FieldJSONValue
}

struct ControlFieldDaemonRequest: UnisonRequest {
    static let method = "ControlDaemon"
    typealias Response = FieldActionResponse
    var action: String
}

struct FieldActionResponse: Codable, Sendable, Equatable {
    var ok: Bool
    var error: String?
    var snapshot: FieldViewSnapshot
}
