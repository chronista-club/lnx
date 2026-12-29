// mem_1Ci22EfJdByiBi5Ybr1Zga — 実 QUIC・実 SettingsStore・実 ConsoleHub による vp-rpeek 統合テスト。
use std::sync::{Arc, Mutex};
use std::time::Duration;

use lnx_client::rpeek::{
    ActionValue, DispatchActionRequest, PaneNode, PluginManifest, RPEEK_PROTOCOL_VERSION,
    RpeekHello,
};
use lnx_client::{Client, RpeekClient};
use lnx_protocol::{Broker, PROTOCOL_VERSION, wire::Hello};
use lnx_server::console::ConsoleHub;
use lnx_server::gear::{runtime::Runtime, service::Service, settings::SettingsStore};

type RecordedMidiLog = Arc<Mutex<Vec<(String, Vec<Vec<u8>>)>>>;

async fn start_with_l6max_and_roto(
    path: &std::path::Path,
) -> (Service, Arc<ConsoleHub>, RecordedMidiLog) {
    let mut broker = Broker::new("test-epoch-rpeek");
    broker.add_gear("l6max", "l6max", true);
    broker.gears.get_mut("l6max").unwrap().name = "ZOOM LiveTrak L6max".into();
    broker.add_gear("roto", "roto", true);
    broker.gears.get_mut("roto").unwrap().name = "Melbourne ROTO-CONTROL".into();

    let console = ConsoleHub::new(path.join("surfaces")).unwrap();
    console.set_hardware_status("l6max", true, None);
    let sent_midi: RecordedMidiLog = Arc::new(Mutex::new(Vec::new()));
    let sink_ref = Arc::clone(&sent_midi);
    console.set_midi_sink(Arc::new(move |gear_id, frames| {
        sink_ref.lock().unwrap().push((gear_id.to_string(), frames));
    }));

    let runtime = Runtime::new(broker, SettingsStore::new(path)).unwrap();
    let service = Service::start_with_console(runtime, Some(Arc::clone(&console)))
        .await
        .unwrap();
    (service, console, sent_midi)
}

#[tokio::test]
async fn vp_rpeek_rejects_wrong_auth_token() {
    let dir = tempfile::tempdir().unwrap();
    let (service, _console, _midi) = start_with_l6max_and_roto(dir.path()).await;

    let bad = RpeekClient::connect(
        &service.endpoint,
        RpeekHello {
            protocol_version: RPEEK_PROTOCOL_VERSION,
            client_id: "vantage-point".into(),
            display_name: "Vantage Point".into(),
            auth_token: "wrong-token".into(),
        },
    )
    .await;
    let err = match bad {
        Ok(_) => panic!("wrong auth_token must fail"),
        Err(err) => err,
    };
    let remote = err
        .downcast_ref::<lnx_client::RemoteError>()
        .expect("expected RemoteError on wrong auth_token");
    assert_eq!(remote.code, "unauthenticated");
    service.shutdown().await.unwrap();
}

