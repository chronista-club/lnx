//! `console` channel の統合テスト — Surface 取得・UI 編集と MIDI 送出・実機 MIDI 逆方向同期・@Generable Agent 中継
//! Action: mem_1ChvHW1ooNUMqGpvidBHGQ

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use lnx_server::config::ServerConfig;
use lnx_server::console::{ConsoleHub, ConsoleSnapshot, ConsoleWireEvent};
use lnx_server::identity::ServerIdentity;
use lnx_server::registry::Registry;
use lnx_server::serve;
use lnx_surface::{ControlEdit, EditMode};
use serde_json::{Value, json};
use unison::network::{ProtocolClient, QuicClient, TrustAnchors};

type RecordedMidiLog = Arc<Mutex<Vec<(String, Vec<Vec<u8>>)>>>;

#[tokio::test]
async fn console_channel_syncs_ui_edits_hardware_midi_and_generable_agent_end_to_end() {
    let dir = tempfile::tempdir().unwrap();
    let hub = ConsoleHub::new(dir.path().join("surfaces")).unwrap();
    hub.set_hardware_status("l6max", true, None);

    let sent_midi: RecordedMidiLog = Arc::new(Mutex::new(Vec::new()));
    let sent_ref = Arc::clone(&sent_midi);
    hub.set_midi_sink(Arc::new(move |gear_id, frames| {
        sent_ref.lock().unwrap().push((gear_id.to_string(), frames));
    }));

    let id = ServerIdentity::load_or_create(dir.path()).unwrap();
    let cfg = ServerConfig {
        name: "lnx-test".into(),
        servers: Vec::new(),
    };
    let server = serve::build_with_console(
        cfg,
        Registry::new(Vec::new()),
        Arc::clone(&hub),
        Instant::now(),
        id.pairing_token(),
    )
    .await
    .unwrap();
    let listening = Arc::new(server)
        .listener("[::1]:0")
        .cert(id.cert_source())
        .spawn()
        .await
        .unwrap();
    let port = listening.local_addr().port();

    let connect_client = || async {
        let quic = QuicClient::builder()
            .trust_anchors(TrustAnchors::Custom(vec![id.cert_der().to_vec().into()]))
            .build()
            .unwrap();
        let client = ProtocolClient::new(quic);
        client
            .connect_with_credential(
                &format!("https://[::1]:{port}"),
                id.pairing_token().expose().as_bytes(),
            )
            .await
            .unwrap();
        let ch = client.open_channel("console").await.unwrap();
        (client, ch)
    };

    // Client A = iPhone (Voice + Surface UI), Client B = Mac Lnx Create (@Generable Agent + Cockpit)
    let (_client_a, ch_a) = connect_client().await;
    let (_client_b, ch_b) = connect_client().await;

    // 1. Mac 側が @Generable Agent として登録（ch_a にも agent_available=true の SurfaceChanged が届く）
    let reg: Value = ch_b
        .request("RegisterAgent", &json!({ "name": "Mac FoundationModels" }))
        .await
        .unwrap();
    assert_eq!(reg["ok"], true);
    let reg_ev = tokio::time::timeout(Duration::from_secs(2), ch_a.recv())
        .await
        .unwrap()
        .unwrap();
    let reg_wire: ConsoleWireEvent =
        serde_json::from_value(reg_ev.payload_as_value().unwrap()).unwrap();
    match reg_wire {
        ConsoleWireEvent::SurfaceChanged { snapshot, .. } => assert!(snapshot.agent_available),
        other => panic!("expected agent_available SurfaceChanged, got {other:?}"),
    }

    // 2. iPhone が GetSurface で L6max の KDL×Luau Surface を取得
    let got: Value = ch_a
        .request("GetSurface", &json!({ "gear_id": "l6max" }))
        .await
        .unwrap();
    let snap: ConsoleSnapshot = serde_json::from_value(got["snapshot"].clone()).unwrap();
    assert_eq!(snap.gear_id, "l6max");
    assert!(snap.hardware_present);
    assert!(snap.agent_available);
    assert_eq!(snap.spec.strips.len(), 6);
    assert!((snap.values["track.1.volume"] - (-6.0)).abs() < 0.25);

    // 3. 実機 L6max のツマミが回された (Ch1 Volume = Unity CC 100 = 0.0 dB)
    //    -> ConsoleHub が状態を更新し、iPhone 側 ch_a に SurfaceChanged イベントが届く
    assert!(hub.observe_hardware_midi("l6max", &[0xB0, 7, 100]));
    let ev_msg = tokio::time::timeout(Duration::from_secs(2), ch_a.recv())
        .await
        .unwrap()
        .unwrap();
    let wire_ev: ConsoleWireEvent =
        serde_json::from_value(ev_msg.payload_as_value().unwrap()).unwrap();
    match wire_ev {
        ConsoleWireEvent::SurfaceChanged { snapshot, .. } => {
            assert!((snapshot.values["track.1.volume"] - 0.0).abs() < 0.05);
        }
        other => panic!("expected SurfaceChanged, got {other:?}"),
    }

    // 4. iPhone が CheckCall (文頭 System 1 2値ゲート) -> AskAgent (全文 System 2 プラン生成) を順に送る
    let responder = tokio::spawn(async move {
        let mut handled_call = false;
        let mut handled_plan = false;
        while !(handled_call && handled_plan) {
            let msg = ch_b.recv().await.unwrap();
            let ev: ConsoleWireEvent =
                serde_json::from_value(msg.payload_as_value().unwrap()).unwrap();
            match ev {
                ConsoleWireEvent::CheckCallPrompt {
                    request_id, prefix, ..
                } => {
                    let is_link_call = prefix.contains("リンク、1トラ");
                    let _: Value = ch_b
                        .request(
                            "SubmitCallCheck",
                            &json!({
                                "request_id": request_id,
                                "ok": true,
                                "addressed": is_link_call,
                                "probability": if is_link_call { 0.96 } else { 0.04 },
                                "provider": "generable",
                            }),
                        )
                        .await
                        .unwrap();
                    handled_call = true;
                }
                ConsoleWireEvent::AgentPrompt {
                    request_id, prompt, ..
                } => {
                    assert!(prompt.contains("3db"));
                    let edits = vec![ControlEdit {
                        control_id: "track.1.volume".into(),
                        mode: EditMode::Delta,
                        value: 3.0,
                    }];
                    let _: Value = ch_b
                        .request(
                            "SubmitAgentPlan",
                            &json!({
                                "request_id": request_id,
                                "ok": true,
                                "reply": "Track 1 のボリュームを 3 dB 上げました（0.0 dB → +3.0 dB）",
                                "edits": edits,
                            }),
                        )
                        .await
                        .unwrap();
                    handled_plan = true;
                }
                _ => {}
            }
        }
    });

    let call_reply: Value = ch_a
        .request(
            "CheckCall",
            &json!({
                "prefix": "リンク、1トラックの",
                "locale": "ja",
            }),
        )
        .await
        .unwrap();
    assert_eq!(call_reply["ok"], true);
    assert_eq!(call_reply["addressed"], true);

    let ask_reply: Value = ch_a
        .request(
            "AskAgent",
            &json!({
                "gear_id": "l6max",
                "prompt": "1トラックのボリューム3dbあげて",
                "locale": "ja",
            }),
        )
        .await
        .unwrap();
    responder.await.unwrap();

    assert_eq!(ask_reply["ok"], true);
    assert!(ask_reply["reply"].as_str().unwrap().contains("+3.0 dB"));
    let updated_snap: ConsoleSnapshot =
        serde_json::from_value(ask_reply["snapshot"].clone()).unwrap();
    // 実機の 0.0 dB 起点から +3.0 dB されて +3.0 dB になり、実機へ MIDI CC ランプが送出されたこと！
    assert!((updated_snap.values["track.1.volume"] - 3.0).abs() < 0.25);
    assert!(!sent_midi.lock().unwrap().is_empty());

    // 5. 不正な edits JSON はサイレント無視せず ok=false + エラー文字列を返す
    let bad: Value = ch_a
        .request(
            "ApplyEdits",
            &json!({
                "gear_id": "l6max",
                "edits": "not-an-array",
            }),
        )
        .await
        .unwrap();
    assert_eq!(bad["ok"], false);
    assert!(
        bad["error"]
            .as_str()
            .unwrap_or_default()
            .contains("invalid edits"),
        "expected invalid edits error, got {bad:?}"
    );

    listening.shutdown().await.unwrap();
}
