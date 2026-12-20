//! `field` channel の統合テスト — 4 段階アドレス・`unison::sync` Slave 中継・双方向 `SetSlot`・`ControlDaemon`
//! Spec: docs/spec/06-club-field-cockpit.md / Design: docs/design/08-club-field-cockpit.md

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use lnx_server::config::{ServerConfig, ServerEntry};
use lnx_server::console::ConsoleHub;
use lnx_server::field_hub::{
    DaemonAction, DaemonControlStatus, FieldAddress, FieldDaemonController, FieldHub,
    FieldHubConfig, FieldScope,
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

/// テスト用のインメモリ `club-field` 互換 QUIC Origin サーバ（実マシンの `[::1]:7879` に触れない）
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
    calls: Mutex<Vec<DaemonAction>>,
}

impl FakeDaemonCtl {
    fn new(initial_running: bool) -> Self {
        Self {
            running: Mutex::new(initial_running),
            calls: Mutex::new(Vec::new()),
        }
    }
}

impl FieldDaemonController for FakeDaemonCtl {
    fn status(&self) -> DaemonControlStatus {
        DaemonControlStatus {
            installed: true,
            running: *self.running.lock().unwrap(),
            detail: Some("fake-daemon".into()),
        }
    }

    fn control(&self, action: DaemonAction) -> Result<DaemonControlStatus, String> {
        self.calls.lock().unwrap().push(action);
        let mut r = self.running.lock().unwrap();
        match action {
            DaemonAction::Up => *r = true,
            DaemonAction::Down => *r = false,
            DaemonAction::Status => {}
        }
        Ok(DaemonControlStatus {
            installed: true,
            running: *r,
            detail: Some("fake-daemon".into()),
        })
    }
}

#[test]
fn four_tier_field_address_parses_scopes_and_guards_hub_leakage() {
    // 1. Loopback (#studio)
    let loopback = FieldAddress::parse("#studio").unwrap();
    assert_eq!(loopback.owner, "");
    assert_eq!(loopback.name, "studio");
    assert_eq!(loopback.canonical(), "#studio");
    assert_eq!(loopback.scope(), FieldScope::Loopback);
    assert!(!loopback.is_hub_publishable());

    // 2. Studio LAN (@mito-mba.local#studio) — never publishable to Hub
    let lan = FieldAddress::parse("@mito-mba.local#studio").unwrap();
    assert_eq!(lan.owner, "mito-mba.local");
    assert_eq!(lan.name, "studio");
    assert_eq!(lan.canonical(), "@mito-mba.local#studio");
    assert_eq!(lan.scope(), FieldScope::Lan);
    assert!(!lan.is_hub_publishable());

    // 3. Hub shared (@mako#studio, @anycreative#anycreative-hq)
    let shared = FieldAddress::parse("@mako#studio").unwrap();
    assert_eq!(shared.scope(), FieldScope::HubShared);
    assert!(shared.is_hub_publishable());

    let org = FieldAddress::parse("@anycreative#anycreative-hq").unwrap();
    assert_eq!(org.scope(), FieldScope::HubShared);
    assert!(org.is_hub_publishable());

    // 4. Hub public (@world#field)
    let world = FieldAddress::parse("@world#field").unwrap();
    assert_eq!(world.scope(), FieldScope::HubPublic);
    assert!(world.is_hub_publishable());

    // Dotted non-.local owner must ALSO never leak to Hub
    let dotted = FieldAddress::parse("@dev.internal#studio").unwrap();
    assert_eq!(dotted.scope(), FieldScope::Lan);
    assert!(!dotted.is_hub_publishable());

    // Invalid grammars rejected (aligned with club-field FieldKey::parse)
    for bad in [
        "",
        "studio",
        "@local",
        "#",
        "@mako#",
        "@#studio",
        "mako#studio",
        "#stu#dio",
        "@@mako#studio",
        "@ma@ko#studio",
        "#st@udio",
        " #studio",
        "#studio ",
    ] {
        assert!(
            FieldAddress::parse(bad).is_err(),
            "expected {bad:?} to be rejected"
        );
    }
}

#[test]
fn effective_registry_servers_exposes_canonical_field_address_only() {
    // Empty config -> auto-exposes neutral `#studio`
    let empty_cfg = ServerConfig::default();
    let auto_entries = lnx_server::field_hub::effective_registry_servers(&empty_cfg.servers);
    assert_eq!(auto_entries.len(), 1);
    assert_eq!(auto_entries[0].id, "club.field");
    assert_eq!(auto_entries[0].name, "#studio");
    assert_eq!(auto_entries[0].kind, "field");
    assert_eq!(auto_entries[0].port, 7879);

    // Non-address field names in stale TOML files are replaced cleanly with `#studio`
    let stale = vec![ServerEntry {
        id: "old.field".into(),
        name: " NonAddressName ".into(),
        kind: "field".into(),
        host: "localhost".into(),
        port: 7879,
    }];
    let cleaned = lnx_server::field_hub::effective_registry_servers(&stale);
    assert_eq!(cleaned.len(), 1);
    assert_eq!(cleaned[0].id, "club.field");
    assert_eq!(cleaned[0].name, "#studio");
}

