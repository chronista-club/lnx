#if os(macOS)
import Foundation

// Mac 版コクピット（A案: オールインワン・ダッシュボード）の純粋計算層（[data + calculations]）。

enum CockpitStatusTone: Sendable, Equatable {
    case running
    case warning
    case stopped
}

struct CockpitHeaderSnapshot: Sendable, Equatable {
    var tone: CockpitStatusTone
    var badgeLabel: String
    var identityLine: String
    var heartbeatLine: String?
    var presentCount: Int
    var activeCount: Int
    var activeApps: [String]
    var attentionCount: Int

    static func make(
        phase: ServerPhase,
        linkState: LinkState,
        heartbeat: Heartbeat?,
        serviceVersion: String?,
        gearRows: [GearRow],
        summary: GearSummary,
        in lang: AppLanguage = .ja
    ) -> CockpitHeaderSnapshot {
        let (tone, badge): (CockpitStatusTone, String) = switch phase {
        case .running:
            (.running, "稼働中")
        case .legacy(let running):
            running ? (.running, "稼働中（server:install）") : (.warning, "停止（server:install）")
        case .stopped:
            (.stopped, "停止")
        case .off:
            (.stopped, "未常駐")
        case .requiresApproval:
            (.warning, "許可待ち")
        case .portTaken:
            (.warning, "ポート競合")
        case .broken:
            (.warning, "同梱なし")
        }

        let serverName: String
        let resolvedVersion: String?
        if case .connected(let welcome) = linkState {
            serverName = welcome.serverName
            resolvedVersion = welcome.serverVersion
        } else {
            serverName = "localhost"
            resolvedVersion = serviceVersion
        }

        var idParts = [serverName]
        if let v = resolvedVersion, !v.isEmpty {
            idParts.append("v\(v)")
        }
        if case .running(let pid) = phase {
            idParts.append("pid \(pid)")
        }

        let heartbeatLine: String?
        if let beat = heartbeat {
            let totalSeconds = max(0, beat.uptimeMs / 1000)
            if totalSeconds >= 3600 {
                let h = totalSeconds / 3600
                let m = (totalSeconds % 3600) / 60
                heartbeatLine = String(format: "heartbeat #%d · %dh %02dm", beat.seq, h, m)
            } else {
                let m = totalSeconds / 60
                let s = totalSeconds % 60
                heartbeatLine = String(format: "heartbeat #%d · %dm %02ds", beat.seq, m, s)
            }
        } else if phase.isRunning {
            heartbeatLine = L10n.tr(lang, en: "Waiting for heartbeat…", ja: "heartbeat 待機中", de: "Warte auf Heartbeat…")
        } else {
            heartbeatLine = nil
        }

        let activeRows = gearRows.filter { gearPhaseTone($0.phase) == .active }
        let placeholderHolders: Set<String> = ["—", "なし", "この画面", "？"]
        let activeApps = Array(
            Set(activeRows.map(\.holder).filter { !placeholderHolders.contains($0) })
        ).sorted()
        let attentionRowsCount = gearRows.filter { $0.tone == .attention }.count
        let attentionCount = max(summary.errors + summary.releasingStuck, attentionRowsCount)

        return CockpitHeaderSnapshot(
            tone: tone,
            badgeLabel: badge,
            identityLine: idParts.joined(separator: " · "),
            heartbeatLine: heartbeatLine,
            presentCount: summary.present,
            activeCount: activeRows.count,
            activeApps: activeApps,
            attentionCount: attentionCount
        )
    }
}

enum DeskGearLiveState: Sendable, Equatable {
    case active(holder: String)
    case waiting(assignedTo: String?)
    case releasing(to: String?)
    case presentIdle
    case attention
    case absent

    var badgeText: String? {
        badgeText(in: .ja)
    }

    func badgeText(in lang: AppLanguage) -> String? {
        switch self {
        case .active(let holder): holder
        case .waiting(let app):
            if let app {
                L10n.tr(lang, en: "\(app) wait", ja: "\(app) 待", de: "\(app) wart.")
            } else {
                L10n.tr(lang, en: "Waiting", ja: "待機", de: "Wartend")
            }
        case .releasing(let to):
            if let to {
                "→ \(to)"
            } else {
                L10n.tr(lang, en: "Releasing", ja: "解放中", de: "Freigabe")
            }
        case .presentIdle: nil
        case .attention: L10n.tr(lang, en: "Check", ja: "要確認", de: "Prüfen")
        case .absent: nil
        }
    }
}

struct DeskGearTile: Sendable, Equatable, Identifiable {
    var id: String
    var maker: String?
    var model: String
    var placement: DeskGearPlacement
    var widthMM: Double
    var depthMM: Double
    var heightMM: Double
    var liveState: DeskGearLiveState
    var note: String?
}

func deskGearTiles(desk: DeskLayout, rows: [GearRow]) -> [DeskGearTile] {
    let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
    return desk.gears.map { placed in
        let entry = GearCatalog.entry(for: placed.id)
        let row = byID[placed.id]
        let liveState: DeskGearLiveState
        if let row {
            if row.tone == .attention {
                liveState = .attention
            } else if row.presence != "挿さっている" {
                liveState = .absent
            } else {
                switch gearPhaseTone(row.phase) {
                case .active:
                    liveState = .active(holder: row.holder)
                case .waiting:
                    liveState = .waiting(assignedTo: row.assignment == "なし" ? nil : row.assignment)
                case .releasing:
                    let prefix = "releasing → "
                    let target = row.phase.hasPrefix(prefix)
                        ? String(row.phase.dropFirst(prefix.count))
                        : nil
                    liveState = .releasing(to: target)
                case .error:
                    liveState = .attention
                case .off:
                    liveState = .presentIdle
                }
            }
        } else {
            liveState = .absent
        }

        return DeskGearTile(
            id: placed.id,
            maker: row?.maker ?? entry?.maker,
            model: row?.model ?? entry?.model ?? placed.id,
            placement: placed,
            widthMM: entry?.widthMM ?? 120,
            depthMM: entry?.depthMM ?? 90,
            heightMM: entry?.heightMM ?? 40,
            liveState: liveState,
            note: row?.note
        )
    }
}

func cockpitToggledGearID(current: String?, tapped: String) -> String? {
    current == tapped ? nil : tapped
}

func cockpitNextLogQuery(current: String, gearID: String) -> String {
    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.lowercased() == gearID.lowercased() ? "" : gearID
}

enum CockpitRegistryState: Sendable, Equatable {
    case disconnected
    case empty
    case listed([RemoteServer])

    static func resolve(linkState: LinkState, servers: [RemoteServer]) -> CockpitRegistryState {
        guard case .connected = linkState else { return .disconnected }
        return servers.isEmpty ? .empty : .listed(servers)
    }
}
#endif