#[tokio::test]
async fn vp_rpeek_connects_via_manifest_controls_l6max_surface_and_receives_hardware_midi_pushes() {
    let dir = tempfile::tempdir().unwrap();
    let (service, console, sent_midi) = start_with_l6max_and_roto(dir.path()).await;

    let endpoint_path = dir.path().join("endpoint.json");
    std::fs::write(
        &endpoint_path,
        serde_json::to_vec_pretty(&service.endpoint).unwrap(),
    )
    .unwrap();

    let manifest_kdl = PluginManifest::lnx_default(endpoint_path).to_kdl().unwrap();
    let parsed_manifest = PluginManifest::from_kdl(&manifest_kdl).unwrap();

    let (rpeek, initial_pane) =
        RpeekClient::connect_manifest(&parsed_manifest, "vantage-point", "Vantage Point")
            .await
            .unwrap();
    assert_eq!(initial_pane.plugin_id, "lnx");

    // 1. Set Ch 1 Volume via R-Peek slider action -> updates ConsoleHub & emits MIDI CC 7
    let reply = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "surface.set:l6max:track.1.volume".into(),
            value: ActionValue::Number(0.0),
        })
        .await
        .unwrap();
    assert!(reply.ok, "apply fader failed: {:?}", reply.error);

    let ch1_display = reply.pane.find_node(|n| match n {
        PaneNode::Slider {
            id, display_value, ..
        } if id == "track.1.volume" => Some(display_value.clone()),
        _ => None,
    });
    assert_eq!(ch1_display.as_deref(), Some("0.0 dB"));
    assert!(
        !sent_midi.lock().unwrap().is_empty(),
        "expected MIDI frames sent to hardware sink"
    );

    // 2. Hardware MIDI CC 20 (Ch 1 Mute ON = 127 on channel 1 -> 0xB0, 20, 127) pushes PaneChanged!
    assert!(console.observe_hardware_midi("l6max", &[0xB0, 20, 127]));
    let pushed = tokio::time::timeout(Duration::from_secs(3), async {
        loop {
            let ev = rpeek.recv_event().await.unwrap();
            let muted = ev.pane.find_node(|n| match n {
                PaneNode::Slider { id, muted, .. } if id == "track.1.volume" => *muted,
                _ => None,
            });
            if muted == Some(true) {
                return ev;
            }
        }
    })
    .await
    .expect("timed out waiting for PaneChanged after hardware MIDI");
    assert_eq!(pushed.pane.plugin_id, "lnx");

    rpeek.close().await.unwrap();
    service.shutdown().await.unwrap();
}

#[tokio::test]
async fn vp_rpeek_coexists_with_vp_daemon_gear_session_and_handles_takeover_confirm_flow() {
    let dir = tempfile::tempdir().unwrap();
    let (service, _console, _midi) = start_with_l6max_and_roto(dir.path()).await;

    // 1. Another app ("ladyland") holds lease on "roto"
    let (other_client, other_snap) = Client::connect(
        &service.endpoint,
        Hello {
            protocol_version: PROTOCOL_VERSION,
            client_id: "ladyland".into(),
            display_name: "Ladyland".into(),
            auth_token: service.endpoint.auth_token.clone(),
            native_midi: false,
            initial_enabled_profiles: vec![],
        },
    )
    .await
    .unwrap();
    let roto_rev = other_snap
        .gears
        .iter()
        .find(|g| g.state.gear_id == "roto")
        .unwrap()
        .state
        .assignment
        .revision;
    other_client
        .set_enabled(&lnx_protocol::wire::SetEnabled {
            gear_id: "roto".into(),
            enabled: true,
            expected_revision: roto_rev,
            takeover: false,
        })
        .await
        .unwrap();

    // 2. vp-daemon is ALSO connected on `gear` channel as "vantage-point"
    let (vp_daemon_gear, _) = Client::connect(
        &service.endpoint,
        Hello {
            protocol_version: PROTOCOL_VERSION,
            client_id: "vantage-point".into(),
            display_name: "Vantage Point Daemon".into(),
            auth_token: service.endpoint.auth_token.clone(),
            native_midi: false,
            initial_enabled_profiles: vec![],
        },
    )
    .await
    .unwrap();

    // 3. vp-app R-Peek connects on `vp-rpeek` channel as "vantage-point" (must NOT fail with AlreadyConnected!)
    let (rpeek, _) = RpeekClient::connect(
        &service.endpoint,
        RpeekHello {
            protocol_version: RPEEK_PROTOCOL_VERSION,
            client_id: "vantage-point".into(),
            display_name: "Vantage Point R-Peek".into(),
            auth_token: service.endpoint.auth_token.clone(),
        },
    )
    .await
    .unwrap();

    // Select ROTO tab
    let _ = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.select".into(),
            value: ActionValue::Select("roto".into()),
        })
        .await
        .unwrap();

    // 4. Turning Lease ON without takeover -> produces ConfirmBanner instead of forcibly stealing
    let conflict_reply = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.lease:roto".into(),
            value: ActionValue::Bool(true),
        })
        .await
        .unwrap();
    let has_banner = conflict_reply
        .pane
        .find_node(|n| match n {
            PaneNode::ConfirmBanner {
                confirm_action_id, ..
            } if confirm_action_id == "gear.takeover.confirm:roto" => Some(()),
            _ => None,
        })
        .is_some();
    assert!(
        has_banner,
        "expected takeover confirmation banner on conflict"
    );

    // 5. User clicks Confirm Takeover -> transitions ROTO assignment to "vantage-point"
    let takeover_reply = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.takeover.confirm:roto".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(
        takeover_reply.ok,
        "takeover confirm failed: {:?}",
        takeover_reply.error
    );

    // Closing R-Peek must NOT disconnect vp_daemon_gear's "vantage-point" session!
    rpeek.close().await.unwrap();
    let snap_after = vp_daemon_gear.snapshot().await.unwrap();
    let roto_owner = snap_after
        .gears
        .iter()
        .find(|g| g.state.gear_id == "roto")
        .and_then(|g| g.state.assignment.client_id.clone());
    assert_eq!(roto_owner.as_deref(), Some("vantage-point"));

    vp_daemon_gear.close().await.unwrap();
    other_client.close().await.unwrap();
    service.shutdown().await.unwrap();
}

