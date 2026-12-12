import Foundation
import FoundationModels

// MARK: - Pure Prefix Window Analyzer ([calculations])

enum LinkPrefixEvaluation: Equatable, Sendable {
    /// 発話断片に「リンク」系の呼びかけ候補がまだ含まれていない（通信・推論ゼロで即スキップ）
    case noCandidate
    /// 呼びかけ候補は出たが、後続の文脈が短すぎるためもう少し文字数が溜まる（または一息つく）のを待つ
    case waitingForMoreContext(anchorCharOffset: Int)
    /// 文頭が適切な長さに達したので System 1（2値判定）へ 1 回だけ投げる
    case readyToJudge(anchorCharOffset: Int, prefixWindow: String)
}

enum LinkPrefixAnalyzer {
    /// STT の表記揺れを吸収する呼びかけ候補語（長い順、すべて小文字比較）
    static let wakeAliases: [String] = [
        "リンクス",
        "リンク",
        "りんく",
        "リング",
        "link",
        "lnx",
    ]

    /// 呼びかけ語の後ろに最低限ほしい実質文字数（「リンク、1トラッ」 vs 「のリンク送ったよ」を区別できる長さ）
    static let minTrailingContentChars = 4
    static let maxLeadingContextChars = 8
    static let maxTrailingWindowChars = 18

