#if os(macOS)
import Foundation
import LnxClient
import ServiceManagement

/// .app に同梱した lnx-server（scripts/embed-lnx-server.sh が入れる）を SMAppService の LaunchAgent として出し入れする。
/// 登録・解除は人の操作でだけ呼ぶ（起動しただけで勝手に register しない）
struct BundledServer: ServerResidency {
    /// server:install（tasks/_lib/agent.rb の DEFAULT_LABEL）と同じ。launchd は同じラベルを二つ載せない
    nonisolated static let label = "tech.anycreative.lnx-server"
    nonisolated static let plistName = "\(label).plist"

    nonisolated private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    /// lnx-server のログ（非 Sandbox なら ~/.local/state/chronista/log/lnx-server.kdl.log、App Sandbox 内なら共有 App Group の log/lnx-server.kdl.log）
    nonisolated static var logURL: URL { LnxPaths.serverLogURL() }
    /// server:install が置く plist
    nonisolated static var legacyPlistURL: URL { home.appending(path: "Library/LaunchAgents/\(plistName)") }

    /// 常駐の実体は登録した .app の中の lnx-server。build-mac の .app は mac:run のたびに中身が変わり、
    /// worktree を消すと行き先も無くなるので、常駐は mac:install で Applications に入れた .app から登録する
    nonisolated static func isInstalled(_ app: URL) -> Bool {
        app.deletingLastPathComponent().pathComponents.contains("Applications")
    }

    /// App Sandbox 内では `launchctl` を呼べないため、共有 App Group の `runtime.lock`（flock）と `endpoint.json` から状態を組み立てる
    nonisolated static func sandboxJob(stateDirectory: URL, endpointURL: URL) -> LaunchdJob? {
        guard LnxPaths.isRuntimeLocked(stateDirectory: stateDirectory) else { return nil }
        let pid: Int32
        if let data = try? Data(contentsOf: endpointURL),
           let ep = try? JSONDecoder().decode(ServiceEndpoint.self, from: data),
           let rawPid = ep.pid
        {
            pid = Int32(clamping: rawPid)
        } else {
            pid = 0
        }
        return LaunchdJob(state: "running", pid: pid, lastExit: nil)
    }

    private var service: SMAppService { .agent(plistName: Self.plistName) }

    func currentRegistration() -> Registration {
        let plist = Bundle.main.bundleURL.appending(path: "Contents/Library/LaunchAgents/\(Self.plistName)")
        return Registration(service.status, plistInBundle: FileManager.default.fileExists(atPath: plist.path))
    }

    func legacyInstalled() -> Bool {
        guard !LnxPaths.isSandboxed() else { return false }
        return FileManager.default.fileExists(atPath: Self.legacyPlistURL.path)
    }

    func register() throws {
        try service.register()
    }

    /// 走っていれば launchd が止める（SIGTERM → lnx-server は goodbye を出して畳む）。reap は待たない
    func unregister() async throws {
        try await service.unregister()
    }

    func job() async -> LaunchdJob? {
        if LnxPaths.isSandboxed() {
            let stateDir = LnxPaths.serverStateDirectory()
            let stateEp = stateDir.appendingPathComponent("endpoint.json")
            let epURL = FileManager.default.fileExists(atPath: stateEp.path) ? stateEp : Client.defaultEndpointURL
            return Self.sandboxJob(stateDirectory: stateDir, endpointURL: epURL)
        }
        guard let result = await Command.run("/bin/launchctl", ["print", "gui/\(getuid())/\(Self.label)"]),
              result.status == 0 else { return nil }
        return LaunchdJob.parse(result.output)
    }

    func listeners() async -> [PortListener] {
        guard !LnxPaths.isSandboxed() else { return [] }
        // 見つからなければ lsof は 1 で終わる（片方の port だけ見つかったときも）。出力だけを読む
        let ports = [LnxDefaults.port, LnxDefaults.localPort].map { "-iUDP:\($0)" }
        guard let result = await Command.run("/usr/sbin/lsof", ["-nP", "-F", "pcn"] + ports) else { return [] }
        return PortListener.parse(result.output)
    }

    static func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// 状態を読むだけのコマンド（launchctl print、lsof）。出し入れは SMAppService
enum Command {
    /// 終わりの status と stdout。走らせられなければ nil。メインの外で待つ
    static func run(_ path: String, _ arguments: [String]) async -> (status: Int32, output: String)? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
    }
}
#endif