#[tokio::test]
async fn vp_rpeek_lease_before_vp_daemon_connects_does_not_block_daemon_hello() {
    let dir = tempfile::tempdir().unwrap();
    let (service, _console, _midi) = start_with_l6max_and_roto(dir.path()).await;

    // 1. R-Peek connects FIRST (before vp-daemon connects on `gear` channel) and enables ROTO lease
    let (rpeek, _) = RpeekClient::connect(
        &service.endpoint,
        RpeekHello {
            protocol_version: RPEEK_PROTOCOL_VERSION,
            client_id: "vantage-point".into(),
            display_name: "Vantage Point R-Peek".into(),
            auth_token: service.endpoint.auth_token.clone(),
        },
    )
    .await
    .unwrap();

    let enable_reply = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.lease:roto".into(),
            value: ActionValue::Bool(true),
        })
        .await
        .unwrap();
    assert!(
        enable_reply.ok,
        "rpeek lease enable failed: {:?}",
        enable_reply.error
    );

    // 2. Now vp-daemon connects on `gear` channel with the same client_id = "vantage-point"
    // Must NOT fail with `already_connected`, and must immediately activate the waiting ROTO lease!
    let (vp_daemon_gear, daemon_snap) = Client::connect(
        &service.endpoint,
        Hello {
            protocol_version: PROTOCOL_VERSION,
            client_id: "vantage-point".into(),
            display_name: "Vantage Point Daemon".into(),
            auth_token: service.endpoint.auth_token.clone(),
            native_midi: false,
            initial_enabled_profiles: vec![],
        },
    )
    .await
    .expect(
        "vp-daemon Hello must not be blocked by AlreadyConnected when R-Peek toggled lease first",
    );

    let roto = daemon_snap
        .gears
        .iter()
        .find(|g| g.state.gear_id == "roto")
        .expect("roto present");
    assert_eq!(roto.state.phase, lnx_protocol::Phase::Active);
    assert_eq!(
        roto.state.lease.as_ref().map(|l| l.session_id.as_str()),
        Some(daemon_snap.session_id.as_str())
    );

    rpeek.close().await.unwrap();
    vp_daemon_gear.close().await.unwrap();
    service.shutdown().await.unwrap();
}

