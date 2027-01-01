//! LAN の待ち受け（:12730）はペアリングトークンを提示した接続だけに応える（F-06）
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use lnx_server::config::ServerConfig;
use lnx_server::console::ConsoleHub;
use lnx_server::field_hub::FieldHub;
use lnx_server::identity::PairingToken;
use lnx_server::registry::Registry;
use lnx_server::serve;
use serde_json::{Value, json};
use unison::network::ProtocolClient;
use unison::network::quic::QuicClient;

/// 各 channel の要求。未認証ではどれも応えてはならない
fn requests() -> Vec<(&'static str, &'static str, Value)> {
    let edit = json!({ "control_id": "monitor.volume", "mode": "set", "value": -9.0 });
    vec![
        ("session", "Hello", json!({ "client": "test" })),
        ("registry", "List", json!({})),
        ("console", "GetSurface", json!({ "gear_id": "l6max" })),
        (
            "console",
            "ApplyEdits",
            json!({ "gear_id": "l6max", "edits": [edit], "source": "test" }),
        ),
        ("console", "RegisterAgent", json!({ "name": "test" })),
        (
            "console",
            "SubmitAgentPlan",
            json!({ "request_id": "r", "ok": true, "reply": "", "edits": [] }),
        ),
        (
            "console",
            "SubmitCallCheck",
            json!({ "request_id": "r", "ok": true, "addressed": true, "probability": 1.0, "provider": "test" }),
        ),
        ("field", "GetState", json!({})),
        // 上流の field が居ないと返事が遅いので、空の slot 名にする（認証の後なら ok=false ですぐ返る）
        ("field", "SetSlot", json!({ "slot": "", "value": 1 })),
        // 本物の操作が走らないよう、知らない action にする（認証の後なら ok=false で返る）
        ("field", "ControlDaemon", json!({ "action": "noop-test" })),
        ("rack", "GetSnapshot", json!({})),
        (
            "rack",
            "AssignGear",
            json!({ "gear_id": "roto", "expected_revision": 0 }),
        ),
        ("rack", "SelectRackProfile", json!({ "name": "default" })),
    ]
}

struct Fixture {
    addr: String,
    token: PairingToken,
    console: Arc<ConsoleHub>,
    midi: Arc<AtomicUsize>,
    handle: unison::network::ServerHandle,
}

async fn start() -> Fixture {
    let token = PairingToken::generate().unwrap();
    let console = ConsoleHub::in_memory();
    console.set_hardware_status("l6max", true, None);
    let midi = Arc::new(AtomicUsize::new(0));
    let count = Arc::clone(&midi);
    console.set_midi_sink(Arc::new(move |_, _| {
        count.fetch_add(1, Ordering::SeqCst);
    }));
    let server = serve::build_with_console_and_field(
        ServerConfig {
            name: "lnx-auth-test".into(),
            servers: Vec::new(),
        },
        Registry::new(Vec::new()),
        Arc::clone(&console),
        FieldHub::in_memory(),
        Instant::now(),
        &token,
    )
    .await
    .unwrap();
    let handle = Arc::new(server).listener("[::1]:0").spawn().await.unwrap();
    Fixture {
        addr: handle.local_addr().to_string(),
        token,
        console,
        midi,
        handle,
    }
}

async fn connect(f: &Fixture) -> ProtocolClient {
    let client = ProtocolClient::new(QuicClient::insecure_localhost().unwrap());
    client.connect(&f.addr).await.unwrap();
    client
}

async fn ask(
    client: &ProtocolClient,
    channel: &str,
    method: &str,
    payload: &Value,
) -> Result<Value, String> {
    let channel = client
        .open_channel(channel)
        .await
        .map_err(|e| e.to_string())?;
    tokio::time::timeout(Duration::from_secs(3), channel.request(method, payload))
        .await
        .map_err(|_| "応答が無い".to_string())?
        .map_err(|e| format!("{e:?}"))
}

async fn assert_all_refused(f: &Fixture, client: &ProtocolClient) {
    for (channel, method, payload) in requests() {
        let error = ask(client, channel, method, &payload)
            .await
            .expect_err(&format!("{channel}.{method} が未認証で通った"));
        assert!(
            error.contains("unauthenticated"),
            "{channel}.{method}: {error}"
        );
    }
    assert_eq!(f.midi.load(Ordering::SeqCst), 0, "実機へ MIDI を送らない");
    assert!(
        !f.console.snapshot("l6max").unwrap().agent_available,
        "Agent を登録させない"
    );
}

#[tokio::test]
async fn トークンを提示しない接続はどの_channel_も使えない() {
    let f = start().await;
    let client = connect(&f).await;
    assert_all_refused(&f, &client).await;
    f.handle.shutdown().await.unwrap();
}

#[tokio::test]
async fn 違うトークンは断り_その接続も使えない() {
    let f = start().await;
    let secret = f.token.expose().as_bytes();
    let other = PairingToken::generate().unwrap();
    for wrong in [
        &b""[..],
        other.expose().as_bytes(),
        &secret[..secret.len() - 1],
        &[secret, b"x"].concat(),
    ] {
        // 断られても QUIC の接続は残る。その接続で続けて要求してみる
        let client = ProtocolClient::new(QuicClient::insecure_localhost().unwrap());
        assert!(
            client
                .connect_with_credential(&f.addr, wrong)
                .await
                .is_err()
        );
        assert_all_refused(&f, &client).await;
    }
    f.handle.shutdown().await.unwrap();
}

#[tokio::test]
async fn 正しいトークンを提示した接続はすべての_channel_を使える() {
    let f = start().await;
    let client = ProtocolClient::new(QuicClient::insecure_localhost().unwrap());
    client
        .connect_with_credential(&f.addr, f.token.expose().as_bytes())
        .await
        .unwrap();
    for (channel, method, payload) in requests() {
        ask(&client, channel, method, &payload)
            .await
            .unwrap_or_else(|e| panic!("{channel}.{method}: {e}"));
    }
    assert!(f.midi.load(Ordering::SeqCst) > 0);

    // 認証は接続ごと。別の接続には及ばない
    let stranger = connect(&f).await;
    let error = ask(&stranger, "registry", "List", &json!({}))
        .await
        .unwrap_err();
    assert!(error.contains("unauthenticated"), "{error}");
    f.handle.shutdown().await.unwrap();
}

#[tokio::test]
async fn 要求を送らず待つだけの未認証の接続には何も流さず閉じる() {
    let f = start().await;
    let client = connect(&f).await;
    let channel = client.open_channel("registry").await.unwrap();
    let received = tokio::time::timeout(Duration::from_secs(8), channel.recv())
        .await
        .expect("閉じられない");
    assert!(received.is_err(), "event が漏れた: {received:?}");
    f.handle.shutdown().await.unwrap();
}
