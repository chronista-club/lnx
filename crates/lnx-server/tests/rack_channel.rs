//! ペアリングトークン認証済み `"rack"` チャネルの統合テスト

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use lnx_protocol::wire::{Hello, SetEnabled};
use lnx_protocol::{Broker, PROTOCOL_VERSION};
use lnx_server::config::ServerConfig;
use lnx_server::console::ConsoleHub;
use lnx_server::field_hub::FieldHub;
use lnx_server::gear::runtime::Runtime;
use lnx_server::gear::settings::SettingsStore;
use lnx_server::identity::PairingToken;
use lnx_server::registry::Registry;
use lnx_server::serve;
use serde_json::{Value, json};
use unison::network::quic::QuicClient;
use unison::network::{MessageType, ProtocolClient};

async fn start_fixture() -> (
    tempfile::TempDir,
    Arc<Mutex<Runtime>>,
    PairingToken,
    String,
    unison::network::ServerHandle,
) {
    let dir = tempfile::tempdir().unwrap();
    let mut broker = Broker::new("rack-test-epoch");
    broker.add_gear("roto", "roto", true);
    broker.add_gear("minilab", "minilab", false);
    let mut rt = Runtime::new(broker, SettingsStore::new(dir.path())).unwrap();
    rt.hello(
        "sess-lady",
        &Hello {
            protocol_version: PROTOCOL_VERSION,
            client_id: "ladyland".into(),
            display_name: "Ladyland".into(),
            auth_token: "local".into(),
            native_midi: false,
            initial_enabled_profiles: vec![],
        },
    )
    .unwrap();
    rt.set_enabled(
        "sess-lady",
        &SetEnabled {
            gear_id: "roto".into(),
            enabled: true,
            expected_revision: 0,
            takeover: false,
        },
    )
    .unwrap();
    rt.hello(
        "sess-old",
        &Hello {
            protocol_version: PROTOCOL_VERSION,
            client_id: "darknight".into(),
            display_name: "DarkNight".into(),
            auth_token: "local".into(),
            native_midi: false,
            initial_enabled_profiles: vec![],
        },
    )
    .unwrap();
    rt.disconnect("sess-old");

    let shared_rt = Arc::new(Mutex::new(rt));
    let token = PairingToken::generate().unwrap();
    let server = serve::build_with_all(
        ServerConfig {
            name: "lnx-rack-test".into(),
            servers: Vec::new(),
        },
        Registry::new(Vec::new()),
        ConsoleHub::in_memory(),
        FieldHub::in_memory(),
        Some(Arc::clone(&shared_rt)),
        Instant::now(),
        &token,
    )
    .await
    .unwrap();
    let handle = Arc::new(server).listener("[::1]:0").spawn().await.unwrap();
    let addr = handle.local_addr().to_string();
    (dir, shared_rt, token, addr, handle)
}