#[tokio::test]
async fn vp_rpeek_ask_agent_relays_to_console_responder_and_binary_writes_manifest() {
    use lnx_server::config::ServerConfig;
    use lnx_server::console::ConsoleWireEvent;
    use lnx_server::identity::ServerIdentity;
    use lnx_server::registry::Registry;
    use lnx_server::serve;
    use lnx_surface::{ControlEdit, EditMode};
    use serde_json::{Value, json};
    use std::process::{Command, Stdio};
    use std::time::Instant;
    use unison::network::{ProtocolClient, QuicClient, TrustAnchors};

    // Part A: AskAgent relay over vp-rpeek <-> console
    let dir = tempfile::tempdir().unwrap();
    let (service, console, _midi) = start_with_l6max_and_roto(dir.path()).await;
    let id = ServerIdentity::load_or_create(dir.path()).unwrap();
    let main_server = serve::build_with_console(
        ServerConfig {
            name: "lnx-rpeek-agent".into(),
            servers: vec![],
        },
        Registry::new(vec![]),
        Arc::clone(&console),
        Instant::now(),
        id.pairing_token(),
    )
    .await
    .unwrap();
    let listening = Arc::new(main_server)
        .listener("[::1]:0")
        .cert(id.cert_source())
        .spawn()
        .await
        .unwrap();
    let main_port = listening.local_addr().port();

    let quic = QuicClient::builder()
        .trust_anchors(TrustAnchors::Custom(vec![id.cert_der().to_vec().into()]))
        .build()
        .unwrap();
    let agent_client = ProtocolClient::new(quic);
    agent_client
        .connect_with_credential(
            &format!("https://[::1]:{main_port}"),
            id.pairing_token().expose().as_bytes(),
        )
        .await
        .unwrap();
    let agent_ch = agent_client.open_channel("console").await.unwrap();
    let reg: Value = agent_ch
        .request("RegisterAgent", &json!({ "name": "Test Link Responder" }))
        .await
        .unwrap();
    assert_eq!(reg["ok"], true);

    // Spawn mock responder for one AgentPrompt
    let responder = tokio::spawn(async move {
        loop {
            let msg = agent_ch.recv().await.unwrap();
            let ev: ConsoleWireEvent =
                serde_json::from_value(msg.payload_as_value().unwrap()).unwrap();
            if let ConsoleWireEvent::AgentPrompt { request_id, .. } = ev {
                let _: Value = agent_ch
                    .request(
                        "SubmitAgentPlan",
                        &json!({
                            "request_id": request_id,
                            "ok": true,
                            "reply": "MONITOR を -9.0 dB に下げました",
                            "edits": [ControlEdit {
                                control_id: "monitor.volume".into(),
                                mode: EditMode::Set,
                                value: -9.0,
                            }],
                        }),
                    )
                    .await
                    .unwrap();
                break;
            }
        }
    });

    let (rpeek, _) = RpeekClient::connect(
        &service.endpoint,
        RpeekHello {
            protocol_version: RPEEK_PROTOCOL_VERSION,
            client_id: "vantage-point".into(),
            display_name: "Vantage Point".into(),
            auth_token: service.endpoint.auth_token.clone(),
        },
    )
    .await
    .unwrap();

    let ask_reply = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "agent.ask:l6max".into(),
            value: ActionValue::Text("モニター少し下げて".into()),
        })
        .await
        .unwrap();
    assert!(ask_reply.ok, "agent.ask failed: {:?}", ask_reply.error);
    assert_eq!(
        ask_reply.notice.as_deref(),
        Some("MONITOR を -9.0 dB に下げました")
    );
    responder.await.unwrap();
    rpeek.close().await.unwrap();
    let _ = agent_client.disconnect().await;
    let _ = listening.shutdown().await;
    service.shutdown().await.unwrap();

    // Part B: Real `lnx-server` binary emits `~/.config/vp/rpeek-plugins/lnx.kdl` & serves `vp-rpeek`
    let home_dir = tempfile::tempdir().unwrap();
    let log_path = home_dir.path().join("lnx-server.log");
    let mut child = Command::new(env!("CARGO_BIN_EXE_lnx-server"))
        .args([
            "--addr",
            "[::1]:0",
            "--local-addr",
            "[::1]:0",
            "--no-mdns",
            "--log-file",
            log_path.to_str().unwrap(),
        ])
        .env("HOME", home_dir.path())
        .env_remove("XDG_CONFIG_HOME")
        .env_remove("VP_PROFILE")
        .env_remove("APP_SANDBOX_CONTAINER_ID")
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn lnx-server");

    let xdg_manifest_path = home_dir.path().join(".config/vp/rpeek-plugins/lnx.kdl");
    let deadline = Instant::now() + Duration::from_secs(15);
    while !xdg_manifest_path.exists() {
        assert!(
            Instant::now() < deadline,
            "timed out waiting for manifest at {}",
            xdg_manifest_path.display()
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }

    let kdl_text = std::fs::read_to_string(&xdg_manifest_path).unwrap();
    let manifest = PluginManifest::from_kdl(&kdl_text).unwrap();
    let (bin_rpeek, bin_pane) =
        RpeekClient::connect_manifest(&manifest, "vantage-point", "Vantage Point")
            .await
            .unwrap();
    assert_eq!(bin_pane.plugin_id, "lnx");
    bin_rpeek.close().await.unwrap();

    let _ = Command::new("kill")
        .args(["-TERM", &child.id().to_string()])
        .status();
    let _ = child.wait();
}

