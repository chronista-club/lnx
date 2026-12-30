#if os(macOS)
import AppKit
import Observation
import SwiftUI

enum GearLogTab: String, CaseIterable, Identifiable {
    case flow = "流れ"
    case trace = "MIDI トレース"
    var id: String { rawValue }

    func title(in lang: AppLanguage) -> String {
        switch self {
        case .flow:
            L10n.tr(lang, en: "Flow", ja: "流れ", de: "Verlauf")
        case .trace:
            L10n.tr(lang, en: "MIDI Trace", ja: "MIDI トレース", de: "MIDI-Trace")
        }
    }
}

@MainActor
@Observable
final class GearLogViewModel {
    nonisolated static let dockExpandedKey = "lnx.liveDock.expanded"
    nonisolated static let tabKey = "lnx.liveDock.tab"
    nonisolated static let hideLibraryKey = "lnx.liveDock.hideLibrary"
    nonisolated static let hideClockKey = "lnx.liveDock.hideClock"

    let tail: GearLogTail
    var tab: GearLogTab {
        didSet { defaults.set(tab.rawValue, forKey: Self.tabKey) }
    }
    var query = ""
    var hideLibrary: Bool {
        didSet { defaults.set(hideLibrary, forKey: Self.hideLibraryKey) }
    }
    var hideClock: Bool {
        didSet { defaults.set(hideClock, forKey: Self.hideClockKey) }
    }
    var dockExpanded: Bool {
        didSet { defaults.set(dockExpanded, forKey: Self.dockExpandedKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, tail: GearLogTail? = nil) {
        self.defaults = defaults
        self.tail = tail ?? GearLogTail()
        self.tab = defaults.string(forKey: Self.tabKey).flatMap(GearLogTab.init(rawValue:)) ?? .flow
        self.hideLibrary = (defaults.object(forKey: Self.hideLibraryKey) as? Bool) ?? true
        self.hideClock = (defaults.object(forKey: Self.hideClockKey) as? Bool) ?? true
        self.dockExpanded = (defaults.object(forKey: Self.dockExpandedKey) as? Bool) ?? true
    }
}

private let gearTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

struct GearFlowList: View {
    var tail: GearLogTail
    var query: String
    var hideLibrary: Bool

    var body: some View {
        let shown = tail.lines.filter {
            !isGearTraceLine($0)
                && (!hideLibrary || !isGearLibraryNoise($0))
                && gearLogMatches($0, query: query)
        }
        ScrollViewReader { proxy in
            List(shown) { line in
                let parsed = flowDisplayParts(line)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(gearTimeFormatter.string(from: line.time))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.42))
                        .frame(width: 82, alignment: .leading)

                    Text(line.level.rawValue)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(gearLogLevelBadgeForeground(line.level))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(gearLogLevelBadgeBackground(line.level), in: Capsule())
                        .frame(width: 48, alignment: .center)

                    if let subject = parsed.subject {
                        Text(subject)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.cyan.opacity(0.95))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                    }

                    Text(parsed.body)
                        .font(.system(.callout, design: .default))
                        .foregroundStyle(
                            line.level == .info ? Color.white.opacity(0.90) : gearLogLevelColor(line.level)
                        )
                        .textSelection(.enabled)

                    if !parsed.extraTags.isEmpty {
                        ForEach(parsed.extraTags, id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.55))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }

                    Spacer(minLength: 0)
                }
                .listRowInsets(EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8))
                .listRowSeparator(.hidden)
                .help(line.target ?? "")
                .id(line.id)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onChange(of: shown.last?.id) { _, last in
                if tail.following, let last {
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
            .onAppear {
                if let last = shown.last?.id {
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
        }
    }

    private func flowDisplayParts(_ line: GearLogLine) -> (subject: String?, body: String, extraTags: [String]) {
        var subject = line.fields["gear"] ?? line.fields["device"] ?? line.fields["app"]
        var body = line.message
        if subject == nil, let colon = body.range(of: ": ") {
            let prefix = String(body[..<colon.lowerBound])
            if !prefix.isEmpty, prefix.count <= 20, !prefix.contains(" ") {
                subject = prefix
                body = String(body[colon.upperBound...])
            }
        }
        let skipKeys: Set<String> = ["gear", "device", "app"]
        let extra = line.fields
            .filter { !skipKeys.contains($0.key) }
            .sorted { $0.key < $1.key }
            .prefix(4)
            .map { "\($0.key)=\($0.value)" }
        return (subject, body, extra)
    }
}

private func gearLogLevelBadgeForeground(_ l: GearLogLevel) -> Color {
    switch l {
    case .error: .red
    case .warn: .orange
    case .info: .green.opacity(0.90)
    case .debug, .trace: .white.opacity(0.55)
    }
}

private func gearLogLevelBadgeBackground(_ l: GearLogLevel) -> Color {
    switch l {
    case .error: Color.red.opacity(0.18)
    case .warn: Color.orange.opacity(0.18)
    case .info: Color.green.opacity(0.14)
    case .debug, .trace: Color.white.opacity(0.08)
    }
}

struct GearTraceTable: View {
    var tail: GearLogTail
    var query: String
    var tracing: Bool
    var hideClock: Bool
    var onStartTrace: (() -> Void)? = nil
    private var langSettings: LanguageSettings { .shared }

    private var lang: AppLanguage { langSettings.language }

    var body: some View {
        let rows = tail.lines
            .filter { gearLogMatches($0, query: query) }
            .compactMap(gearTraceRow)
            .filter { !hideClock || !isGearClockRow($0) }
        if rows.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Text(
                    tracing
                        ? L10n.tr(
                            lang,
                            en: "Waiting for MIDI… (move a controller to stream packets)",
                            ja: "MIDI を待っています…（Gear を触ると行が流れます）",
                            de: "Warte auf MIDI… (Controller bewegen, um Pakete zu sehen)"
                        )
                        : L10n.tr(
                            lang,
                            en: "MIDI Trace is off. Start tracing to inspect raw bytes and lease verdicts.",
                            ja: "MIDI トレースは停止中です。開始すると入出力のバイト列と判定がここに流れます",
                            de: "MIDI-Trace ist aus. Starten Sie das Tracing, um Bytes und Status zu prüfen."
                        )
                )
                .foregroundStyle(.secondary)
                if !tracing, let onStartTrace {
                    Button(L10n.tr(lang, en: "Start Trace", ja: "トレースを開始", de: "Trace starten"), action: onStartTrace)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollViewReader { proxy in
                Table(rows) {
                    TableColumn(L10n.tr(lang, en: "Time", ja: "時刻", de: "Zeit")) { r in
                        Text(gearTimeFormatter.string(from: r.time)).foregroundStyle(.secondary)
                    }
                    .width(min: 90, ideal: 100)
                    TableColumn(L10n.tr(lang, en: "Dir", ja: "向き", de: "Richtung"), value: \.direction).width(min: 60, ideal: 70)
                    TableColumn("Gear", value: \.gear).width(min: 70, ideal: 90)
                    TableColumn("app", value: \.app).width(min: 60, ideal: 80)
                    TableColumn(L10n.tr(lang, en: "Verdict", ja: "判定", de: "Status")) { r in
                        Text(r.verdict).foregroundStyle(gearVerdictColor(r.verdict))
                    }
                    .width(min: 70, ideal: 110)
                    TableColumn(L10n.tr(lang, en: "Kind", ja: "種類", de: "Typ"), value: \.kind).width(min: 60, ideal: 80)
                    TableColumn(L10n.tr(lang, en: "Bytes", ja: "バイト列", de: "Bytes")) { r in
                        Text(r.detail).textSelection(.enabled)
                    }
                }
                .font(.system(.callout, design: .monospaced))
                .onChange(of: rows.last?.id) { _, last in
                    if tail.following, let last {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
                .onAppear {
                    if let last = rows.last?.id {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }
        }
    }
}

func gearLogLevelColor(_ l: GearLogLevel) -> Color {
    switch l {
    case .error: return .red
    case .warn: return .orange
    case .info: return .secondary
    case .debug, .trace: return Color.secondary.opacity(0.6)
    }
}

func gearVerdictColor(_ v: String) -> Color {
    if v.hasPrefix("DROP") || v.hasPrefix("FAIL") || v.hasPrefix("OVERFLOW") {
        return .orange
    }
    if v.hasPrefix("OPEN") || v.hasPrefix("CLOSE") {
        return .secondary
    }
    return .primary
}
#endif
