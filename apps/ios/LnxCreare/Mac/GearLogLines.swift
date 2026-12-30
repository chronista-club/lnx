#if os(macOS)
import Foundation

// lnx-server のログ（~/.local/state/chronista/log/lnx-server.kdl.log）を「流れ」と「MIDI トレース」に分けて読む純粋計算層（[calculations]）。
// 新形式（Chronista 共通 1 行 KDL v2）:
//   info ts="2026-12-30T06:14:00.123Z" service="lnx-server" target="lnx_server::gear::runtime" "keystage: plugged in"
//   info ts="2026-12-30T06:14:00.456Z" service="lnx-server" target="lnx_trace" dir="dev→app" device="lpd8" app="vp" kind="cc" "FWD | B7 4F 1F"
// 旧形式（tracing の fmt、後方互換フォールバック）:
//   2026-11-27T06:32:11.558367Z  INFO lnx_server::gear::runtime: keystage: plugged in

enum GearLogLevel: String, Sendable, Equatable {
    case trace = "TRACE"
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"
}

struct GearLogLine: Sendable, Equatable, Identifiable {
    var id: Int
    var time: Date
    var level: GearLogLevel
    var target: String?
    var message: String
    var fields: [String: String]
}

/// MIDI トレース表の 1 行
struct GearTraceRow: Sendable, Equatable, Identifiable {
    var id: Int
    var time: Date
    var direction: String
    var gear: String
    var app: String
    var verdict: String
    var kind: String
    var detail: String
}

private let knownTraceKeys = ["dir", "device", "gear", "app", "port", "kind", "via", "token"]

private func isTargetToken(_ candidate: Substring) -> Bool {
    guard !candidate.isEmpty else { return false }
    // `lnx_trace` のような単一 target 名、または `lnx_server::gear::runtime` のように `::` を含む target 名を認識する
    guard candidate == "lnx_trace" || candidate.contains("::") else { return false }
    return candidate.unicodeScalars.allSatisfy { scalar in
        CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == ":"
    }
}

func parseGearLogLine(_ raw: String, id: Int) -> GearLogLine? {
    if let kdl = parseKdlLogLine(raw, id: id) {
        return kdl
    }
    return parseLegacyTextLogLine(raw, id: id)
}

/// Chronista 共通 1 行 KDL v2 レコードを構造化パースする。
/// 例: `info ts="2026-12-30T06:14:00.123Z" service="lnx-server" target="lnx_trace" dir="dev→app" "FWD | ..."`
private func parseKdlLogLine(_ raw: String, id: Int) -> GearLogLine? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let headParts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
    guard headParts.count == 2 else { return nil }
    let level: GearLogLevel
    switch headParts[0].lowercased() {
    case "trace": level = .trace
    case "debug": level = .debug
    case "info": level = .info
    case "warn": level = .warn
    case "error": level = .error
    default: return nil
    }

    var idx = headParts[1].startIndex
    let end = headParts[1].endIndex
    let rest = headParts[1]

    var fields: [String: String] = [:]
    var positionalArgs: [String] = []

    func skipSpaces() {
        while idx < end, rest[idx] == " " || rest[idx] == "\t" {
            idx = rest.index(after: idx)
        }
    }

    func readQuotedString() -> String? {
        guard idx < end, rest[idx] == "\"" else { return nil }
        idx = rest.index(after: idx)
        var out = ""
        while idx < end {
            let ch = rest[idx]
            idx = rest.index(after: idx)
            if ch == "\"" {
                return out
            }
            if ch == "\\" {
                guard idx < end else { return nil }
                let esc = rest[idx]
                idx = rest.index(after: idx)
                switch esc {
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "u":
                    if idx < end, rest[idx] == "{" {
                        idx = rest.index(after: idx)
                        var hex = ""
                        while idx < end, rest[idx] != "}" {
                            hex.append(rest[idx])
                            idx = rest.index(after: idx)
                        }
                        if idx < end, rest[idx] == "}" {
                            idx = rest.index(after: idx)
                        }
                        if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                            out.append(Character(scalar))
                        }
                    }
                default:
                    out.append(esc)
                }
            } else {
                out.append(ch)
            }
        }
        return nil
    }

    func readBareToken(stopAtEquals: Bool) -> String {
        let start = idx
        while idx < end {
            let ch = rest[idx]
            if ch == " " || ch == "\t" || (stopAtEquals && ch == "=") {
                break
            }
            idx = rest.index(after: idx)
        }
        return String(rest[start..<idx])
    }

    while true {
        skipSpaces()
        if idx >= end { break }
        if rest[idx] == "\"" {
            guard let s = readQuotedString() else { return nil }
            if idx < end, rest[idx] == "=" {
                idx = rest.index(after: idx)
                let val: String
                if idx < end, rest[idx] == "\"" {
                    guard let v = readQuotedString() else { return nil }
                    val = v
                } else {
                    val = readBareToken(stopAtEquals: false)
                }
                fields[s] = val
            } else {
                positionalArgs.append(s)
            }
        } else {
            let token = readBareToken(stopAtEquals: true)
            if token.isEmpty { break }
            if idx < end, rest[idx] == "=" {
                idx = rest.index(after: idx)
                let val: String
                if idx < end, rest[idx] == "\"" {
                    guard let v = readQuotedString() else { return nil }
                    val = v
                } else {
                    val = readBareToken(stopAtEquals: false)
                }
                fields[token] = val
            } else {
                positionalArgs.append(token)
            }
        }
    }

    guard let tsStr = fields.removeValue(forKey: "ts"),
          let time = parseGearLogTime(tsStr)
    else {
        return nil
    }
    _ = fields.removeValue(forKey: "service")
    let target = fields.removeValue(forKey: "target")
    let message = positionalArgs.first ?? ""

    return GearLogLine(
        id: id,
        time: time,
        level: level,
        target: target,
        message: message,
        fields: fields
    )
}