#[tokio::test]
async fn vp_rpeek_rack_actions_route_any_gear_across_apps_forget_history_and_manage_profiles() {
    use lnx_gear::catalog::{Catalog, HardwareFingerprint};

    let dir = tempfile::tempdir().unwrap();
    let catalog = Catalog::builtin();
    let fgdp_ident = catalog.identify(
        &HardwareFingerprint {
            usb_vid_pid: Some((0x0499, 0x175d)),
            manufacturer: Some("Yamaha Corporation".into()),
            device_model: Some("Finger Drum Pad".into()),
            ..Default::default()
        },
        None,
    );
    let minilab_ident = catalog.identify(
        &HardwareFingerprint {
            usb_vid_pid: Some((0x1c75, 0x0289)),
            manufacturer: Some("Arturia".into()),
            device_model: Some("MiniLab mkII".into()),
            ..Default::default()
        },
        None,
    );

    let mut rt = Runtime::new(
        Broker::new("test-epoch-rack"),
        SettingsStore::new(dir.path()),
    )
    .unwrap();
    rt.upsert_discovered_gear("fgdp", &fgdp_ident, true);
    rt.upsert_discovered_gear("minilab", &minilab_ident, false);
    let service = Service::start_with_console(rt, None).await.unwrap();

    // Connect Ladyland on gear channel
    let (ladyland, _) = Client::connect(
        &service.endpoint,
        Hello {
            protocol_version: PROTOCOL_VERSION,
            client_id: "ladyland".into(),
            display_name: "Ladyland".into(),
            auth_token: service.endpoint.auth_token.clone(),
            native_midi: false,
            initial_enabled_profiles: vec![],
        },
    )
    .await
    .unwrap();

    // Connect VP R-Peek
    let (rpeek, pane0) = RpeekClient::connect(
        &service.endpoint,
        RpeekHello {
            protocol_version: RPEEK_PROTOCOL_VERSION,
            client_id: "vantage-point".into(),
            display_name: "Vantage Point".into(),
            auth_token: service.endpoint.auth_token.clone(),
        },
    )
    .await
    .unwrap();

    // FGDP-50 is mounted in Main Rack with title "Yamaha FGDP-50" and enabled VP switch!
    let fgdp_title = pane0.find_node(|n| match n {
        PaneNode::Card {
            id,
            title,
            trailing_switch: Some(sw),
            ..
        } if id == "gear.card.fgdp" && sw.enabled => Some(title.clone()),
        _ => None,
    });
    assert_eq!(fgdp_title.as_deref(), Some("Yamaha FGDP-50"));

    // Route FGDP-50 across apps to Ladyland from R-Peek!
    let assign_reply = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.assign:fgdp:ladyland".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(assign_reply.ok, "assign failed: {:?}", assign_reply.error);
    let snap = ladyland.snapshot().await.unwrap();
    assert_eq!(
        snap.gears
            .iter()
            .find(|g| g.state.gear_id == "fgdp")
            .unwrap()
            .state
            .assignment
            .client_id
            .as_deref(),
        Some("ladyland")
    );

    // Pre-assign offline minilab to past app "darknight", then forget "darknight" and forget "minilab"
    let r1 = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.assign:minilab:darknight".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(r1.ok);

    let r2 = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "client.forget:darknight".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(r2.ok);

    let r3 = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "rack.profile.save".into(),
            value: ActionValue::Text("Live".into()),
        })
        .await
        .unwrap();
    assert!(r3.ok);

    let r4 = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.forget:minilab".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(r4.ok);
    assert!(
        r4.pane.sections.iter().all(|s| s.id != "offline_bay"),
        "offline_bay disappears once all unplugged gears are forgotten"
    );

    rpeek.close().await.unwrap();
    ladyland.close().await.unwrap();
    service.shutdown().await.unwrap();
}