#[tokio::test]
async fn field_channel_relays_live_origin_updates_commits_set_slot_and_controls_daemon() {
    let origin = MiniFieldOrigin::start("", "studio", 42).await;
    origin.set_origin(".pulse", json!({ "bpm": 124.0, "playing": true }));
    origin.set_origin("camera", json!({ "rig": "wide" }));

    let daemon_ctl = Arc::new(FakeDaemonCtl::new(true));
    let field_hub = FieldHub::start(
        FieldHubConfig {
            initial_target: FieldAddress::parse("#studio").unwrap(),
            endpoint: origin.addr(),
            host_label: Some("mito-mba".into()),
            reconnect_interval: Duration::from_millis(80),
        },
        daemon_ctl.clone(),
    );

    let cfg = ServerConfig {
        name: "lnx-mito-mba".into(),
        servers: Vec::new(),
    };
    let registry = Registry::new(lnx_server::field_hub::effective_registry_servers(
        &cfg.servers,
    ));
    let server = serve::build_with_console_and_field(
        cfg,
        registry,
        ConsoleHub::in_memory(),
        Arc::clone(&field_hub),
        std::time::Instant::now(),
    )
    .await
    .unwrap();
    let handle = Arc::new(server).listener("[::1]:0").spawn().await.unwrap();
    let lnx_addr = handle.local_addr();

    let client = ProtocolClient::new(QuicClient::insecure_localhost().unwrap());
    client.connect(&lnx_addr.to_string()).await.unwrap();
    let field_ch = client.open_channel("field").await.unwrap();

    // Wait until FieldHub connects to MiniFieldOrigin
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    let initial_snap = loop {
        let res: Value = field_ch.request("GetState", &json!({})).await.unwrap();
        if res["snapshot"]["connected"] == true {
            break res["snapshot"].clone();
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for FieldHub Slave connection: {res}"
        );
        tokio::time::sleep(Duration::from_millis(30)).await;
    };

    assert_eq!(initial_snap["target"], "#studio");
    assert_eq!(initial_snap["scope"], "loopback");
    assert_eq!(initial_snap["hub_publishable"], false);
    assert_eq!(initial_snap["lan_invite_address"], "@mito-mba.local#studio");
    assert_eq!(initial_snap["life"], 42);
    assert_eq!(initial_snap["slots"][".pulse"]["value"]["bpm"], 124.0);
    assert_eq!(initial_snap["slots"]["camera"]["value"]["rig"], "wide");

    // 1. SetSlot from Lnx Create -> commits on MiniFieldOrigin and advances rev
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
    assert_eq!(set_reply["ok"], true, "SetSlot failed: {set_reply}");
    assert_eq!(
        set_reply["snapshot"]["slots"][".cue"]["value"]["kind"],
        "drop"
    );
    assert_eq!(set_reply["snapshot"]["slots"][".cue"]["rev"], 1);

    // 2. External update on Origin (e.g. DarkNight switches camera) -> pushed as FieldEvent
    origin.set_origin("camera", json!({ "rig": "orbit" }));
    let pushed = tokio::time::timeout(Duration::from_secs(3), async {
        loop {
            let msg = field_ch.recv().await.unwrap();
            if msg.msg_type == MessageType::Event && msg.method == "FieldEvent" {
                let payload = msg.payload_as_value().unwrap();
                if payload["snapshot"]["slots"]["camera"]["value"]["rig"] == "orbit" {
                    break payload["snapshot"].clone();
                }
            }
        }
    })
    .await
    .expect("timed out waiting for FieldEvent push");
    assert_eq!(pushed["slots"]["camera"]["rev"], 2);

    // 3. ControlDaemon ("down" -> "up") invokes controller and updates daemon_running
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

    // 4. SwitchTarget to a non-existent field on Origin -> returns ok=false with error & updated target
    let missing_field: Value = field_ch
        .request("SwitchTarget", &json!({ "target": "@mako#nonexistent" }))
        .await
        .unwrap();
    assert_eq!(missing_field["ok"], false);
    assert_eq!(missing_field["snapshot"]["target"], "@mako#nonexistent");
    assert_eq!(missing_field["snapshot"]["connected"], false);
    assert!(
        missing_field["error"]
            .as_str()
            .is_some_and(|e| !e.is_empty())
    );

    // 5. Reject non-loopback endpoint for insecure_localhost safety
    let bad_ep: Value = field_ch
        .request(
            "SwitchTarget",
            &json!({
                "target": "@world#field",
                "endpoint": "203.0.113.10:7879"
            }),
        )
        .await
        .unwrap();
    assert_eq!(bad_ep["ok"], false);

    let _ = client.disconnect().await;
    field_hub.shutdown().await;
    handle.shutdown().await.unwrap();
    origin.shutdown().await;
}
