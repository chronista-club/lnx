#if os(macOS)
import Foundation

// アプリ本体が更新されたあと、同梱 lnx-server をいつ入れ替えるかの純粋計算層（[calculations]）。

enum BundledServiceUpdate: Sendable, Equatable {
    case none
    /// どのアプリも Gear lease を握っていないため、今すぐ安全に再起動して入れ替えられる
    case restartNow
    /// Gear lease を握っているアプリがあるため、解放されるまで待つ
    case waitForQuiet(holders: [String])
}

/// 数値ドット区切りの semver 比較（"0.10.0" > "0.9.0"）。pre-release や非数値は新しいとみなさない
func isNewerVersion(_ candidate: String, than running: String) -> Bool {
    func parse(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var numbers: [Int] = []
        numbers.reserveCapacity(parts.count)
        for part in parts {
            guard let n = Int(part), n >= 0 else { return nil }
            numbers.append(n)
        }
        return numbers
    }
    guard let lhs = parse(candidate), let rhs = parse(running) else { return false }
    for i in 0..<max(lhs.count, rhs.count) {
        let l = i < lhs.count ? lhs[i] : 0
        let r = i < rhs.count ? rhs[i] : 0
        if l != r { return l > r }
    }
    return false
}

/// SMAppService 管理で稼働中の lnx-server が同梱バイナリであり、同梱版の方が新しく、
/// まだその版で自動再起動を試していないときだけ入れ替えを判断する
func bundledServiceUpdate(
    phase: ServerPhase,
    runningVersion: String?,
    runningExecutable: String?,
    bundledVersion: String?,
    bundledExecutable: String,
    activeHolders: [String],
    triedVersion: String?
) -> BundledServiceUpdate {
    guard case .running = phase,
          let runningVersion,
          let bundledVersion,
          isNewerVersion(bundledVersion, than: runningVersion),
          runningExecutable == nil || runningExecutable == bundledExecutable,
          triedVersion != bundledVersion
    else {
        return .none
    }
    let ignored: Set<String> = ["—", "なし", "この画面", "？", ""]
    let holders = Array(
        Set(activeHolders.filter { !ignored.contains($0) })
    ).sorted()
    return holders.isEmpty ? .restartNow : .waitForQuiet(holders: holders)
}
#endif