private func parseLegacyTextLogLine(_ raw: String, id: Int) -> GearLogLine? {
    let parts = raw.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
    guard parts.count == 2, let time = parseGearLogTime(String(parts[0])) else { return nil }
    let rest = parts[1].drop { $0 == " " }
    let levelAndRest = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
    guard levelAndRest.count == 2, let level = GearLogLevel(rawValue: String(levelAndRest[0])) else {
        return nil
    }
    var body = String(levelAndRest[1])

    var target: String?
    if let colon = body.range(of: ": "), isTargetToken(body[..<colon.lowerBound]) {
        target = String(body[..<colon.lowerBound])
        body = String(body[colon.upperBound...])
    }

    var marks: [(key: String, start: String.Index, valueStart: String.Index)] = []
    for key in knownTraceKeys {
        var searchFrom = body.startIndex
        while let r = body.range(of: " \(key)=", range: searchFrom..<body.endIndex) {
            marks.append((key, r.lowerBound, r.upperBound))
            searchFrom = r.upperBound
        }
    }
    marks.sort { $0.start < $1.start }
    var fields: [String: String] = [:]
    for (i, m) in marks.enumerated() {
        let end = i + 1 < marks.count ? marks[i + 1].start : body.endIndex
        var value = String(body[m.valueStart..<end]).trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        fields[m.key] = value
    }
    let message = marks.first.map { String(body[..<$0.start]) } ?? body
    return GearLogLine(
        id: id,
        time: time,
        level: level,
        target: target,
        message: message.trimmingCharacters(in: .whitespaces),
        fields: fields
    )
}

func parseGearLogTime(_ s: String) -> Date? {
    guard s.hasSuffix("Z"), s.count >= 20 else { return nil }
    let chars = Array(s)
    func int(_ a: Int, _ b: Int) -> Int? { Int(String(chars[a..<b])) }
    guard let y = int(0, 4), let mo = int(5, 7), let d = int(8, 10),
          let h = int(11, 13), let mi = int(14, 16), let se = int(17, 19)
    else { return nil }
    var ms = 0
    if chars.count > 21, chars[19] == "." {
        let frac = String(chars[20..<min(23, chars.count - 1)])
        ms = Int(frac.padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0
    }
    var c = DateComponents()
    c.year = y
    c.month = mo
    c.day = d
    c.hour = h
    c.minute = mi
    c.second = se
    c.nanosecond = ms * 1_000_000
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    return cal.date(from: c)
}

func isGearLibraryNoise(_ line: GearLogLine) -> Bool {
    line.target?.hasPrefix("unison") == true
}

/// トレース行か（target があれば `lnx_trace` のみ、target 無しの旧 fixture 行では INFO かつトレース固有構文のみ）。
/// WARN / ERROR の障害ログがトレース行に誤分類されて「流れ」タブから消えるのを防ぐ。
func isGearTraceLine(_ line: GearLogLine) -> Bool {
    if let target = line.target {
        return target == "lnx_trace"
    }
    guard line.level == .info else { return false }
    if line.message.hasPrefix("---- MIDI trace ") { return true }
    if line.fields["dir"] != nil { return true }
    if line.message.hasPrefix("OPEN bridge") || line.message.hasPrefix("CLOSE bridge")
        || line.message.hasPrefix("OVERFLOW queue full")
    {
        return true
    }
    return false
}

func gearTraceRow(_ line: GearLogLine) -> GearTraceRow? {
    if line.message.hasPrefix("----") { return nil }
    guard isGearTraceLine(line) else { return nil }
    let pieces = line.message.components(separatedBy: " | ")
    let verdict = pieces.first ?? line.message
    let detail = pieces.dropFirst().joined(separator: " | ")
    return GearTraceRow(
        id: line.id,
        time: line.time,
        direction: line.fields["dir"] ?? "",
        gear: line.fields["gear"] ?? line.fields["device"] ?? "",
        app: line.fields["app"] ?? "",
        verdict: verdict,
        kind: line.fields["kind"] ?? "",
        detail: detail
    )
}

func gearLogMatches(_ line: GearLogLine, query: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespaces)
    if q.isEmpty { return true }
    let hay = ([line.message, line.target ?? ""] + line.fields.values).joined(separator: " ")
    return hay.localizedCaseInsensitiveContains(q)
}

struct GearLineSplitter: Sendable {
    static let maxPendingBytes = 1_048_576
    private var pending = Data()

    init() {}

    mutating func push(_ chunk: Data) -> [String] {
        pending.append(chunk)
        var lines: [String] = []
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: 0x0A) {
            if newline > start {
                lines.append(String(decoding: pending[start..<newline], as: UTF8.self))
            }
            start = pending.index(after: newline)
        }
        if start > pending.startIndex {
            pending = Data(pending[start...])
        }
        if pending.count > Self.maxPendingBytes {
            pending.removeFirst(pending.count - Self.maxPendingBytes)
        }
        return lines
    }

    mutating func reset() {
        pending = Data()
    }
}

func newestGearLogFile(_ names: [String], prefix: String) -> String? {
    names.filter { $0 == prefix || $0.hasPrefix(prefix + ".") }.max()
}

func isGearClockRow(_ row: GearTraceRow) -> Bool {
    row.kind == "clock" || row.kind == "active-sensing"
}
#endif
