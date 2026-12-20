//! `FieldHub` — `club-field` (`[::1]:7879`) への 4 段階アドレス管理・`unison::sync` Slave 中継・常駐制御
//! Spec: docs/spec/06-club-field-cockpit.md / Design: docs/design/08-club-field-cockpit.md
//! Action: mem_1CiBoJfWAz2HpqqSsT4zsL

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

pub const DEFAULT_FIELD_TARGET: &str = "#studio";
pub const DEFAULT_FIELD_ENDPOINT: &str = "[::1]:7879";
pub const DEFAULT_FIELD_PORT: u16 = 7879;

const FIELD_PRESENCE_CHANNEL: &str = "presence";
const FIELD_FEED_CHANNEL: &str = "feed";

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
    pub fn default_studio() -> Self {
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

    pub fn canonical(&self) -> String {
        if self.owner.is_empty() {
            format!("#{}", self.name)
        } else {
            format!("@{}#{}", self.owner, self.name)
        }
    }

    /// Chronista Hub の `handle-pattern` (`^[a-z0-9][a-z0-9-]{0,30}$`) に合致するか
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

    /// スタジオ LAN 招待用の `@<host>.local#<name>` 候補アドレスを導出する
    pub fn lan_invite_address(&self, host_label: Option<&str>) -> String {
        if self.scope() == FieldScope::Lan && self.owner.to_ascii_lowercase().ends_with(".local") {
            return self.canonical();
        }
        let slug = sanitize_host_slug(host_label).unwrap_or_else(|| "mac".into());
        format!("@{slug}.local#{}", self.name)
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

fn sanitize_host_slug(host: Option<&str>) -> Option<String> {
    let raw = host?.trim();
    let first = raw.split('.').next().unwrap_or("");
    let stripped = first.strip_prefix("lnx-").unwrap_or(first);
    let mut slug = String::new();
    for c in stripped.chars().map(|c| c.to_ascii_lowercase()) {
        if c.is_ascii_alphanumeric() {
            slug.push(c);
        } else if !slug.ends_with('-') && !slug.is_empty() {
            slug.push('-');
        }
    }
    let trimmed = slug.trim_matches('-').to_string();
    (!trimmed.is_empty()).then_some(trimmed)
}

/// `lnx-server.toml` の `servers` から旧設定を除外し、中立な `club.field` (`#studio`) を露出する（REQ-FIELD-002）
pub fn effective_registry_servers(configured: &[ServerEntry]) -> Vec<ServerEntry> {
    let mut out: Vec<ServerEntry> = configured
        .iter()
        .filter(|entry| entry.kind != "field")
        .cloned()
        .collect();

    let field_entry = configured
        .iter()
        .find(|entry| entry.kind == "field" && FieldAddress::parse(&entry.name).is_ok())
        .cloned()
        .unwrap_or_else(|| ServerEntry {
            id: "club.field".into(),
            name: DEFAULT_FIELD_TARGET.into(),
            kind: "field".into(),
            host: "localhost".into(),
            port: DEFAULT_FIELD_PORT,
        });
    out.insert(0, field_entry);
    out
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
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

pub trait FieldDaemonController: Send + Sync + 'static {
    fn status(&self) -> DaemonControlStatus;
    fn control(&self, action: DaemonAction) -> Result<DaemonControlStatus, String>;
}

/// 実環境の `~/.local/share/club-field/bin/field` を呼ぶ実装（App Sandbox コンテナ HOME も考慮）
pub struct LocalFieldDaemonController {
    bin_path: PathBuf,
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
        }
    }

    fn run_ps(&self) -> DaemonControlStatus {
        if !self.bin_path.is_file() {
            return DaemonControlStatus {
                installed: false,
                running: false,
                detail: None,
            };
        }
        match Command::new(&self.bin_path).arg("ps").output() {
            Ok(out) => {
                let text = String::from_utf8_lossy(&out.stdout).trim().to_string();
                let running = text.contains("field: running") || text.contains("launchd: running");
                DaemonControlStatus {
                    installed: true,
                    running,
                    detail: (!text.is_empty()).then_some(text),
                }
            }
            Err(err) => DaemonControlStatus {
                installed: true,
                running: false,
                detail: Some(err.to_string()),
            },
        }
    }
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
        let args: &[&str] = match action {
            DaemonAction::Up => &["up", "-d"],
            DaemonAction::Down => &["down"],
            DaemonAction::Status => &["ps"],
        };
        let out = Command::new(&self.bin_path)
            .args(args)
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

// ───────────────────────── Wire Snapshot & Upstream Slave ─────────────────────────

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
    pub lan_invite_address: String,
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
    pub initial_target: FieldAddress,
    pub endpoint: SocketAddr,
    pub host_label: Option<String>,
    pub reconnect_interval: Duration,
}