#[tokio::test]
async fn vp_rpeek_maps_vantage_point_alias_to_live_vp_daemon_client_id() {
    let dir = tempfile::tempdir().unwrap();
    let (service, _console, _midi) = start_with_l6max_and_roto(dir.path()).await;

    // lpd8 も追加し、過去に旧 "vantage-point" 名義で割当・履歴が残っている既存環境を再現する
    {
        let mut rt = service.runtime.lock().unwrap();
        rt.broker.add_gear("lpd8", "lpd8", true);
        rt.assign_gear(&lnx_protocol::wire::AssignGear {
            gear_id: "lpd8".into(),
            client_id: Some("vantage-point".into()),
            expected_revision: 0,
            takeover: false,
        })
        .unwrap();
    }

    // vp-daemon real production client_id on `gear` channel is "vp"
    let (vp_daemon, daemon_snap) = Client::connect(
        &service.endpoint,
        Hello {
            protocol_version: PROTOCOL_VERSION,
            client_id: "vp".into(),
            display_name: "Vantage Point".into(),
            auth_token: service.endpoint.auth_token.clone(),
            native_midi: false,
            initial_enabled_profiles: vec![],
        },
    )
    .await
    .unwrap();

    // vp-daemon が誤って roto を active lease で保持している状態を作る
    let roto_rev = daemon_snap
        .gears
        .iter()
        .find(|g| g.state.gear_id == "roto")
        .unwrap()
        .state
        .assignment
        .revision;
    let _ = vp_daemon
        .set_enabled(&lnx_protocol::wire::SetEnabled {
            gear_id: "roto".into(),
            enabled: true,
            expected_revision: roto_rev,
            takeover: false,
        })
        .await
        .unwrap();

    // vp-app R-Peek connects with "vantage-point" -> even with stale "vantage-point" history,
    // must bind to live "vp" session AND allow 1-click self-handoff of both roto ("vp") and lpd8 ("vantage-point")!
    let (rpeek, _) = RpeekClient::connect(
        &service.endpoint,
        RpeekHello {
            protocol_version: RPEEK_PROTOCOL_VERSION,
            client_id: "vantage-point".into(),
            display_name: "Vantage Point R-Peek".into(),
            auth_token: service.endpoint.auth_token.clone(),
        },
    )
    .await
    .unwrap();

    let reply = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.lease:l6max".into(),
            value: ActionValue::Bool(true),
        })
        .await
        .unwrap();
    assert!(reply.ok);

    // 1. Active "vp" lease on roto -> 1-click release to "creo-inspector" without ConfirmBanner
    let release_reply = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.assign:roto:creo-inspector".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(release_reply.ok);
    assert!(
        release_reply
            .pane
            .find_node(|n| match n {
                PaneNode::ConfirmBanner { .. } => Some(()),
                _ => None,
            })
            .is_none(),
        "self-owned handoff to creo-inspector must complete in 1 click without ConfirmBanner"
    );

    // 2. Legacy "vantage-point" assignment on lpd8 -> also 1-click release to "creo-inspector" without ConfirmBanner
    let legacy_release = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.assign:lpd8:creo-inspector".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(legacy_release.ok);
    assert!(
        legacy_release
            .pane
            .find_node(|n| match n {
                PaneNode::ConfirmBanner { .. } => Some(()),
                _ => None,
            })
            .is_none(),
        "legacy 'vantage-point' assignment must also release in 1 click from VP session"
    );

    let snap = vp_daemon.snapshot().await.unwrap();
    let l6max = snap
        .gears
        .iter()
        .find(|g| g.state.gear_id == "l6max")
        .unwrap();
    assert_eq!(l6max.state.assignment.client_id.as_deref(), Some("vp"));
    assert_eq!(l6max.state.phase, lnx_protocol::Phase::Active);
    assert_eq!(
        l6max.state.lease.as_ref().map(|l| l.session_id.as_str()),
        Some(daemon_snap.session_id.as_str())
    );
    let roto = snap
        .gears
        .iter()
        .find(|g| g.state.gear_id == "roto")
        .unwrap();
    assert_eq!(
        roto.state.assignment.client_id.as_deref(),
        Some("creo-inspector")
    );
    let lpd8 = snap
        .gears
        .iter()
        .find(|g| g.state.gear_id == "lpd8")
        .unwrap();
    assert_eq!(
        lpd8.state.assignment.client_id.as_deref(),
        Some("creo-inspector")
    );

    rpeek.close().await.unwrap();
    vp_daemon.close().await.unwrap();
    service.shutdown().await.unwrap();
}

