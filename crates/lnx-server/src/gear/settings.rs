use lnx_protocol::Assignment;
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, BTreeSet},
    io::Write,
    path::{Path, PathBuf},
};

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct SavedSettings {
    pub version: u32,
    pub gears: BTreeMap<String, SavedGear>,
    #[serde(default)]
    pub initialized_clients: BTreeSet<String>,
    /// 接続アプリの人間向け表示名（client_id → display_name）
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub client_names: BTreeMap<String, String>,
    /// Gear の setup の持ち主。gear_id → client_id → 登録した setup
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub gear_setups: BTreeMap<String, BTreeMap<String, ClientSetups>>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SavedGearMeta {
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub maker: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub model: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub kind: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub capabilities: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub usb_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub serial: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub firmware: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub asset_id: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub midi_ci_pe: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub custom_override: bool,
}

/// あるアプリが Gear に持つ setup（Roto 本体の保存枠の番号）
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct ClientSetups {
    pub setups: Vec<u8>,
    /// 最後に選んだ setup。持ち主に戻ったらここへ戻す
    #[serde(default)]
    pub last: Option<u8>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SavedGear {
    pub profile_id: String,
    pub name: String,
    pub assignment: Assignment,
    #[serde(default)]
    pub meta: SavedGearMeta,
}

pub struct SettingsStore {
    pub directory: PathBuf,
}

pub struct RuntimeLock {
    _file: std::fs::File,
}

impl RuntimeLock {
    pub fn acquire(directory: &Path) -> anyhow::Result<Self> {
        private_dir(directory)?;
        let mut options = std::fs::OpenOptions::new();
        options.read(true).write(true).create(true).truncate(false);
        let file = private_file(&mut options).open(directory.join("runtime.lock"))?;
        if let Err(error) = file.try_lock() {
            anyhow::bail!("lnx-server already running or lock unavailable: {error}");
        }
        Ok(Self { _file: file })
    }
}

impl SettingsStore {
    pub fn new(directory: &Path) -> Self {
        Self {
            directory: directory.into(),
        }
    }

    pub fn load(&self) -> anyhow::Result<SavedSettings> {
        let path = self.directory.join("settings.json");
        let bytes = match std::fs::read(path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                return Ok(SavedSettings {
                    version: 1,
                    ..Default::default()
                });
            }
            Err(error) => return Err(error.into()),
        };
        let settings: SavedSettings = serde_json::from_slice(&bytes)?;
        anyhow::ensure!(
            settings.version == 1,
            "unsupported settings version {}",
            settings.version
        );
        Ok(settings)
    }

    pub fn save(&self, settings: &SavedSettings) -> anyhow::Result<()> {
        anyhow::ensure!(settings.version == 1, "unsupported settings version");
        atomic_write(
            &self.directory,
            "settings.json",
            &serde_json::to_vec_pretty(settings)?,
        )
    }
}

/// rename の対象と別 inode を flock する。サービス単一起動 lock は runtime.lock。
pub fn atomic_write(directory: &Path, name: &str, bytes: &[u8]) -> anyhow::Result<()> {
    private_dir(directory)?;
    let temporary = directory.join(format!(".{name}.{}", uuid::Uuid::new_v4()));
    let result = (|| -> anyhow::Result<()> {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        let mut file = private_file(&mut options).open(&temporary)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        std::fs::rename(&temporary, directory.join(name))?;
        sync_dir(directory)?;
        Ok(())
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(temporary);
    }
    result
}

/// App Group ルート（macOS App Sandbox ではルート自体の `chmod` が `EPERM` になる）向けの atomic 書き出し。
/// 既存ディレクトリへの `set_permissions` を行わず、一時ファイル側を `0o600` で作成して rename する。
pub fn atomic_write_shared(directory: &Path, name: &str, bytes: &[u8]) -> anyhow::Result<()> {
    if !directory.exists() {
        std::fs::create_dir_all(directory)?;
    }
    let temporary = directory.join(format!(".{name}.{}", uuid::Uuid::new_v4()));
    let result = (|| -> anyhow::Result<()> {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        let mut file = private_file(&mut options).open(&temporary)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        std::fs::rename(&temporary, directory.join(name))?;
        let _ = sync_dir(directory);
        Ok(())
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(temporary);
    }
    result
}

#[cfg(unix)]
fn private_dir(directory: &Path) -> std::io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    std::fs::create_dir_all(directory)?;
    std::fs::set_permissions(directory, std::fs::Permissions::from_mode(0o700))
}
#[cfg(not(unix))]
fn private_dir(directory: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(directory)
}
#[cfg(unix)]
fn private_file(options: &mut std::fs::OpenOptions) -> &mut std::fs::OpenOptions {
    use std::os::unix::fs::OpenOptionsExt;
    options.mode(0o600)
}
#[cfg(not(unix))]
fn private_file(options: &mut std::fs::OpenOptions) -> &mut std::fs::OpenOptions {
    options
}
#[cfg(unix)]
fn sync_dir(directory: &Path) -> std::io::Result<()> {
    std::fs::File::open(directory)?.sync_all()
}
#[cfg(not(unix))]
fn sync_dir(_directory: &Path) -> std::io::Result<()> {
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_one_runtime_can_hold_a_directory_and_exit_releases_it() {
        let dir = tempfile::tempdir().unwrap();
        let first = RuntimeLock::acquire(dir.path()).unwrap();
        assert!(RuntimeLock::acquire(dir.path()).is_err());
        drop(first);
        assert!(RuntimeLock::acquire(dir.path()).is_ok());
    }

    #[test]
    fn atomic_write_shared_preserves_existing_parent_permissions_and_sets_0600_on_file() {
        let dir = tempfile::tempdir().unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(dir.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        atomic_write_shared(dir.path(), "endpoint.json", b"{\"ok\":true}").unwrap();
        let written = dir.path().join("endpoint.json");
        assert_eq!(std::fs::read(&written).unwrap(), b"{\"ok\":true}");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let parent_mode = std::fs::metadata(dir.path()).unwrap().permissions().mode() & 0o777;
            let file_mode = std::fs::metadata(&written).unwrap().permissions().mode() & 0o777;
            assert_eq!(parent_mode, 0o755);
            assert_eq!(file_mode, 0o600);
        }
    }

    #[test]
    fn saved_off_survives_reopening_without_runtime_lease() {
        let dir = tempfile::tempdir().unwrap();
        let store = SettingsStore::new(dir.path());
        let settings = SavedSettings {
            version: 1,
            gears: BTreeMap::from([(
                "nano-1".into(),
                SavedGear {
                    profile_id: "nanokontrol".into(),
                    name: "nanoKONTROL2".into(),
                    assignment: Assignment {
                        client_id: None,
                        revision: 7,
                        expected: true,
                    },
                    meta: Default::default(),
                },
            )]),
            initialized_clients: BTreeSet::new(),
            gear_setups: BTreeMap::new(),
            client_names: BTreeMap::new(),
        };
        store.save(&settings).unwrap();
        assert_eq!(SettingsStore::new(dir.path()).load().unwrap(), settings);
    }

    #[test]
    fn corrupt_or_future_settings_fail_closed() {
        let dir = tempfile::tempdir().unwrap();
        let store = SettingsStore::new(dir.path());
        let file = dir.path().join("settings.json");
        std::fs::write(&file, "{broken").unwrap();
        assert!(store.load().is_err());
        std::fs::write(&file, r#"{"version":99,"gears":{}}"#).unwrap();
        assert!(store.load().is_err());
    }
}
