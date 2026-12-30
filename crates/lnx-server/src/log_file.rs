//! ログの置き場 — 常駐（SMAppService）の plist は `~` を展開せず、StandardOutPath に家のパスを書けない。
//! `--log-file` の `~/` は自分で展開し、stdout / stderr をそのファイルへ向ける（launchd の StandardOutPath と同じ効き）
use std::path::{Path, PathBuf};

use anyhow::{Context, Result};

/// 先頭の `~/`（と `~` だけ）を家に展開する。家が分からなければそのまま
pub fn expand_home(path: &Path, home: Option<&Path>) -> PathBuf {
    match (path.strip_prefix("~"), home) {
        (Ok(rest), Some(home)) => home.join(rest),
        _ => path.to_path_buf(),
    }
}

/// 既定の Chronista 共通ログパス（`lnx-server.kdl.log`）を解決する。
/// - App Sandbox 内: App Group 配下の `log/lnx-server.kdl.log`
/// - 非 Sandbox: `CHRONISTA_LOG_DIR` → `XDG_STATE_HOME/chronista/log` → `~/.local/state/chronista/log`
pub fn resolve_default_kdl_log_path(
    home: Option<&Path>,
    xdg_state_home: Option<&Path>,
    chronista_log_dir: Option<&Path>,
    sandboxed: bool,
) -> Option<PathBuf> {
    if sandboxed {
        return home
            .map(|h| crate::identity::app_group_dir_for_home(h).join("log/lnx-server.kdl.log"));
    }
    if let Some(dir) = chronista_log_dir.filter(|p| !p.as_os_str().is_empty()) {
        return Some(dir.join("lnx-server.kdl.log"));
    }
    if let Some(xdg) = xdg_state_home.filter(|p| !p.as_os_str().is_empty()) {
        return Some(xdg.join("chronista/log/lnx-server.kdl.log"));
    }
    home.map(|h| h.join(".local/state/chronista/log/lnx-server.kdl.log"))
}

/// App Sandbox 内かつ既定のログパス指定時は、
/// メインアプリ（LnxCreare）のログビューアからも読めるよう共有 App Group 配下に向ける。
pub fn resolve_log_path(path: &Path, home: Option<&Path>, sandboxed: bool) -> PathBuf {
    let is_legacy_default = path == Path::new("~/Library/Logs/lnx-server.log");
    let is_chronista_default = path == Path::new("~/.local/state/chronista/log/lnx-server.kdl.log");
    if sandboxed
        && (is_legacy_default || is_chronista_default)
        && let Some(home) = home
    {
        return crate::identity::app_group_dir_for_home(home).join("log/lnx-server.kdl.log");
    }
    if !sandboxed
        && (is_legacy_default || is_chronista_default)
        && let Some(resolved) = resolve_default_kdl_log_path(
            home,
            std::env::var_os("XDG_STATE_HOME")
                .map(PathBuf::from)
                .as_deref(),
            std::env::var_os("CHRONISTA_LOG_DIR")
                .map(PathBuf::from)
                .as_deref(),
            false,
        )
    {
        return resolved;
    }
    expand_home(path, home)
}

/// stdout と stderr を path（追記）へ向ける。println の行も tracing も panic もここに入る。
/// 何かを書く前（tracing を始める前）に呼ぶ
pub fn redirect_stdio(path: &Path) -> Result<()> {
    use std::os::fd::AsRawFd;

    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).with_context(|| format!("{} を作れない", dir.display()))?;
    }
    let file = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
        .with_context(|| format!("ログ {} を開けない", path.display()))?;
    for target in [libc::STDOUT_FILENO, libc::STDERR_FILENO] {
        // SAFETY: どちらも開いている fd。dup2 は target を file の複製に置き換えるだけ
        if unsafe { libc::dup2(file.as_raw_fd(), target) } == -1 {
            return Err(std::io::Error::last_os_error())
                .with_context(|| format!("出力をログ {} へ向けられない", path.display()));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sandbox_resolves_default_log_and_state_dir_into_shared_app_group() {
        let sandbox_home =
            Path::new("/Users/makomac/Library/Containers/tech.anycreative.lnx-server/Data");
        let fallback =
            Some(sandbox_home.join("Library/Application Support/tech.anycreative.lnx-server"));

        assert_eq!(
            crate::identity::resolve_default_state_dir(Some(sandbox_home), fallback.clone(), true),
            Some(PathBuf::from(
                "/Users/makomac/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx/server"
            ))
        );
        assert_eq!(
            crate::identity::resolve_default_state_dir(
                Some(Path::new("/Users/makomac")),
                fallback.clone(),
                false
            ),
            fallback
        );

        assert_eq!(
            resolve_log_path(
                Path::new("~/Library/Logs/lnx-server.log"),
                Some(sandbox_home),
                true
            ),
            PathBuf::from(
                "/Users/makomac/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx/log/lnx-server.kdl.log"
            )
        );
        assert_eq!(
            resolve_log_path(
                Path::new("~/Library/Logs/lnx-server.log"),
                Some(Path::new("/Users/makomac")),
                false
            ),
            PathBuf::from("/Users/makomac/.local/state/chronista/log/lnx-server.kdl.log")
        );
    }
}