#[tokio::test]
async fn vp_rpeek_toggle_expand_collapses_default_surface_gear_on_first_click_even_after_stale_selection()
 {
    let dir = tempfile::tempdir().unwrap();
    let (service, _console, _midi) = start_with_l6max_and_roto(dir.path()).await;

    // 一時的な offline gear (minilab) を追加
    {
        let mut rt = service.runtime.lock().unwrap();
        rt.broker.add_gear("minilab", "MiniLab mkII", false);
    }

    let (rpeek, initial_pane) = RpeekClient::connect(
        &service.endpoint,
        RpeekHello {
            protocol_version: RPEEK_PROTOCOL_VERSION,
            client_id: "vantage-point".into(),
            display_name: "Vantage Point R-Peek".into(),
            auth_token: service.endpoint.auth_token.clone(),
        },
    )
    .await
    .unwrap();

    // 初期状態: l6max (Surface) はデフォルト展開 (expanded == Some(true))、roto は 2行折りたたみ (expanded == Some(false))
    let card_expanded = |pane: &lnx_vp_plugin::PaneSnapshot, card_id: &str| -> Option<bool> {
        pane.find_node(|n| match n {
            PaneNode::Card { id, expanded, .. } if id == card_id => *expanded,
            _ => None,
        })
    };
    assert_eq!(card_expanded(&initial_pane, "gear.card.l6max"), Some(true));
    assert_eq!(card_expanded(&initial_pane, "gear.card.roto"), Some(false));

    // 1. selected_gear_id が None の状態から l6max を 1 回クリック -> 1 クリック目で即座に折りたたまれること
    let first_collapse = rpeek
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.toggle_expand:l6max".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(first_collapse.ok);
    assert_eq!(
        card_expanded(&first_collapse.pane, "gear.card.l6max"),
        Some(false),
        "default-expanded l6max must collapse on first click"
    );

    // 2. 新規セッションで offline gear (minilab) を展開して selected_gear_id = Some("minilab") にした後、
    //    minilab を forget して stale selected_gear_id を作っても、l6max の初回クリックが 1 回で折りたたまれること
    let (rpeek2, _) = RpeekClient::connect(
        &service.endpoint,
        RpeekHello {
            protocol_version: RPEEK_PROTOCOL_VERSION,
            client_id: "vantage-point".into(),
            display_name: "Vantage Point R-Peek 2".into(),
            auth_token: service.endpoint.auth_token.clone(),
        },
    )
    .await
    .unwrap();

    let expand_minilab = rpeek2
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.toggle_expand:minilab".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(expand_minilab.ok);
    assert_eq!(
        card_expanded(&expand_minilab.pane, "offline.card.minilab"),
        Some(true)
    );
    // offline gear が selected_gear_id になっても Main Rack 側の l6max はデフォルト展開のまま維持される
    assert_eq!(
        card_expanded(&expand_minilab.pane, "gear.card.l6max"),
        Some(true)
    );

    let forget_minilab = rpeek2
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.forget:minilab".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(forget_minilab.ok);
    assert_eq!(
        card_expanded(&forget_minilab.pane, "gear.card.l6max"),
        Some(true)
    );

    let collapse_after_stale = rpeek2
        .dispatch_action(&DispatchActionRequest {
            action_id: "gear.toggle_expand:l6max".into(),
            value: ActionValue::Click,
        })
        .await
        .unwrap();
    assert!(collapse_after_stale.ok);
    assert_eq!(
        card_expanded(&collapse_after_stale.pane, "gear.card.l6max"),
        Some(false),
        "l6max must still collapse on first click even when selected_gear_id held a forgotten/offline gear"
    );

    rpeek.close().await.unwrap();
    rpeek2.close().await.unwrap();
    service.shutdown().await.unwrap();
}
