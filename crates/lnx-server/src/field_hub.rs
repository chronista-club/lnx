//! `FieldHub` — `club-field` (`[::1]:7879`) の `presence.List` 自動検出・`unison::sync` Slave 中継・常駐制御
//! Spec: docs/spec/06-club-field-cockpit.md / Design: docs/design/08-club-field-cockpit.md
//! Action: mem_1CiGQ2N7oEWaxU7eZrnL54 (derived from mem_1CiBoJfWAz2HpqqSsT4zsL)

use std::collections::BTreeMap;
use std::fmt;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::process::Command;
use std::str::FromStr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use lnx_protocol::real_user_home;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::sync::{broadcast, mpsc, oneshot};
use tracing::{info, warn};
use unison::ProtocolClient;
use unison::network::channel::UnisonChannel;
use unison::network::{MessageType, NetworkError};
use unison::sync::{
    ConnectedSlave, FEED_PATIENCE, FeedAcceptor, JOIN, JoinError, SlotState, Snapshot as SyncSnap,
};

use crate::config::ServerEntry;
use crate::registry::Registry;

pub const DEFAULT_FIELD_PLACEHOLDER: &str = "field";
pub const DEFAULT_FIELD_FALLBACK_TARGET: &str = "#studio";
pub const DEFAULT_FIELD_ENDPOINT: &str = "[::1]:7879";
pub const DEFAULT_FIELD_PORT: u16 = 7879;

const FIELD_PRESENCE_CHANNEL: &str = "presence";
const FIELD_FEED_CHANNEL: &str = "feed";
const FIELD_LIST_METHOD: &str = "List";

// ───────────────────────── 4-Tier Field Address ─────────────────────────

/// 4 段階の Field スコープ分類（REQ-FIELD-001）
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FieldScope {
    /// `#<name>` — 手元 loopback (`[::1]:7879`) 専用
    Loopback,
    /// `@<host>.local#<name>`（または `.` を含む非 Hub ローカルホスト名義）— スタジオ同一 LAN 専用
    Lan,
    /// `@<owner>#<name>` — Chronista Hub の招待制共有 (`visibility = shared`)
    HubShared,
    /// `@world#<name>` — Chronista Hub 予約ハンドル公開ワールド (`visibility = public`)
    HubPublic,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum FieldAddressError {
    #[error("Field アドレスが空")]
    Empty,
    #[error("Field アドレスに空白が入っている")]
    Whitespace,
    #[error("`#` が無い（`#<name>` か `@<owner>#<name>` の形で）")]
    MissingHash,
    #[error("`#` が 2 つ以上ある")]
    ExtraHash,
    #[error("Field 名が空")]
    EmptyName,
    #[error("`@` の後の持ち主が空")]
    EmptyOwner,
    #[error("持ち主の前に `@` が無い（`@<owner>#<name>` の形で）")]
    MissingAt,
    #[error("持ち主か名前に `@` が入っている")]
    ExtraAt,
}

/// `club-field` の `FieldKey` 文法と完全互換な正規アドレス
#[derive(Clone, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub struct FieldAddress {
    pub owner: String,
    pub name: String,
}

impl FieldAddress {
    pub fn fallback_studio() -> Self {
        Self {
            owner: String::new(),
            name: "studio".into(),
        }
    }

    pub fn parse(raw: &str) -> Result<Self, FieldAddressError> {
        if raw.is_empty() {
            return Err(FieldAddressError::Empty);
        }
        if raw.chars().any(char::is_whitespace) {
            return Err(FieldAddressError::Whitespace);
        }
        let (prefix, name) = raw.split_once('#').ok_or(FieldAddressError::MissingHash)?;
        if name.contains('#') {
            return Err(FieldAddressError::ExtraHash);
        }
        if name.is_empty() {
            return Err(FieldAddressError::EmptyName);
        }
        if name.contains('@') {
            return Err(FieldAddressError::ExtraAt);
        }
        let owner = match prefix.strip_prefix('@') {
            Some("") => return Err(FieldAddressError::EmptyOwner),
            Some(o) => {
                if o.contains('@') {
                    return Err(FieldAddressError::ExtraAt);
                }
                o
            }
            None if prefix.is_empty() => "",
            None => return Err(FieldAddressError::MissingAt),
        };
        Ok(Self {
            owner: owner.to_string(),
            name: name.to_string(),
        })
    }