impl Default for FieldHubConfig {
    fn default() -> Self {
        Self {
            initial_target: FieldAddress::default_studio(),
            endpoint: DEFAULT_FIELD_ENDPOINT
                .parse()
                .expect("valid default field endpoint"),
            host_label: None,
            reconnect_interval: Duration::from_secs(5),
        }
    }
}

#[derive(Deserialize)]
struct WireJoinReply {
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
    place: String,
    life: u64,
    slave: ConnectedSlave,
}

async fn connect_upstream_slave(
    addr: SocketAddr,
    target: &FieldAddress,
) -> Result<JoinedFieldUpstream, JoinError> {
    if !addr.ip().is_loopback() {
        return Err(JoinError::Refused(
            "non-loopback club-field endpoint requires pinned TLS (Step 2)".into(),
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
        let reply: WireJoinReply = presence
            .request(
                JOIN,
                &json!({
                    "owner": target.owner,
                    "name": target.name,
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
        let place = reply.place.unwrap_or_else(|| "local".into());
        let slots = reply.slots.unwrap_or_default();
        let feed_stream = feed_acceptor.wait(FEED_PATIENCE).await?;
        Ok((place, life, slots, presence, feed_stream))
    }
    .await;

    match entered {
        Ok((place, life, slots, presence, feed_stream)) => {
            let sync_snap = SyncSnap { life, slots };
            let slave = ConnectedSlave::attach(sync_snap, presence, feed_stream, client);
            Ok(JoinedFieldUpstream { place, life, slave })
        }
        Err(err) => {
            // やってはいけない 1: 途中失敗時は必ず disconnect() して背景リソースを解放する
            let _ = client.disconnect().await;
            Err(err)
        }
    }
}

enum WorkerCmd {
    SwitchTarget {
        target: FieldAddress,
        endpoint: Option<SocketAddr>,
        reply: oneshot::Sender<Result<FieldViewSnapshot, String>>,
    },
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
        // インメモリ試験時は存在しないエフェメラル loopback アドレスにして実機 :7879 に触れない
        let cfg = FieldHubConfig {
            initial_target: FieldAddress::default_studio(),
            endpoint: "[::1]:9".parse().unwrap(),
            host_label: Some("test-mac".into()),
            reconnect_interval: Duration::from_secs(60),
        };
        Self::start(cfg, Arc::new(NoopFieldDaemonController))
    }

    pub fn start(cfg: FieldHubConfig, daemon_ctl: Arc<dyn FieldDaemonController>) -> Arc<Self> {
        let initial_daemon = daemon_ctl.status();
        let initial_snap = FieldViewSnapshot {
            target: cfg.initial_target.canonical(),
            scope: cfg.initial_target.scope(),
            hub_publishable: cfg.initial_target.is_hub_publishable(),
            endpoint: cfg.endpoint.to_string(),
            lan_invite_address: cfg
                .initial_target
                .lan_invite_address(cfg.host_label.as_deref()),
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
            daemon_ctl,
        });

        tokio::spawn(run_field_worker(cfg, state, events_tx, cmd_rx));
        hub
    }

    pub fn snapshot(&self) -> FieldViewSnapshot {
        self.state.lock().expect("field state poisoned").clone()
    }

    pub fn subscribe(&self) -> broadcast::Receiver<FieldViewSnapshot> {
        self.events_tx.subscribe()
    }

    pub async fn switch_target(
        &self,
        raw_target: &str,
        raw_endpoint: Option<&str>,
    ) -> Result<FieldViewSnapshot, String> {
        let target = FieldAddress::parse(raw_target.trim()).map_err(|e| e.to_string())?;
        let endpoint = match raw_endpoint.map(str::trim).filter(|s| !s.is_empty()) {
            Some(ep) => {
                let parsed: SocketAddr = ep
                    .parse()
                    .map_err(|e| format!("invalid field socket endpoint {ep:?}: {e}"))?;
                if !parsed.ip().is_loopback() {
                    return Err(
                        "non-loopback club-field endpoint is not permitted without pinned TLS"
                            .into(),
                    );
                }
                Some(parsed)
            }
            None => None,
        };
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(WorkerCmd::SwitchTarget {
                target,
                endpoint,
                reply: tx,
            })
            .await
            .map_err(|_| "FieldHub worker stopped".to_string())?;
        rx.await
            .map_err(|_| "FieldHub worker dropped reply".to_string())?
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
    state: Arc<Mutex<FieldViewSnapshot>>,
    events_tx: broadcast::Sender<FieldViewSnapshot>,
    mut cmd_rx: mpsc::Receiver<WorkerCmd>,
) {
    let mut target = cfg.initial_target;
    let mut endpoint = cfg.endpoint;
    let host_label = cfg.host_label;
    let mut upstream: Option<JoinedFieldUpstream> = None;
    let mut logged_offline = false;
    let mut next_connect_at = tokio::time::Instant::now();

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
            match connect_upstream_slave(endpoint, &target).await {
                Ok(joined) => {
                    logged_offline = false;
                    let slots = convert_slots(&joined.slave.snapshot().slots);
                    let place = joined.place.clone();
                    let life = joined.life;
                    info!(
                        "field: connected to {} at {} (life {})",
                        target, endpoint, life
                    );
                    upstream = Some(joined);
                    publish(&|s| {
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
                        info!("field: waiting for {} at {} ({})", target, endpoint, msg);
                        logged_offline = true;
                    }
                    next_connect_at = tokio::time::Instant::now() + cfg.reconnect_interval;
                    publish(&|s| {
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
                next_connect_at = tokio::time::Instant::now() + cfg.reconnect_interval;
                publish(&|s| {
                    s.connected = false;
                    s.place = None;
                    s.life = None;
                    s.slots.clear();
                    s.last_error = Some("club-field stopped or disconnected".into());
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
                WorkerCmd::SwitchTarget {
                    target: new_target,
                    endpoint: new_ep,
                    reply,
                } => {
                    if let Some(up) = upstream.take() {
                        up.slave.leave().await;
                    }
                    target = new_target;
                    if let Some(ep) = new_ep {
                        endpoint = ep;
                    }
                    let invite = target.lan_invite_address(host_label.as_deref());
                    let connect_res = connect_upstream_slave(endpoint, &target).await;
                    let snap = match connect_res {
                        Ok(joined) => {
                            logged_offline = false;
                            let slots = convert_slots(&joined.slave.snapshot().slots);
                            let place = joined.place.clone();
                            let life = joined.life;
                            upstream = Some(joined);
                            publish(&|s| {
                                s.target = target.canonical();
                                s.scope = target.scope();
                                s.hub_publishable = target.is_hub_publishable();
                                s.endpoint = endpoint.to_string();
                                s.lan_invite_address = invite.clone();
                                s.connected = true;
                                s.place = Some(place.clone());
                                s.life = Some(life);
                                s.slots = slots.clone();
                                s.last_error = None;
                            })
                        }
                        Err(err) => {
                            next_connect_at = tokio::time::Instant::now() + cfg.reconnect_interval;
                            let msg = err.to_string();
                            publish(&|s| {
                                s.target = target.canonical();
                                s.scope = target.scope();
                                s.hub_publishable = target.is_hub_publishable();
                                s.endpoint = endpoint.to_string();
                                s.lan_invite_address = invite.clone();
                                s.connected = false;
                                s.place = None;
                                s.life = None;
                                s.slots.clear();
                                s.last_error = Some(msg.clone());
                            })
                        }
                    };
                    let _ = reply.send(Ok(snap));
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
                    if !daemon.running
                        && let Some(up) = upstream.take()
                    {
                        up.slave.leave().await;
                    }
                    if immediate_reconnect && upstream.is_none() {
                        if let Ok(joined) = connect_upstream_slave(endpoint, &target).await {
                            logged_offline = false;
                            let slots = convert_slots(&joined.slave.snapshot().slots);
                            let place = joined.place.clone();
                            let life = joined.life;
                            upstream = Some(joined);
                            let snap = publish(&|s| {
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
                    "SwitchTarget" => {
                        let target = payload.get("target").and_then(Value::as_str).unwrap_or("");
                        let endpoint = payload.get("endpoint").and_then(Value::as_str);
                        match hub.switch_target(target, endpoint).await {
                            Ok(snap) if snap.connected => json!({ "ok": true, "snapshot": snap }),
                            Ok(snap) => {
                                let err = snap
                                    .last_error
                                    .clone()
                                    .unwrap_or_else(|| "field is not reachable".into());
                                json!({
                                    "ok": false,
                                    "error": err,
                                    "snapshot": snap,
                                })
                            }
                            Err(err) => json!({
                                "ok": false,
                                "error": err,
                                "snapshot": hub.snapshot(),
                            }),
                        }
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
