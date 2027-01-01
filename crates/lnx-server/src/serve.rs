//! channel の応対 — session（名乗りと心拍）と registry（一覧と変化）
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::json;
use tokio::task::JoinHandle;
use tracing::{info, warn};
use unison::network::channel::UnisonChannel;
use unison::network::context::{ConnectionContext, Principal};
use unison::network::{MessageType, NetworkError, ProtocolServer};

use crate::config::ServerConfig;
use crate::console::{ConsoleHub, serve_console};
use crate::field_hub::{FieldHub, serve_field};
use crate::heartbeat::{self, Heartbeat};
use crate::identity::{PairingToken, ServerIdentity, pairing_url};
use crate::registry::Registry;
use crate::{LNX_KDL, LNX_LOCAL_KDL};

pub const VERSION: &str = env!("CARGO_PKG_VERSION");
pub const NAMESPACE: &str = "club.chronista.lnx";

/// 設定から ProtocolServer を組む（registry は設定の一覧で初期化）
pub async fn build(
    cfg: ServerConfig,
    token: &PairingToken,
) -> Result<ProtocolServer, NetworkError> {
    let registry = Registry::new(cfg.servers.clone());
    build_with(cfg, registry, Instant::now(), token).await
}

/// registry と起動時刻を外から渡す版（差し替えや試験用）
pub async fn build_with(
    cfg: ServerConfig,
    registry: Registry,
    started: Instant,
    token: &PairingToken,
) -> Result<ProtocolServer, NetworkError> {
    build_with_console(cfg, registry, ConsoleHub::in_memory(), started, token).await
}

/// console hub も外から渡す版（実機 MIDI ミラーや統合テストと共有するため）
pub async fn build_with_console(
    cfg: ServerConfig,
    registry: Registry,
    console: Arc<ConsoleHub>,
    started: Instant,
    token: &PairingToken,
) -> Result<ProtocolServer, NetworkError> {
    build_with_console_and_field(
        cfg,
        registry,
        console,
        FieldHub::in_memory(),
        started,
        token,
    )
    .await
}

/// console hub と field hub の両方を外から渡す版
pub async fn build_with_console_and_field(
    cfg: ServerConfig,
    registry: Registry,
    console: Arc<ConsoleHub>,
    field: Arc<FieldHub>,
    started: Instant,
    token: &PairingToken,
) -> Result<ProtocolServer, NetworkError> {
    build_with_all(cfg, registry, console, field, None, started, token).await
}

/// console hub / field hub / gear runtime すべてを外から渡す版
pub async fn build_with_all(
    cfg: ServerConfig,
    registry: Registry,
    console: Arc<ConsoleHub>,
    field: Arc<FieldHub>,
    gear_runtime: Option<Arc<Mutex<crate::gear::runtime::Runtime>>>,
    started: Instant,
    token: &PairingToken,
) -> Result<ProtocolServer, NetworkError> {
    let server = ProtocolServer::with_identity(&cfg.name, VERSION, NAMESPACE);
    server.enable_discovery(LNX_KDL).await?;
    let expected = token.clone();
    server
        .enable_auth(move |credential: Vec<u8>| {
            let paired = expected.matches(&credential);
            async move { paired.then(|| Arc::new(PairedClient) as Principal) }
        })
        .await;

    let name = cfg.name.clone();
    register_paired(&server, "session", move |channel| {
        serve_session(name.clone(), started, channel)
    })
    .await;
    register_paired(&server, "registry", move |channel| {
        serve_registry(registry.clone(), channel)
    })
    .await;
    register_paired(&server, "console", move |channel| {
        serve_console(console.clone(), channel)
    })
    .await;
    register_paired(&server, "field", move |channel| {
        serve_field(field.clone(), channel)
    })
    .await;
    register_paired(&server, "rack", move |channel| {
        crate::gear::rack_channel::serve_rack(gear_runtime.clone(), channel)
    })
    .await;

    Ok(server)
}

/// ペアリングトークンを提示した接続の印（`ConnectionContext::principal`）
struct PairedClient;

/// 未認証の channel に理由を返すまで待つ長さ
const REFUSAL_WAIT: Duration = Duration::from_secs(5);