    pub fn check(&self) -> Result<(), FieldAddressError> {
        for part in [&self.owner, &self.name] {
            if part.chars().any(char::is_whitespace) {
                return Err(FieldAddressError::Whitespace);
            }
            if part.contains('#') {
                return Err(FieldAddressError::ExtraHash);
            }
            if part.contains('@') {
                return Err(FieldAddressError::ExtraAt);
            }
        }
        if self.name.is_empty() {
            return Err(FieldAddressError::EmptyName);
        }
        Ok(())
    }

    pub fn canonical(&self) -> String {
        if self.owner.is_empty() {
            format!("#{}", self.name)
        } else {
            format!("@{}#{}", self.owner, self.name)
        }
    }

    fn matches_hub_handle(owner: &str) -> bool {
        let len = owner.len();
        if !(1..=31).contains(&len) {
            return false;
        }
        let mut chars = owner.chars();
        let Some(first) = chars.next() else {
            return false;
        };
        if !(first.is_ascii_lowercase() || first.is_ascii_digit()) {
            return false;
        }
        chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
    }

    pub fn scope(&self) -> FieldScope {
        if self.owner.is_empty() {
            return FieldScope::Loopback;
        }
        if self.owner == "world" {
            return FieldScope::HubPublic;
        }
        let lower = self.owner.to_ascii_lowercase();
        if lower.ends_with(".local") || !Self::matches_hub_handle(&self.owner) {
            return FieldScope::Lan;
        }
        FieldScope::HubShared
    }

    pub fn is_hub_publishable(&self) -> bool {
        matches!(self.scope(), FieldScope::HubShared | FieldScope::HubPublic)
    }
}

impl fmt::Display for FieldAddress {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.canonical())
    }
}

impl FromStr for FieldAddress {
    type Err = FieldAddressError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        Self::parse(s)
    }
}

/// `lnx-server.toml` の非 Field 外部サーバ設定に、ローカル `club.field` エントリを先頭合成する。
/// `discovered_field_name` が `Some("#hq")` のように判明した時点で `Registry` の表示名も `#hq` に更新する。
pub fn build_registry_entries(
    configured_non_field: &[ServerEntry],
    discovered_field_name: Option<&str>,
) -> Vec<ServerEntry> {
    let mut out = Vec::with_capacity(configured_non_field.len() + 1);
    out.push(ServerEntry {
        id: "club.field".into(),
        name: discovered_field_name
            .unwrap_or(DEFAULT_FIELD_PLACEHOLDER)
            .to_string(),
        kind: "field".into(),
        host: "localhost".into(),
        port: DEFAULT_FIELD_PORT,
    });
    for entry in configured_non_field {
        if entry.kind != "field" {
            out.push(entry.clone());
        }
    }
    out
}

/// `lnx-server.toml` に明示された `kind = "field"` ターゲットがあれば読む（無ければ `None` ＝ `club-field` 自動検出）
pub fn configured_field_override(configured: &[ServerEntry]) -> Option<FieldAddress> {
    configured
        .iter()
        .find(|entry| entry.kind == "field")
        .and_then(|entry| FieldAddress::parse(&entry.name).ok())
}

// ───────────────────────── Daemon Control Abstraction ─────────────────────────

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DaemonAction {
    Up,
    Down,
    Status,
}

impl DaemonAction {
    pub fn parse(raw: &str) -> Result<Self, String> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "up" | "start" => Ok(Self::Up),
            "down" | "stop" => Ok(Self::Down),
            "status" | "ps" => Ok(Self::Status),
            other => Err(format!("unknown daemon action: {other}")),
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct DaemonControlStatus {
    pub installed: bool,
    pub running: bool,
    /// `club.chronista.field.plist` や `field ps` から読み取れたホスト中の Field 名（例: `#hq`）
    #[serde(skip_serializing_if = "Option::is_none")]
    pub configured_target: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

pub trait FieldDaemonController: Send + Sync + 'static {
    fn status(&self) -> DaemonControlStatus;
    fn control(&self, action: DaemonAction) -> Result<DaemonControlStatus, String>;
}

/// 実環境の `~/.local/share/club-field/bin/field` と `~/Library/LaunchAgents/club.chronista.field.plist` を参照する実装
pub struct LocalFieldDaemonController {
    bin_path: PathBuf,
    plist_path: PathBuf,
}

impl Default for LocalFieldDaemonController {
    fn default() -> Self {
        Self::new()
    }
}

impl LocalFieldDaemonController {
    pub fn new() -> Self {
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .map(|h| real_user_home(&h))
            .unwrap_or_else(|| PathBuf::from("/"));
        Self {
            bin_path: home.join(".local/share/club-field/bin/field"),
            plist_path: home.join("Library/LaunchAgents/club.chronista.field.plist"),
        }
    }

