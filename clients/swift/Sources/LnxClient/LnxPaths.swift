import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum LnxPaths {
    public static let macOSAppGroup = "3EQKG4B352.tech.anycreative.lnx"
    public static let endpointRelativePath = "Library/Application Support/tech.anycreative.lnx-server/endpoint.json"

    public static func isSandboxed(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// macOS App Sandbox のコンテナ HOME (`<real_home>/Library/Containers/<bundle-id>/Data`)
    /// からホスト側のユーザー HOME (`<real_home>`) を取り出す。非コンテナならそのまま返す。
    public static func realUserHome(from home: URL) -> URL {
        let std = home.standardizedFileURL
        guard std.lastPathComponent == "Data" else { return std }
        let idDir = std.deletingLastPathComponent()
        let containers = idDir.deletingLastPathComponent()
        guard containers.lastPathComponent == "Containers" else { return std }
        let library = containers.deletingLastPathComponent()
        guard library.lastPathComponent == "Library" else { return std }
        return library.deletingLastPathComponent()
    }

    public static func appGroupDirectory(
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    ) -> URL {
        realUserHome(from: home)
            .appendingPathComponent("Library/Group Containers/\(macOSAppGroup)", isDirectory: true)
    }

    public static func serverStateDirectory(
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        sandboxed: Bool = isSandboxed()
    ) -> URL {
        if sandboxed {
            return appGroupDirectory(home: home).appendingPathComponent("server", isDirectory: true)
        }
        return home.appendingPathComponent(
            "Library/Application Support/tech.anycreative.lnx-server",
            isDirectory: true
        )
    }

    public static func serverLogURL(
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        sandboxed: Bool = isSandboxed(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if sandboxed {
            return appGroupDirectory(home: home).appendingPathComponent("log/lnx-server.kdl.log")
        }
        if let dir = environment["CHRONISTA_LOG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("lnx-server.kdl.log")
        }
        if let xdg = environment["XDG_STATE_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("chronista/log/lnx-server.kdl.log")
        }
        return home.appendingPathComponent(".local/state/chronista/log/lnx-server.kdl.log")
    }

    /// `LNX_ENDPOINT_PATH` があれば最優先し、無ければ標準パスと macOS App Group パスのうち
    /// 実在して更新時刻が最も新しい `endpoint.json` を返す。
    public static func resolveEndpointURL(
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        sandboxed: Bool = isSandboxed(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let explicit = environment["LNX_ENDPOINT_PATH"], !explicit.isEmpty {
            return URL(fileURLWithPath: explicit)
        }
        let stdHome = home.standardizedFileURL
        let stdEp = stdHome.appendingPathComponent(endpointRelativePath)
        let realHome = realUserHome(from: stdHome)
        let groupDir = appGroupDirectory(home: stdHome)
        let groupEp = groupDir.appendingPathComponent("endpoint.json")
        let groupServerEp = groupDir.appendingPathComponent("server/endpoint.json")
        var candidates: [URL] = [stdEp, groupEp, groupServerEp]
        if realHome.path != stdHome.path {
            candidates.append(realHome.appendingPathComponent(endpointRelativePath))
        }

        var best: (date: Date, url: URL)?
        for candidate in candidates {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: candidate.path) {
                let mtime = (attrs[.modificationDate] as? Date) ?? .distantPast
                if best == nil || mtime > best!.date {
                    best = (mtime, candidate)
                }
            }
        }
        if let chosen = best?.url {
            return chosen
        }
        return sandboxed ? groupEp : stdEp
    }

    #if os(macOS)
    /// `<stateDirectory>/runtime.lock` が `lnx-server` によって排他 `flock` 保持中かを調べる（`launchctl` 不要）
    public static func isRuntimeLocked(stateDirectory: URL) -> Bool {
        let lockPath = stateDirectory.appendingPathComponent("runtime.lock").path
        let fd = Darwin.open(lockPath, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            _ = flock(fd, LOCK_UN)
            return false
        }
        return Darwin.errno == EWOULDBLOCK || Darwin.errno == EAGAIN
    }
    #endif
}