/// LAN の待ち受けに channel を足す。ペアリングトークンを提示した接続だけを `handler` へ渡す。
/// LAN 側の channel は必ずここを通す（`ProtocolServer::register_channel` を直に呼ばない）
async fn register_paired<F, Fut>(server: &ProtocolServer, name: &'static str, handler: F)
where
    F: Fn(Arc<UnisonChannel>) -> Fut + Send + Sync + 'static,
    Fut: Future<Output = Result<(), NetworkError>> + Send + 'static,
{
    let handler = Arc::new(handler);
    server
        .register_channel(name, move |ctx, stream| {
            let handler = Arc::clone(&handler);
            async move {
                let channel = Arc::new(UnisonChannel::new(stream));
                if ctx.principal().await.is_none() {
                    return refuse(name, &ctx, &channel).await;
                }
                handler(channel).await
            }
        })
        .await;
}

/// 未認証の channel を断る。最初の要求にだけ `unauthenticated` を返して閉じる
/// （黙って閉じると、アプリは切断と見分けられず、ペアリングし直しへ案内できない）
async fn refuse(
    name: &str,
    ctx: &ConnectionContext,
    channel: &UnisonChannel,
) -> Result<(), NetworkError> {
    let peer = ctx
        .remote_address()
        .await
        .map_or_else(|| "?".to_string(), |addr| addr.to_string());
    warn!(server = %name, peer = %peer, "auth: rejected unpaired connection");
    if let Ok(Ok(msg)) = tokio::time::timeout(REFUSAL_WAIT, channel.recv()).await
        && msg.msg_type == MessageType::Request
    {
        let error = json!({ "code": "unauthenticated", "message": "pairing token required" });
        channel.send_error(msg.id, &msg.method, &error).await?;
    }
    channel.close().await
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// session — 接続 1 本ぶんの応対。Hello で名乗り、以後は心拍を流す
async fn serve_session(
    name: String,
    started: Instant,
    channel: Arc<UnisonChannel>,
) -> Result<(), NetworkError> {
    let mut ticker: Option<JoinHandle<()>> = None;
    let result = loop {
        match channel.recv().await {
            Ok(msg) if msg.msg_type == MessageType::Request => match msg.method.as_str() {
                "Hello" => {
                    let payload = msg.payload_as_value().unwrap_or_default();
                    let client = payload
                        .get("client")
                        .and_then(|v| v.as_str())
                        .unwrap_or("?");
                    let client_version = payload
                        .get("client_version")
                        .and_then(|v| v.as_str())
                        .unwrap_or("?");
                    info!(
                        client = %client,
                        version = %client_version,
                        "session: client connected"
                    );
                    // 心拍は Hello のあとに始める（多重 Hello は張り直さない）
                    if ticker.is_none() {
                        ticker = Some(spawn_heartbeat(channel.clone(), started));
                    }
                    let welcome = json!({
                        "server_name": name,
                        "server_version": VERSION,
                        "server_time_ms": now_ms(),
                    });
                    if let Err(e) = channel.send_response(msg.id, &msg.method, &welcome).await {
                        break Err(e);
                    }
                }
                other => warn!(method = %other, "session: unknown request"),
            },
            Ok(_) => continue,
            Err(e) if e.is_normal_close() => break Ok(()),
            Err(e) => break Err(e),
        }
    };
    if let Some(t) = ticker.take() {
        t.abort();
    }
    info!("session: closed");
    result
}

/// 1 秒ごとの心拍。最初の 1 拍は即座に（開いた瞬間に脈が見える）
fn spawn_heartbeat(channel: Arc<UnisonChannel>, started: Instant) -> JoinHandle<()> {
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(heartbeat::PERIOD);
        let mut seq: u64 = 0;
        loop {
            interval.tick().await;
            seq += 1;
            let beat = Heartbeat {
                seq,
                uptime: started.elapsed(),
            };
            if channel
                .send_event("Heartbeat", &beat.to_value())
                .await
                .is_err()
            {
                break; // 接続が閉じた
            }
        }
    })
}

/// registry — List で snapshot、変化は RegistryChanged で押し出す
async fn serve_registry(
    registry: Registry,
    channel: Arc<UnisonChannel>,
) -> Result<(), NetworkError> {
    let mut rx = registry.subscribe();
    let sender = channel.clone();
    let pusher = tokio::spawn(async move {
        while rx.changed().await.is_ok() {
            let snapshot = rx.borrow_and_update().clone();
            if sender
                .send_event("RegistryChanged", &snapshot)
                .await
                .is_err()
            {
                break;
            }
        }
    });
    let result = loop {
        match channel.recv().await {
            Ok(msg) if msg.msg_type == MessageType::Request => match msg.method.as_str() {
                "List" => {
                    if let Err(e) = channel
                        .send_response(msg.id, &msg.method, &registry.snapshot())
                        .await
                    {
                        break Err(e);
                    }
                }
                other => warn!(method = %other, "registry: unknown request"),
            },
            Ok(_) => continue,
            Err(e) if e.is_normal_close() => break Ok(()),
            Err(e) => break Err(e),
        }
    };
    pusher.abort();
    result
}

#[allow(dead_code)]
const _: Duration = heartbeat::PERIOD;

/// 手元用のサーバ（pairing channel だけ）。ループバックにだけ bind して使う（`loopback_only`）
pub async fn build_local(name: &str, id: &ServerIdentity) -> Result<ProtocolServer, NetworkError> {
    let server = ProtocolServer::with_identity(name, VERSION, "club.chronista.lnx.local");
    server.enable_discovery(LNX_LOCAL_KDL).await?;
    let url = pairing_url(name, id.cert_der(), id.pairing_token());
    let cert = url.rsplit("cert=").next().unwrap_or_default().to_string();
    let info = json!({ "url": url, "name": name, "cert": cert });
    server
        .register_channel("pairing", move |_ctx, stream| {
            let info = info.clone();
            async move {
                let channel = UnisonChannel::new(stream);
                loop {
                    match channel.recv().await {
                        Ok(msg) if msg.msg_type == MessageType::Request => {
                            match msg.method.as_str() {
                                "Get" => channel.send_response(msg.id, &msg.method, &info).await?,
                                other => warn!(method = %other, "pairing: unknown request"),
                            }
                        }
                        Ok(_) => continue,
                        Err(e) if e.is_normal_close() => return Ok(()),
                        Err(e) => return Err(e),
                    }
                }
            }
        })
        .await;
    Ok(server)
}

/// 手元用の待ち受けアドレスがループバックかを確かめる（LAN に開いてしまわないように）
pub fn loopback_only(addr: &str) -> anyhow::Result<std::net::SocketAddr> {
    let parsed: std::net::SocketAddr = addr
        .parse()
        .map_err(|e| anyhow::anyhow!("{addr} を読めない: {e}"))?;
    if !parsed.ip().is_loopback() {
        anyhow::bail!(
            "手元用の待ち受け {addr} はループバックではない（[::1] か 127.0.0.1 にする）"
        );
    }
    Ok(parsed)
}