    /// `club.chronista.field.plist` の `ProgramArguments` に記録された `--field <TARGET>` を読み取る。
    /// これにより `up -d` 再起動時もユーザーが `club-field` で設定した `#hq` 等の名前をそのまま引き継ぐ。
    fn read_plist_field_args(&self) -> Vec<String> {
        let Ok(xml) = std::fs::read_to_string(&self.plist_path) else {
            return Vec::new();
        };
        extract_plist_field_targets(&xml)
    }

    fn run_ps(&self) -> DaemonControlStatus {
        let plist_targets: Vec<FieldAddress> = self
            .read_plist_field_args()
            .iter()
            .filter_map(|t| FieldAddress::parse(t).ok())
            .collect();
        let configured_target =
            select_preferred_listed_field(&plist_targets).map(|f| f.canonical());
        if !self.bin_path.is_file() {
            return DaemonControlStatus {
                installed: false,
                running: false,
                configured_target,
                detail: None,
            };
        }
        let mut cmd = Command::new(&self.bin_path);
        cmd.arg("ps");
        // `field ps` takes at most 1 `--field <TARGET>` argument (clap Option<FieldKey>)
        if let Some(ref single) = configured_target {
            cmd.args(["--field", single]);
        }
        match cmd.output() {
            Ok(out) => {
                let text = String::from_utf8_lossy(&out.stdout).trim().to_string();
                let running = out.status.success()
                    && (text.contains("field: running") || text.contains("launchd: running"));
                DaemonControlStatus {
                    installed: true,
                    running,
                    configured_target,
                    detail: (!text.is_empty()).then_some(text),
                }
            }
            Err(err) => DaemonControlStatus {
                installed: true,
                running: false,
                configured_target,
                detail: Some(err.to_string()),
            },
        }
    }
}

/// LaunchAgent plist XML から `<string>--field</string><string>#hq</string>` のターゲット群を抽出する純粋ヘルパ
pub fn extract_plist_field_targets(xml: &str) -> Vec<String> {
    let mut strings = Vec::new();
    let mut rest = xml;
    while let Some(start) = rest.find("<string>") {
        let after = &rest[start + "<string>".len()..];
        let Some(end) = after.find("</string>") else {
            break;
        };
        strings.push(after[..end].trim().to_string());
        rest = &after[end + "</string>".len()..];
    }
    let mut targets = Vec::new();
    let mut i = 0;
    while i < strings.len() {
        if strings[i] == "--field"
            && let Some(val) = strings.get(i + 1)
            && FieldAddress::parse(val).is_ok()
        {
            targets.push(val.clone());
            i += 2;
            continue;
        }
        i += 1;
    }
    targets
}

impl FieldDaemonController for LocalFieldDaemonController {
    fn status(&self) -> DaemonControlStatus {
        self.run_ps()
    }

    fn control(&self, action: DaemonAction) -> Result<DaemonControlStatus, String> {
        if action == DaemonAction::Status {
            return Ok(self.run_ps());
        }
        if !self.bin_path.is_file() {
            return Err(format!(
                "club-field binary not found at {}",
                self.bin_path.display()
            ));
        }
        let plist_targets = self.read_plist_field_args();
        let mut cmd = Command::new(&self.bin_path);
        match action {
            DaemonAction::Up => {
                cmd.args(["up", "-d"]);
                for t in &plist_targets {
                    cmd.args(["--field", t]);
                }
            }
            DaemonAction::Down => {
                cmd.arg("down");
            }
            DaemonAction::Status => {
                cmd.arg("ps");
            }
        }
        let out = cmd
            .output()
            .map_err(|e| format!("failed to run club-field: {e}"))?;
        if !out.status.success() {
            let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
            let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
            let msg = if !stderr.is_empty() { stderr } else { stdout };
            return Err(if msg.is_empty() {
                format!("field {:?} exited with {}", action, out.status)
            } else {
                msg
            });
        }
        Ok(self.run_ps())
    }
}

/// テストやインメモリ起動用の No-op コントローラ
pub struct NoopFieldDaemonController;

impl FieldDaemonController for NoopFieldDaemonController {
    fn status(&self) -> DaemonControlStatus {
        DaemonControlStatus::default()
    }

