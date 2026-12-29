//! `field` channel の統合テスト — `club-field` `presence.List` 自動検出（`#hq` 追従）・`Registry` 動的更新・`SetSlot`・`ControlDaemon`
//! Spec: docs/spec/06-club-field-cockpit.md / Design: docs/design/08-club-field-cockpit.md

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use lnx_server::config::ServerConfig;
use lnx_server::console::ConsoleHub;
use lnx_server::field_hub::{
    DaemonAction, DaemonControlStatus, FieldAddress, FieldDaemonController, FieldHub,
    FieldHubConfig, FieldScope, build_registry_entries, extract_plist_field_targets,
    select_preferred_listed_field,
};
use lnx_server::registry::Registry;
use lnx_server::serve;
use serde_json::{Value, json};
use unison::ProtocolServer;
use unison::network::quic::QuicClient;
use unison::network::{MessageType, ProtocolClient, UnisonChannel};
use unison::sync::{Origin, SetReply, into_set_reply, parse_set_request, spawn_feed};

const FIELD_KDL: &str = r#"
protocol "field" version="0.1.0" {
    namespace "club.chronista.field"
    channel "presence" from="client" lifetime="persistent" {
        request "List" {
            returns "ListReply" {
                field "fields" type="json" required=#true
            }
        }
        request "Join" {
            field "owner" type="string" required=#true
            field "name" type="string" required=#true
            returns "JoinReply" {
                field "owner" type="string"
                field "name" type="string"
                field "place" type="string"
                field "life" type="int"
                field "slots" type="json"
                field "error" type="string"
            }
        }
        request "Set" {
            field "slot" type="string" required=#true
            field "value" type="json" required=#true
            returns "SetReply" {
                field "life" type="int"
                field "slot" type="string"
                field "rev" type="int"
                field "value" type="json"
                field "error" type="string"
            }
        }
    }
    channel "feed" from="server" lifetime="persistent" {
        event "Update" {
            field "life" type="int" required=#true
            field "slot" type="string" required=#true
            field "rev" type="int" required=#true
            field "value" type="json" required=#true
        }
    }
}
"#;

/// テスト用のインメモリ `club-field` 互換 QUIC Origin サーバ（`presence.List` 対応、実マシンの `[::1]:7879` に触れない）
struct MiniFieldOrigin {
    origin: Arc<Mutex<Origin>>,
    handle: unison::network::server::ServerHandle,
}

impl MiniFieldOrigin {
    async fn start(expected_owner: &str, expected_name: &str, life: u64) -> Self {
        let origin = Arc::new(Mutex::new(Origin::new(life)));
        let server = ProtocolServer::with_identity("field", "0.1.0", "club.chronista.field");
        server.enable_discovery(FIELD_KDL).await.unwrap();

        let origin_ref = Arc::clone(&origin);
        let owner = expected_owner.to_string();
        let name = expected_name.to_string();

        server
            .register_channel("presence", move |ctx, stream| {
                let origin = Arc::clone(&origin_ref);
                let owner = owner.clone();
                let name = name.clone();
                async move {
                    let channel = Arc::new(UnisonChannel::new(stream));
                    let mut forwarder: Option<tokio::task::JoinHandle<()>> = None;
                    loop {
                        let msg = match channel.recv().await {
                            Ok(m) if m.msg_type == MessageType::Request => m,
                            Ok(_) => continue,
                            Err(_) => break,
                        };
                        match msg.method.as_str() {
                            "List" => {
                                let reply = json!({
                                    "fields": [{ "owner": owner, "name": name }]
                                });
                                let _ = channel.send_response(msg.id, &msg.method, &reply).await;
                            }
                            "Join" => {
                                let req = msg.payload_as_value().unwrap_or_default();
                                let req_owner =
                                    req.get("owner").and_then(Value::as_str).unwrap_or("");
                                let req_name =
                                    req.get("name").and_then(Value::as_str).unwrap_or("");
                                if req_owner != owner || req_name != name {
                                    let _ = channel
                                        .send_response(
                                            msg.id,
                                            &msg.method,
                                            &json!({ "error": "no_such_field" }),
                                        )
                                        .await;
                                    continue;
                                }
                                let (snap, sub) = origin.lock().unwrap().subscribe();
                                let feed_stream = ctx.open_server_stream("feed").await.unwrap();
                                forwarder = Some(spawn_feed(sub, feed_stream, channel.clone()));
                                let reply = json!({
                                    "owner": owner,
                                    "name": name,
                                    "place": "local",
                                    "life": snap.life,
                                    "slots": snap.slots,
                                });
                                let _ = channel.send_response(msg.id, &msg.method, &reply).await;
                            }
                            "Set" => {
                                let reply = match parse_set_request(&msg) {
                                    Ok(req) => {
                                        let confirmed = origin
                                            .lock()
                                            .unwrap()
                                            .set_bytes(&req.slot, req.payload);
                                        into_set_reply(confirmed)
                                    }
                                    Err(reason) => SetReply::Refused {
                                        error: reason.into(),
                                    },
                                };
                                let _ = channel.send_response(msg.id, &msg.method, &reply).await;
                            }
                            _ => {}
                        }
                    }
                    if let Some(f) = forwarder {
                        f.abort();
                    }
                    Ok(())
                }
            })
            .await;

        let handle = Arc::new(server).listener("[::1]:0").spawn().await.unwrap();
        Self { origin, handle }
    }