#[tokio::test]
async fn rack_channel_syncs_and_mutates_with_conflict_and_quiet_fingerprint() {
    let (_dir, shared_rt, token, addr, handle) = start_fixture().await;

    let client = ProtocolClient::new(QuicClient::insecure_localhost().unwrap());
    client
        .connect_with_credential(&addr, token.expose().as_bytes())
        .await
        .unwrap();
    let ch = client.open_channel("rack").await.unwrap();

    // 1. GetSnapshot returns gears, clients, and rack order
    let initial: Value = ch.request("GetSnapshot", &json!({})).await.unwrap();
    let gears = initial["snapshot"]["gears"].as_array().unwrap();
    assert_eq!(gears.len(), 2);
    let roto = gears
        .iter()
        .find(|g| g["gear_id"] == "roto")
        .expect("roto present");
    let roto_rev = roto["assignment"]["revision"].as_u64().unwrap();
    assert_eq!(roto["assignment"]["client_id"], "ladyland");
    assert_eq!(
        roto["lease"]["token"], "",
        "LAN rack channel must not expose raw lease.token"
    );

    // 2. 無変化時は RackEvent を余計に送信しない（sequence だけの差分は無視）
    let quiet = tokio::time::timeout(Duration::from_millis(650), ch.recv()).await;
    assert!(quiet.is_err(), "no event should be sent when unchanged");

    // 3. 他アプリが使用中の機材へ takeover=false で割当すると conflict を返す
    let conflict: Value = ch
        .request(
            "AssignGear",
            &json!({
                "gear_id": "roto",
                "client_id": "darknight",
                "expected_revision": roto_rev,
                "takeover": false
            }),
        )
        .await
        .unwrap();
    assert_eq!(conflict["ok"], false);
    assert_eq!(conflict["error_code"], "conflict");

    // 4. takeover=true で引き継げる
    let taken: Value = ch
        .request(
            "AssignGear",
            &json!({
                "gear_id": "roto",
                "client_id": "darknight",
                "expected_revision": roto_rev,
                "takeover": true
            }),
        )
        .await
        .unwrap();
    assert_eq!(taken["ok"], true);
    let taken_roto = taken["snapshot"]["gears"]
        .as_array()
        .unwrap()
        .iter()
        .find(|g| g["gear_id"] == "roto")
        .unwrap();
    assert_eq!(taken_roto["assignment"]["client_id"], "darknight");
    assert_eq!(taken_roto["phase"], "releasing");

    // 二段階ハンドオフ完了（旧オーナーの quiesced + drained）
    {
        let mut rt = shared_rt.lock().unwrap();
        let lease = rt.broker.gears["roto"].lease.clone().unwrap();
        rt.broker
            .quiesced("roto", &lease.session_id, &lease.token)
            .unwrap();
        rt.broker.drained("roto").unwrap();
    }

    // 5. SaveRackProfile / SelectRackProfile / ReorderRack
    let saved: Value = ch
        .request("SaveRackProfile", &json!({ "name": "Live" }))
        .await
        .unwrap();
    assert_eq!(saved["ok"], true);
    assert_eq!(saved["snapshot"]["rack"]["active_profile"], "Live");

    let reordered: Value = ch
        .request("ReorderRack", &json!({ "gear_ids": ["minilab", "roto"] }))
        .await
        .unwrap();
    assert_eq!(reordered["ok"], true);
    assert_eq!(
        reordered["snapshot"]["rack"]["order"],
        json!(["minilab", "roto"])
    );

    let selected: Value = ch
        .request("SelectRackProfile", &json!({ "name": "Live" }))
        .await
        .unwrap();
    assert_eq!(selected["ok"], true, "SelectRackProfile failed: {selected}");

    // 6. UpdateGearMeta
    let edited: Value = ch
        .request(
            "UpdateGearMeta",
            &json!({
                "gear_id": "minilab",
                "maker": "Arturia",
                "model": "MiniLab mkII Studio",
                "kind": "keyboard",
                "capabilities": ["keys", "pads", "knobs"]
            }),
        )
        .await
        .unwrap();
    assert_eq!(edited["ok"], true);
    let minilab = edited["snapshot"]["gears"]
        .as_array()
        .unwrap()
        .iter()
        .find(|g| g["gear_id"] == "minilab")
        .unwrap();
    assert_eq!(minilab["model"], "MiniLab mkII Studio");

    // 7. ForgetGear (unplugged) & ForgetClient (offline history)
    let forgot_gear: Value = ch
        .request("ForgetGear", &json!({ "gear_id": "minilab" }))
        .await
        .unwrap();
    assert_eq!(forgot_gear["ok"], true);
    assert_eq!(
        forgot_gear["snapshot"]["gears"].as_array().unwrap().len(),
        1
    );

    let forgot_client: Value = ch
        .request("ForgetClient", &json!({ "client_id": "darknight" }))
        .await
        .unwrap();
    assert_eq!(forgot_client["ok"], true);
    assert!(
        !forgot_client["snapshot"]["clients"]
            .as_array()
            .unwrap()
            .iter()
            .any(|c| c["client_id"] == "darknight")
    );

    // 8. Runtime 側の実変化で RackEvent がプッシュされる
    {
        let mut rt = shared_rt.lock().unwrap();
        rt.broker.add_gear("keystage", "keystage", true);
    }
    let pushed = tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            let msg = ch.recv().await.unwrap();
            if msg.msg_type == MessageType::Event && msg.method == "RackEvent" {
                let payload = msg.payload_as_value().unwrap();
                assert_eq!(payload["kind"], "state_changed");
                break payload["snapshot"].clone();
            }
        }
    })
    .await
    .expect("timed out waiting for RackEvent push");
    assert!(
        pushed["gears"]
            .as_array()
            .unwrap()
            .iter()
            .any(|g| g["gear_id"] == "keystage")
    );

    let _ = client.disconnect().await;
    handle.shutdown().await.unwrap();
}