    fn control(&self, _action: DaemonAction) -> Result<DaemonControlStatus, String> {
        Err("club-field daemon control is disabled in this environment".into())
    }
}

// ───────────────────────── Wire Snapshot & Auto-Discovery Slave ─────────────────────────

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct FieldSlotView {
    pub rev: u64,
    pub value: Value,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct FieldViewSnapshot {
    pub target: String,
    pub scope: FieldScope,
    pub hub_publishable: bool,
    pub endpoint: String,
    pub connected: bool,
    pub place: Option<String>,
    pub life: Option<u64>,
    pub daemon_installed: bool,
    pub daemon_running: bool,
    pub slots: BTreeMap<String, FieldSlotView>,
    pub last_error: Option<String>,
}

#[derive(Clone, Debug)]
pub struct FieldHubConfig {
    /// `None`（既定）のとき `club-field` の `presence.List` から開いている Field（例 `#hq`）を自動検出して追従する
    pub pinned_target: Option<FieldAddress>,
    pub endpoint: SocketAddr,
    pub reconnect_interval: Duration,
}

impl Default for FieldHubConfig {
    fn default() -> Self {
        Self {
            pinned_target: None,
            endpoint: DEFAULT_FIELD_ENDPOINT
                .parse()
                .expect("valid default field endpoint"),
            reconnect_interval: Duration::from_secs(5),
        }
    }
}

#[derive(Deserialize)]
struct WireListReply {
    #[serde(default)]
    fields: Vec<FieldAddress>,
}

#[derive(Deserialize)]
struct WireJoinReply {
    #[serde(default)]
    owner: Option<String>,
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    place: Option<String>,
    #[serde(default)]
    life: Option<u64>,
    #[serde(default)]
    slots: Option<BTreeMap<String, SlotState>>,
    #[serde(default)]
    error: Option<String>,
}

struct JoinedFieldUpstream {
    joined_target: FieldAddress,
    place: String,
    life: u64,
    slave: ConnectedSlave,
}

/// `presence.List` の応答から優先入場する Field を選ぶ（手元 `owner == ""` 優先 → 先頭）
pub fn select_preferred_listed_field(listed: &[FieldAddress]) -> Option<FieldAddress> {
    let valid: Vec<&FieldAddress> = listed.iter().filter(|f| f.check().is_ok()).collect();
    valid
        .iter()
        .find(|f| f.owner.is_empty())
        .or_else(|| valid.first())
        .map(|f| (*f).clone())
}

async fn connect_upstream_slave(
    addr: SocketAddr,
    pinned_target: Option<&FieldAddress>,
    plist_hint: Option<&FieldAddress>,
) -> Result<JoinedFieldUpstream, JoinError> {
    if !addr.ip().is_loopback() {
        return Err(JoinError::Refused(
            "non-loopback club-field endpoint is not permitted".into(),
        ));
    }
    let client =
        ProtocolClient::insecure_localhost().map_err(|e| JoinError::Network(e.to_string()))?;
    let feed_acceptor = FeedAcceptor::register(&client, FIELD_FEED_CHANNEL).await;

    let entered = async {
        client
            .connect(&addr.to_string())
            .await
            .map_err(|e| JoinError::Network(e.to_string()))?;
        let presence = Arc::new(
            client
                .open_channel(FIELD_PRESENCE_CHANNEL)
                .await
                .map_err(|e| JoinError::Network(e.to_string()))?,
        );

        // 明示固定ターゲットが無ければ `presence.List` で現在 `club-field` がホストしている Field（例 `#hq`）を自動解決する
        let resolved_target = match pinned_target {
            Some(pinned) => pinned.clone(),
            None => {
                let discovered = match tokio::time::timeout(
                    Duration::from_secs(2),
                    presence.request::<_, WireListReply>(FIELD_LIST_METHOD, &json!({})),
                )
                .await
                {
                    Ok(Ok(list_reply)) => select_preferred_listed_field(&list_reply.fields),
                    _ => None,
                };
                discovered
                    .or_else(|| plist_hint.cloned())
                    .unwrap_or_else(FieldAddress::fallback_studio)
            }
        };

        let reply: WireJoinReply = presence
            .request(
                JOIN,
                &json!({
                    "owner": resolved_target.owner,
                    "name": resolved_target.name,
                }),
            )
            .await
            .map_err(|e| JoinError::Network(e.to_string()))?;
        if let Some(err) = reply.error {
            return Err(JoinError::Refused(err));
        }
        let life = reply
            .life
            .ok_or_else(|| JoinError::Refused("missing life in JoinReply".into()))?;
        let joined_target = match (reply.owner, reply.name) {
            (Some(o), Some(n)) if !n.is_empty() => FieldAddress { owner: o, name: n },
            _ => resolved_target,
        };
        let place = reply.place.unwrap_or_else(|| "local".into());
        let slots = reply.slots.unwrap_or_default();
        let feed_stream = feed_acceptor.wait(FEED_PATIENCE).await?;
        Ok((joined_target, place, life, slots, presence, feed_stream))
    }
    .await;

    match entered {
        Ok((joined_target, place, life, slots, presence, feed_stream)) => {
            let sync_snap = SyncSnap { life, slots };
            let slave = ConnectedSlave::attach(sync_snap, presence, feed_stream, client);
            Ok(JoinedFieldUpstream {
                joined_target,
                place,
                life,
                slave,
            })
        }
        Err(err) => {
            let _ = client.disconnect().await;
            Err(err)
        }
    }
}

enum WorkerCmd {
    SetSlot {
        slot: String,
        value: Value,
        reply: oneshot::Sender<Result<FieldViewSnapshot, String>>,
    },
    RefreshAfterDaemon {
        daemon: DaemonControlStatus,
        immediate_reconnect: bool,
        reply: oneshot::Sender<FieldViewSnapshot>,
    },
    Shutdown {
        reply: oneshot::Sender<()>,
    },
}

/// `lnx-server` 内の Field Slave 中継ハブ
pub struct FieldHub {
    state: Arc<Mutex<FieldViewSnapshot>>,
    events_tx: broadcast::Sender<FieldViewSnapshot>,
    cmd_tx: mpsc::Sender<WorkerCmd>,
    daemon_ctl: Arc<dyn FieldDaemonController>,
}

impl FieldHub {
    pub fn in_memory() -> Arc<Self> {
        let cfg = FieldHubConfig {
            pinned_target: None,
            endpoint: "[::1]:9".parse().unwrap(),
            reconnect_interval: Duration::from_secs(60),
        };
        Self::start(cfg, Arc::new(NoopFieldDaemonController), None)
    }

    pub fn start(
        cfg: FieldHubConfig,
        daemon_ctl: Arc<dyn FieldDaemonController>,
        registry_sync: Option<(Registry, Vec<ServerEntry>)>,
    ) -> Arc<Self> {
        let initial_daemon = daemon_ctl.status();
        let initial_addr = cfg
            .pinned_target
            .clone()
            .or_else(|| {
                initial_daemon
                    .configured_target
                    .as_deref()
                    .and_then(|t| FieldAddress::parse(t).ok())
            })
            .unwrap_or_else(FieldAddress::fallback_studio);

        if let Some((ref reg, ref non_field)) = registry_sync {
            let initial_label = cfg
                .pinned_target
                .as_ref()
                .map(FieldAddress::canonical)
                .or_else(|| initial_daemon.configured_target.clone());
            reg.replace(build_registry_entries(non_field, initial_label.as_deref()));
        }

        let initial_snap = FieldViewSnapshot {
            target: initial_addr.canonical(),
            scope: initial_addr.scope(),
            hub_publishable: initial_addr.is_hub_publishable(),
            endpoint: cfg.endpoint.to_string(),
            connected: false,
            place: None,
            life: None,
            daemon_installed: initial_daemon.installed,
            daemon_running: initial_daemon.running,
            slots: BTreeMap::new(),
            last_error: None,
        };

        let state = Arc::new(Mutex::new(initial_snap));
        let (events_tx, _) = broadcast::channel(64);
        let (cmd_tx, cmd_rx) = mpsc::channel(32);

        let hub = Arc::new(Self {
            state: Arc::clone(&state),
            events_tx: events_tx.clone(),
            cmd_tx,
            daemon_ctl: Arc::clone(&daemon_ctl),
        });

        tokio::spawn(run_field_worker(
            cfg,
            daemon_ctl,
            registry_sync,
            state,
            events_tx,
            cmd_rx,
        ));
        hub
    }

    pub fn snapshot(&self) -> FieldViewSnapshot {
        self.state.lock().expect("field state poisoned").clone()
    }

    pub fn subscribe(&self) -> broadcast::Receiver<FieldViewSnapshot> {
        self.events_tx.subscribe()
    }

    pub async fn set_slot(&self, slot: &str, value: Value) -> Result<FieldViewSnapshot, String> {
        let trimmed = slot.trim();
        if trimmed.is_empty() {
            return Err("slot name cannot be empty".into());
        }
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(WorkerCmd::SetSlot {
                slot: trimmed.to_string(),
                value,
                reply: tx,
            })
            .await
            .map_err(|_| "FieldHub worker stopped".to_string())?;
        rx.await
            .map_err(|_| "FieldHub worker dropped reply".to_string())?
    }

    pub async fn control_daemon(&self, raw_action: &str) -> Result<FieldViewSnapshot, String> {
        let action = DaemonAction::parse(raw_action)?;
        let ctl = Arc::clone(&self.daemon_ctl);
        let daemon = tokio::task::spawn_blocking(move || ctl.control(action))
            .await
            .map_err(|e| format!("daemon control task failed: {e}"))??;

        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(WorkerCmd::RefreshAfterDaemon {
                daemon,
                immediate_reconnect: action == DaemonAction::Up,
                reply: tx,
            })
            .await
            .map_err(|_| "FieldHub worker stopped".to_string())?;
        rx.await
            .map_err(|_| "FieldHub worker dropped reply".to_string())
    }

    pub async fn shutdown(&self) {
        let (tx, rx) = oneshot::channel();
        if self
            .cmd_tx
            .send(WorkerCmd::Shutdown { reply: tx })
            .await
            .is_ok()
        {
            let _ = tokio::time::timeout(Duration::from_millis(500), rx).await;
        }
    }
}

fn convert_slots(slots: &BTreeMap<String, SlotState>) -> BTreeMap<String, FieldSlotView> {
    slots
        .iter()
        .map(|(k, s)| {
            (
                k.clone(),
                FieldSlotView {
                    rev: s.rev,
                    value: s.value(),
                },
            )
        })
        .collect()
}

async fn run_field_worker(
    cfg: FieldHubConfig,
    daemon_ctl: Arc<dyn FieldDaemonController>,
    registry_sync: Option<(Registry, Vec<ServerEntry>)>,
    state: Arc<Mutex<FieldViewSnapshot>>,
    events_tx: broadcast::Sender<FieldViewSnapshot>,
    mut cmd_rx: mpsc::Receiver<WorkerCmd>,
) {
    let endpoint = cfg.endpoint;
    let mut upstream: Option<JoinedFieldUpstream> = None;
    let mut logged_offline = false;
    let mut last_registry_target: Option<String> = None;
    let mut next_connect_at = tokio::time::Instant::now();

    let sync_registry = |new_target: &str, last: &mut Option<String>| {
        if last.as_deref() == Some(new_target) {
            return;
        }
        *last = Some(new_target.to_string());
        if let Some((ref reg, ref non_field)) = registry_sync {
            reg.replace(build_registry_entries(non_field, Some(new_target)));
        }
    };

    let publish = |mutate: &dyn Fn(&mut FieldViewSnapshot)| -> FieldViewSnapshot {
        let snap = {
            let mut g = state.lock().expect("field state poisoned");
            mutate(&mut g);
            g.clone()
        };
        let _ = events_tx.send(snap.clone());
        snap
    };

    loop {
        if upstream.is_none() && tokio::time::Instant::now() >= next_connect_at {
            let ctl = Arc::clone(&daemon_ctl);
            let plist_hint = tokio::task::spawn_blocking(move || ctl.status())
                .await
                .ok()
                .and_then(|st| st.configured_target)
                .and_then(|t| FieldAddress::parse(&t).ok());
            match connect_upstream_slave(endpoint, cfg.pinned_target.as_ref(), plist_hint.as_ref())
                .await
            {
                Ok(joined) => {
                    logged_offline = false;
                    let slots = convert_slots(&joined.slave.snapshot().slots);
                    let place = joined.place.clone();
                    let life = joined.life;
                    let joined_addr = joined.joined_target.clone();
                    let canonical = joined_addr.canonical();
                    info!(
                        "field: auto-joined {} at {} (life {})",
                        canonical, endpoint, life
                    );
                    sync_registry(&canonical, &mut last_registry_target);
                    upstream = Some(joined);
                    publish(&|s| {
                        s.target = canonical.clone();
                        s.scope = joined_addr.scope();
                        s.hub_publishable = joined_addr.is_hub_publishable();
                        s.connected = true;
                        s.place = Some(place.clone());
                        s.life = Some(life);
                        s.slots = slots.clone();
                        s.last_error = None;
                        s.daemon_running = true;
                    });
                }
                Err(err) => {
                    let msg = err.to_string();
                    if !logged_offline {
                        info!("field: waiting for club-field at {} ({})", endpoint, msg);
                        logged_offline = true;
                    }
                    next_connect_at = tokio::time::Instant::now() + cfg.reconnect_interval;
                    publish(&|s| {
                        if let Some(ref hint) = plist_hint {
                            s.target = hint.canonical();
                            s.scope = hint.scope();
                            s.hub_publishable = hint.is_hub_publishable();
                        }
                        s.connected = false;
                        s.place = None;
                        s.life = None;
                        s.last_error = Some(msg.clone());
                    });
                }
            }
        }

        enum Step {
            Cmd(Option<WorkerCmd>),
            UpstreamChanged(bool),
            ReconnectTick,
        }

        let step = if let Some(ref mut up) = upstream {
            tokio::select! {
                cmd = cmd_rx.recv() => Step::Cmd(cmd),
                changed = up.slave.changed() => Step::UpstreamChanged(changed.is_some()),
            }
        } else {
            tokio::select! {
                cmd = cmd_rx.recv() => Step::Cmd(cmd),
                _ = tokio::time::sleep_until(next_connect_at) => Step::ReconnectTick,
            }
        };

        match step {
            Step::ReconnectTick => continue,
            Step::UpstreamChanged(true) => {
                if let Some(ref up) = upstream {
                    let sync_snap = up.slave.snapshot();
                    let slots = convert_slots(&sync_snap.slots);
                    let life = sync_snap.life;
                    publish(&|s| {
                        s.life = Some(life);
                        s.slots = slots.clone();
                    });
                }
            }
            Step::UpstreamChanged(false) => {
                if let Some(up) = upstream.take() {
                    up.slave.leave().await;
                }
                // `field up -d --field '#hq'` 等での再起動時は即座に新しい Field 名を拾い直すため短い間隔で再試行
                next_connect_at = tokio::time::Instant::now() + Duration::from_millis(250);
                publish(&|s| {
                    s.connected = false;
                    s.place = None;
                    s.life = None;
                    s.slots.clear();
                    s.last_error = Some("club-field stopped or restarted".into());
                });
            }
            Step::Cmd(None) => {
                if let Some(up) = upstream.take() {
                    up.slave.leave().await;
                }
                break;
            }
            Step::Cmd(Some(cmd)) => match cmd {
                WorkerCmd::Shutdown { reply } => {
                    if let Some(up) = upstream.take() {
                        up.slave.leave().await;
                    }
                    let _ = reply.send(());
                    break;
                }
                WorkerCmd::SetSlot { slot, value, reply } => {
                    let Some(ref up) = upstream else {
                        let _ = reply.send(Err("field is not connected".into()));
                        continue;
                    };
                    match up.slave.set(&slot, value).await {
                        Ok(_) => {
                            let sync_snap = up.slave.snapshot();
                            let slots = convert_slots(&sync_snap.slots);
                            let life = sync_snap.life;
                            let snap = publish(&|s| {
                                s.life = Some(life);
                                s.slots = slots.clone();
                                s.last_error = None;
                            });
                            let _ = reply.send(Ok(snap));
                        }
                        Err(err) => {
                            let _ = reply.send(Err(err.to_string()));
                        }
                    }
                }
                WorkerCmd::RefreshAfterDaemon {
                    daemon,
                    immediate_reconnect,
                    reply,
                } => {
                    let plist_hint = daemon
                        .configured_target
                        .as_deref()
                        .and_then(|t| FieldAddress::parse(t).ok());
                    if !daemon.running
                        && let Some(up) = upstream.take()
                    {
                        up.slave.leave().await;
                    }
                    if immediate_reconnect && upstream.is_none() {
                        if let Ok(joined) = connect_upstream_slave(
                            endpoint,
                            cfg.pinned_target.as_ref(),
                            plist_hint.as_ref(),
                        )
                        .await
                        {
                            logged_offline = false;
                            let slots = convert_slots(&joined.slave.snapshot().slots);
                            let place = joined.place.clone();
                            let life = joined.life;
                            let joined_addr = joined.joined_target.clone();
                            let canonical = joined_addr.canonical();
                            sync_registry(&canonical, &mut last_registry_target);
                            upstream = Some(joined);
                            let snap = publish(&|s| {
                                s.target = canonical.clone();
                                s.scope = joined_addr.scope();
                                s.hub_publishable = joined_addr.is_hub_publishable();
                                s.daemon_installed = daemon.installed;
                                s.daemon_running = true;
                                s.connected = true;
                                s.place = Some(place.clone());
                                s.life = Some(life);
                                s.slots = slots.clone();
                                s.last_error = None;
                            });
                            let _ = reply.send(snap);
                            continue;
                        }
                        next_connect_at = tokio::time::Instant::now();
                    }
                    let is_conn = upstream.is_some();
                    let snap = publish(&|s| {
                        s.daemon_installed = daemon.installed;
                        s.daemon_running = daemon.running;
                        if !is_conn {
                            if let Some(ref hint) = plist_hint {
                                s.target = hint.canonical();
                                s.scope = hint.scope();
                                s.hub_publishable = hint.is_hub_publishable();
                            }
                            s.connected = false;
                            s.place = None;
                            s.life = None;
                            s.slots.clear();
                        }
                    });
                    let _ = reply.send(snap);
                }
            },
        }
    }
}

// ───────────────────────── QUIC Channel Handler (`field`) ─────────────────────────

pub async fn serve_field(
    hub: Arc<FieldHub>,
    channel: Arc<UnisonChannel>,
) -> Result<(), NetworkError> {
    let mut rx = hub.subscribe();
    let sender = Arc::clone(&channel);
    let pusher = tokio::spawn(async move {
        loop {
            match rx.recv().await {
                Ok(snap) => {
                    let ev = json!({
                        "kind": "state_changed",
                        "snapshot": snap,
                    });
                    if sender.send_event("FieldEvent", &ev).await.is_err() {
                        break;
                    }
                }
                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                Err(broadcast::error::RecvError::Closed) => break,
            }
        }
    });

    let result = loop {
        match channel.recv().await {
            Ok(msg) if msg.msg_type == MessageType::Request => {
                let payload = msg.payload_as_value().unwrap_or_default();
                let resp = match msg.method.as_str() {
                    "GetState" => {
                        json!({
                            "snapshot": hub.snapshot(),
                        })
                    }
                    "SetSlot" => {
                        let slot = payload.get("slot").and_then(Value::as_str).unwrap_or("");
                        let value = payload.get("value").cloned().unwrap_or(Value::Null);
                        match hub.set_slot(slot, value).await {
                            Ok(snap) => json!({ "ok": true, "snapshot": snap }),
                            Err(err) => json!({
                                "ok": false,
                                "error": err,
                                "snapshot": hub.snapshot(),
                            }),
                        }
                    }
                    "ControlDaemon" => {
                        let action = payload.get("action").and_then(Value::as_str).unwrap_or("");
                        match hub.control_daemon(action).await {
                            Ok(snap) => json!({ "ok": true, "snapshot": snap }),
                            Err(err) => json!({
                                "ok": false,
                                "error": err,
                                "snapshot": hub.snapshot(),
                            }),
                        }
                    }
                    other => {
                        warn!("field: unknown request {other}");
                        json!({
                            "ok": false,
                            "error": format!("unknown method: {other}"),
                            "snapshot": hub.snapshot(),
                        })
                    }
                };
                if let Err(e) = channel.send_response(msg.id, &msg.method, &resp).await {
                    break Err(e);
                }
            }
            Ok(_) => continue,
            Err(e) if e.is_normal_close() => break Ok(()),
            Err(e) => break Err(e),
        }
    };

    pusher.abort();
    result
}