    fn addr(&self) -> SocketAddr {
        self.handle.local_addr()
    }

    fn set_origin(&self, slot: &str, val: Value) {
        self.origin.lock().unwrap().set(slot, val).unwrap();
    }

    async fn shutdown(self) {
        let _ = self.handle.shutdown().await;
    }
}

struct FakeDaemonCtl {
    running: Mutex<bool>,
    configured_target: Option<String>,
}

impl FakeDaemonCtl {
    fn new(initial_running: bool, configured_target: Option<&str>) -> Self {
        Self {
            running: Mutex::new(initial_running),
            configured_target: configured_target.map(str::to_string),
        }
    }
}

impl FieldDaemonController for FakeDaemonCtl {
    fn status(&self) -> DaemonControlStatus {
        DaemonControlStatus {
            installed: true,
            running: *self.running.lock().unwrap(),
            configured_target: self.configured_target.clone(),
            detail: Some("fake-daemon".into()),
        }
    }

    fn control(&self, action: DaemonAction) -> Result<DaemonControlStatus, String> {
        let mut r = self.running.lock().unwrap();
        match action {
            DaemonAction::Up => *r = true,
            DaemonAction::Down => *r = false,
            DaemonAction::Status => {}
        }
        Ok(DaemonControlStatus {
            installed: true,
            running: *r,
            configured_target: self.configured_target.clone(),
            detail: Some("fake-daemon".into()),
        })
    }
}

#[test]
fn four_tier_field_address_plist_parser_and_list_preference_work() {
    let hq = FieldAddress::parse("#hq").unwrap();
    assert_eq!(hq.canonical(), "#hq");
    assert_eq!(hq.scope(), FieldScope::Loopback);
    assert!(!hq.is_hub_publishable());

    let lan = FieldAddress::parse("@mito-mba.local#hq").unwrap();
    assert_eq!(lan.scope(), FieldScope::Lan);
    assert!(!lan.is_hub_publishable());

    let shared = FieldAddress::parse("@mako#hq").unwrap();
    assert_eq!(shared.scope(), FieldScope::HubShared);
    assert!(shared.is_hub_publishable());

    let world = FieldAddress::parse("@world#field").unwrap();
    assert_eq!(world.scope(), FieldScope::HubPublic);
    assert!(world.is_hub_publishable());

    // LaunchAgent plist --field extraction preserves all `--field` targets and prefers local owner==""
    let sample_plist = r#"
        <array>
            <string>/Users/makomac/.local/share/club-field/bin/field</string>
            <string>up</string>
            <string>--field</string>
            <string>@anycreative#hq</string>
            <string>--field</string>
            <string>#hq</string>
        </array>
    "#;
    let extracted: Vec<FieldAddress> = extract_plist_field_targets(sample_plist)
        .iter()
        .filter_map(|t| FieldAddress::parse(t).ok())
        .collect();
    assert_eq!(extracted.len(), 2);
    assert_eq!(
        select_preferred_listed_field(&extracted)
            .unwrap()
            .canonical(),
        "#hq"
    );

    // presence.List prefers local owner=="" field when multiple fields are hosted
    let listed = vec![
        FieldAddress::parse("@anycreative#hq").unwrap(),
        FieldAddress::parse("#hq").unwrap(),
    ];
    assert_eq!(
        select_preferred_listed_field(&listed).unwrap().canonical(),
        "#hq"
    );
}