    private static let trimPunctuation = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "、。,.!！?？・ー〜~「」『』"))

    /// 累積テキスト `transcript` のうち `searchFromCharOffset` 以降を走査し、System 1 判定タイミングを決定する。
    static func evaluate(
        transcript: String,
        searchFromCharOffset: Int = 0,
        isPausedOrFinal: Bool = false
    ) -> LinkPrefixEvaluation {
        let chars = Array(transcript)
        let start = min(max(0, searchFromCharOffset), chars.count)
        guard start < chars.count else { return .noCandidate }

        let tailString = String(chars[start...])
        let lowerTail = tailString.lowercased()
        let lowerChars = Array(lowerTail)

        var bestMatch: (offsetInTail: Int, length: Int)?
        for i in 0..<lowerChars.count {
            let remaining = lowerChars.count - i
            for alias in wakeAliases {
                let aliasChars = Array(alias)
                guard remaining >= aliasChars.count else { continue }
                if Array(lowerChars[i..<(i + aliasChars.count)]) == aliasChars {
                    // 英字 alias ("link" / "lnx") が英単語の途中 ("blinking") に刺さらないよう境界確認
                    if alias.first?.isASCII == true {
                        let prevIsAlpha = i > 0 && lowerChars[i - 1].isLetter && lowerChars[i - 1].isASCII
                        let nextIdx = i + aliasChars.count
                        let nextIsAlpha = nextIdx < lowerChars.count && lowerChars[nextIdx].isLetter && lowerChars[nextIdx].isASCII
                        if prevIsAlpha || nextIsAlpha { continue }
                    }
                    bestMatch = (i, aliasChars.count)
                    break
                }
            }
            if bestMatch != nil { break }
        }

        guard let match = bestMatch else { return .noCandidate }
        let anchorGlobal = start + match.offsetInTail
        let afterWakeGlobal = anchorGlobal + match.length
        let trailingRaw = afterWakeGlobal < chars.count ? String(chars[afterWakeGlobal...]) : ""
        let trailingCleaned = trailingRaw.unicodeScalars.filter { !trimPunctuation.contains($0) }

        if trailingCleaned.count < minTrailingContentChars && !isPausedOrFinal {
            return .waitingForMoreContext(anchorCharOffset: anchorGlobal)
        }
        // 一息ついても「リンク」単体だけで後続が0文字なら、まだコマンドが始まっていない可能性があるが、
        // 呼びかけ応答インジケータを点灯できるよう prefixWindow を出して System 1 に渡す
        let leadStart = max(start, anchorGlobal - maxLeadingContextChars)
        let trailEnd = min(chars.count, afterWakeGlobal + maxTrailingWindowChars)
        let window = String(chars[leadStart..<trailEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        return .readyToJudge(anchorCharOffset: anchorGlobal, prefixWindow: window)
    }

    /// 確定した全文から `anchorCharOffset` 以降のコマンド本文を取り出す（先頭の「リンク、」等は剥がす）
    static func extractCommand(from transcript: String, anchorCharOffset: Int) -> String {
        let chars = Array(transcript)
        guard anchorCharOffset >= 0, anchorCharOffset < chars.count else { return "" }
        let fromAnchor = String(chars[anchorCharOffset...])
        let lower = fromAnchor.lowercased()

        var stripped = fromAnchor
        for alias in wakeAliases {
            if lower.hasPrefix(alias) {
                stripped = String(fromAnchor.dropFirst(alias.count))
                break
            }
        }
        return stripped.trimmingCharacters(in: trimPunctuation)
    }

    /// モデル非対応環境および明白な URL 雑談のフォールバックヒューリスティック
    static func heuristicIsAddressed(prefixWindow: String) -> Bool {
        let normalized = prefixWindow.replacingOccurrences(of: " ", with: "").lowercased()
        // 「のリンク」「このリンク」「そのリンク」「をリンク」「にリンク」「URL」「貼」「送」は URL 雑談とみなす
        let nonAgentPatterns = [
            "のリンク", "このリンク", "そのリンク", "あのリンク", "をリンク", "にリンク",
            "のりんく", "リンク貼", "リンク送", "リンク開", "リンク踏", "リンク先", "url", "line",
        ]
        for pat in nonAgentPatterns where normalized.contains(pat) {
            return false
        }
        return wakeAliases.contains { normalized.contains($0) }
    }
}

// MARK: - System 1 Binary Call Gate (Jev.ai `noul` Hybrid + On-Device `@Generable` Bool)

@Generable
struct LinkWakeJudgment: Sendable, Equatable {
    @Guide(description: "True ONLY if the speaker is calling or addressing the studio AI assistant named 'リンク' (Link) to control audio/mixer/gear (e.g. 'リンク、1トラック上げて', 'ねえリンク', 'Link, mute channel 2'). False if 'リンク' means a web URL/link in conversation (e.g. 'さっきのリンク送ったよ', 'LINEのリンク貼って') or unrelated chatter.")
    var addressedToLink: Bool
}

struct LinkCallDecision: Sendable, Equatable {
    var addressed: Bool
    var probability: Double?
    var provider: String // "jev" | "generable" | "heuristic"
}

enum LinkCallGate {
    static let apiKeyDefaultsKey = "lnx.typesafeApiKey"
    static let jevThreshold: Double = 0.55

    static var configuredJevApiKey: String? {
        if let env = ProcessInfo.processInfo.environment["TYPESAFE_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty
        {
            return env
        }
        if let stored = UserDefaults.standard.string(forKey: apiKeyDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !stored.isEmpty
        {
            return stored
        }
        return nil
    }

    /// 文頭断片 `prefix` がエージェント「リンク (Link)」への呼びかけかどうかを 2値判定する。
    /// 1. `TYPESAFE_API_KEY` が設定されていれば Jev.ai System One (`noul`) で確率判定（タイムアウト 650ms で自動フォールバック）
    /// 2. 既定（オフライン・設定ゼロ）は Mac / 端末上の Apple `FoundationModels` `@Generable` 1-Bool スキーマで高速判定
    /// 3. モデル非対応環境では言語パターンヒューリスティックへフォールバック
    static func judge(prefix: String, locale: String) async -> LinkCallDecision {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return LinkCallDecision(addressed: false, probability: 0.0, provider: "heuristic")
        }

        // 1. Optional Hybrid: Jev.ai System One `noul`
        if let apiKey = configuredJevApiKey {
            if let prob = await queryJevNoul(prefix: trimmed, apiKey: apiKey) {
                return LinkCallDecision(
                    addressed: prob >= jevThreshold,
                    probability: prob,
                    provider: "jev"
                )
            }
        }

        // 2. Default Primary: On-Device Apple FoundationModels (@Generable 1-Bool)
        if case .available = SystemLanguageModel.default.availability {
            do {
                let instructions = """
                You are a fast binary wake-call detector for the studio mixer voice assistant named 'リンク' (Link).
                Decide whether the spoken utterance prefix is addressing 'リンク' (Link) as an assistant, versus referring to a web hyperlink ('さっきのリンク送った', 'URLのリンク') or casual band conversation.
                Note: Speech recognition may transcribe 'リンク' slightly fuzzily as 'リング', 'りんく', 'リンクス', or 'Link'. If followed by audio/mixer terms (track, volume, dB, monitor, mute, scene, EQ, etc.) or a direct greeting, return true.
                """
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(
                    to: "Utterance prefix (\(locale)): \"\(trimmed)\"",
                    generating: LinkWakeJudgment.self
                )
                let flag = response.content.addressedToLink
                return LinkCallDecision(
                    addressed: flag,
                    probability: flag ? 1.0 : 0.0,
                    provider: "generable"
                )
            } catch {
                // Fall through to heuristic on transient model error
            }
        }

        // 3. Deterministic fallback
        let flag = LinkPrefixAnalyzer.heuristicIsAddressed(prefixWindow: trimmed)
        return LinkCallDecision(
            addressed: flag,
            probability: flag ? 0.85 : 0.10,
            provider: "heuristic"
        )
    }

    private struct JevRequest: Encodable {
        struct Question: Encodable {
            let type = "noul"
            let instructions: String
        }
        let model = "jev-latest"
        let state: String
        let questions: [String: Question]
    }

    private struct JevResponse: Decodable {
        struct Answer: Decodable {
            let noul: Double?
        }
        let answers: [String: Answer]?
    }

    private static func queryJevNoul(prefix: String, apiKey: String) async -> Double? {
        guard let url = URL(string: "https://api.typesafe.ai/v1/systemone") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 0.65
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body = JevRequest(
            state: prefix,
            questions: [
                "addressed": .init(
                    instructions: "Is the speaker directly addressing or calling the studio audio assistant named 'リンク' (Link, sometimes transcribed as リング/りんく/リンクス) to give a command, rather than talking about a web URL link or chatting with bandmates?"
                ),
            ]
        )
        guard let payload = try? JSONEncoder().encode(body) else { return nil }
        req.httpBody = payload

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(JevResponse.self, from: data)
            return decoded.answers?["addressed"]?.noul
        } catch {
            return nil
        }
    }
}