#[tokio::test]
async fn field_hub_auto_discovers_hq_from_presence_list_updates_registry_and_relays_ssot() {
    // club-field hosts `#hq` (NOT `#studio`)!
    let origin = MiniFieldOrigin::start("", "hq", 77).await;
    origin.set_origin(
        "sound.guitar",
        json!({ "level": 0.5, "peak": 0.7, "muted": false, "voices": 2, "active": "Strat" }),
    );
    origin.set_origin(".pulse", json!({ "bpm": 120.0, "playing": true }));
    origin.set_origin("vision.camera", json!({ "rig": "wide" }));

    let daemon_ctl = Arc::new(FakeDaemonCtl::new(true, None));
    let registry = Registry::new(build_registry_entries(&[], None));
    assert_eq!(registry.snapshot()["servers"][0]["name"], "field");

    let field_hub = FieldHub::start(
        FieldHubConfig {
            pinned_target: None, // Zero hardcoding: must auto-discover `#hq` via presence.List!
            endpoint: origin.addr(),
            reconnect_interval: Duration::from_millis(80),
        },
        daemon_ctl,
        Some((registry.clone(), Vec::new())),
    );

    let cfg = ServerConfig {
        name: "lnx-mito-mba".into(),
        servers: Vec::new(),
    };
    let token = lnx_server::identity::PairingToken::generate().unwrap();
    let server = serve::build_with_console_and_field(
        cfg,
        registry.clone(),
        ConsoleHub::in_memory(),
        Arc::clone(&field_hub),
        std::time::Instant::now(),
        &token,
    )
    .await
    .unwrap();
    let handle = Arc::new(server).listener("[::1]:0").spawn().await.unwrap();
    let lnx_addr = handle.local_addr();

    let client = ProtocolClient::new(QuicClient::insecure_localhost().unwrap());
    client
        .connect_with_credential(&lnx_addr.to_string(), token.expose().as_bytes())
        .await
        .unwrap();
    let field_ch = client.open_channel("field").await.unwrap();
    let reg_ch = client.open_channel("registry").await.unwrap();

    // Wait until FieldHub auto-discovers and joins `#hq`
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    let initial_snap = loop {
        let res: Value = field_ch.request("GetState", &json!({})).await.unwrap();
        if res["snapshot"]["connected"] == true {
            break res["snapshot"].clone();
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for FieldHub auto-discovery connection: {res}"
        );
        tokio::time::sleep(Duration::from_millis(30)).await;
    };

    assert_eq!(initial_snap["target"], "#hq");
    assert_eq!(initial_snap["scope"], "loopback");
    assert_eq!(initial_snap["life"], 77);
    assert_eq!(
        initial_snap["slots"]["sound.guitar"]["value"]["active"],
        "Strat"
    );

    // Registry entry name dynamically updated to `#hq`!
    let reg_list: Value = reg_ch.request("List", &json!({})).await.unwrap();
    assert_eq!(reg_list["servers"][0]["id"], "club.field");
    assert_eq!(reg_list["servers"][0]["name"], "#hq");

    // SetSlot commits to `#hq`
    let set_reply: Value = field_ch
        .request(
            "SetSlot",
            &json!({
                "slot": ".cue",
                "value": { "seq": 1, "kind": "drop", "label": "lnx" }
            }),
        )
        .await
        .unwrap();
    assert_eq!(set_reply["ok"], true);
    assert_eq!(set_reply["snapshot"]["slots"][".cue"]["rev"], 1);

    // Origin update streams via FieldEvent
    origin.set_origin("vision.camera", json!({ "rig": "orbit" }));
    let pushed = tokio::time::timeout(Duration::from_secs(3), async {
        loop {
            let msg = field_ch.recv().await.unwrap();
            if msg.msg_type == MessageType::Event && msg.method == "FieldEvent" {
                let payload = msg.payload_as_value().unwrap();
                if payload["snapshot"]["slots"]["vision.camera"]["value"]["rig"] == "orbit" {
                    break payload["snapshot"].clone();
                }
            }
        }
    })
    .await
    .expect("timed out waiting for FieldEvent push");
    assert_eq!(pushed["slots"]["vision.camera"]["rev"], 2);

    // ControlDaemon ("down" -> "up") works cleanly
    let down_reply: Value = field_ch
        .request("ControlDaemon", &json!({ "action": "down" }))
        .await
        .unwrap();
    assert_eq!(down_reply["ok"], true);
    assert_eq!(down_reply["snapshot"]["daemon_running"], false);

    let up_reply: Value = field_ch
        .request("ControlDaemon", &json!({ "action": "up" }))
        .await
        .unwrap();
    assert_eq!(up_reply["ok"], true);
    assert_eq!(up_reply["snapshot"]["daemon_running"], true);

    let _ = client.disconnect().await;
    field_hub.shutdown().await;
    handle.shutdown().await.unwrap();
    origin.shutdown().await;
}
