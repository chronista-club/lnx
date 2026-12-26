//! `lnx-cli` 統合テスト — 実 `lnx-server` (QUIC) に対する CLI & MCP の一発グラフ取得（KDL / Draw.io）と結線・切替・解除

use tokio::process::Command;

use lnx_cli::mcp::{
    LnxMcpServer, PatchbayConnectParams, PatchbayDisconnectParams, PatchbayGraphParams,
    PatchbayProfileParams,
};
use lnx_client::Client;
use lnx_protocol::wire::Hello;
use lnx_protocol::{Broker, PROTOCOL_VERSION};
use lnx_server::gear::{runtime::Runtime, service::Service, settings::SettingsStore};
use rmcp::handler::server::wrapper::Parameters;

async fn start_test_service(dir: &std::path::Path) -> (Service, std::path::PathBuf) {
    let mut rt = Runtime::new(Broker::new("test-epoch-cli"), SettingsStore::new(dir)).unwrap();
    rt.broker.add_gear("fgdp", "Yamaha FGDP-50", true);
    rt.broker.add_gear("lpd8", "AKAI LPD8 mk2", true);
    let service = Service::start_with_console(rt, None).await.unwrap();
    let ep_path = dir.join("endpoint.json");
    std::fs::write(
        &ep_path,
        serde_json::to_vec_pretty(&service.endpoint).unwrap(),
    )
    .unwrap();
    (service, ep_path)
}

#[tokio::test]
async fn cli_and_mcp_fetch_kdl_and_drawio_graphs_and_route_gears_without_polluting_apps() {
    let dir = tempfile::tempdir().unwrap();
    let (service, ep_path) = start_test_service(dir.path()).await;

    // 1. Connect real app clients (`ladyland` and `mf-studio`)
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

    let (mf_studio, _) = Client::connect(
        &service.endpoint,
        Hello {
            protocol_version: PROTOCOL_VERSION,
            client_id: "mf-studio".into(),
            display_name: "Modeling Factory".into(),
            auth_token: service.endpoint.auth_token.clone(),
            native_midi: false,
            initial_enabled_profiles: vec![],
        },
    )
    .await
    .unwrap();

    // 2. CLI `lnx connect fgdp ladyland` -> returns valid KDL with fgdp -> ladyland edge & zero lnx-cli app pollution
    let bin = env!("CARGO_BIN_EXE_lnx");
    let connect_out = Command::new(bin)
        .args([
            "--endpoint",
            ep_path.to_str().unwrap(),
            "connect",
            "fgdp",
            "ladyland",
        ])
        .output()
        .await
        .expect("run lnx connect");
    assert!(
        connect_out.status.success(),
        "lnx connect failed: {}",
        String::from_utf8_lossy(&connect_out.stderr)
    );
    let kdl = String::from_utf8(connect_out.stdout).unwrap();
    let doc = club_kdl::Document::parse(&kdl).unwrap_or_else(|e| panic!("bad kdl:\n{kdl}\n{e}"));
    assert!(doc.nodes().iter().any(|n| n.name() == "patchbay"));
    assert!(kdl.contains(r#"edge from="fgdp" to="ladyland""#));
    assert!(
        !kdl.contains("lnx-cli"),
        "observer CLI client must not pollute apps list:\n{kdl}"
    );

    // 3. CLI `lnx connect fgdp mf-studio` WITHOUT `--takeover` must fail safely
    let conflict_out = Command::new(bin)
        .args([
            "--endpoint",
            ep_path.to_str().unwrap(),
            "connect",
            "fgdp",
            "mf-studio",
        ])
        .output()
        .await
        .expect("run lnx connect conflict");
    assert!(
        !conflict_out.status.success(),
        "expected conflict without --takeover"
    );

    // 4. CLI `lnx graph --format drawio` returns valid Draw.io mxfile XML with edge
    let drawio_out = Command::new(bin)
        .args([
            "--endpoint",
            ep_path.to_str().unwrap(),
            "graph",
            "--format",
            "drawio",
        ])
        .output()
        .await
        .expect("run lnx graph drawio");
    assert!(drawio_out.status.success());
    let xml = String::from_utf8(drawio_out.stdout).unwrap();
    assert!(xml.contains("<mxfile"));
    assert!(xml.contains("fgdp"));
    assert!(xml.contains("Ladyland"));
    assert!(xml.contains("edgeStyle=orthogonalEdgeStyle"));

    // 4b. CLI `lnx profile list --format json` (format after subcommand) must succeed
    let prof_json_out = Command::new(bin)
        .args([
            "--endpoint",
            ep_path.to_str().unwrap(),
            "profile",
            "list",
            "--format",
            "json",
        ])
        .output()
        .await
        .expect("run lnx profile list --format json");
    assert!(
        prof_json_out.status.success(),
        "lnx profile list --format json failed: {}",
        String::from_utf8_lossy(&prof_json_out.stderr)
    );
    let prof_json: serde_json::Value =
        serde_json::from_slice(&prof_json_out.stdout).expect("valid json from profile list");
    assert!(prof_json.get("active_profile").is_some());

    // 5. MCP server tools: patchbay_connect (takeover=true), patchbay_graph (drawio & kdl), patchbay_profile, patchbay_disconnect
    let mcp = LnxMcpServer::new(Some(ep_path.clone()));

    // 5a. MCP error contract: invalid inputs return INVALID_PARAMS (not INTERNAL_ERROR)
    let unknown_err = mcp
        .patchbay_connect(Parameters(PatchbayConnectParams {
            gear_id: "no-such-gear".into(),
            client_id: "mf-studio".into(),
            takeover: Some(false),
            format: None,
        }))
        .await
        .expect_err("unknown gear must fail");
    assert_eq!(unknown_err.code, rmcp::model::ErrorCode::INVALID_PARAMS);

    let conflict_err = mcp
        .patchbay_connect(Parameters(PatchbayConnectParams {
            gear_id: "fgdp".into(),
            client_id: "mf-studio".into(),
            takeover: Some(false),
            format: None,
        }))
        .await
        .expect_err("conflict without takeover must fail");
    assert_eq!(conflict_err.code, rmcp::model::ErrorCode::INVALID_PARAMS);

    let missing_name_err = mcp
        .patchbay_profile(Parameters(PatchbayProfileParams {
            action: "use".into(),
            name: None,
            format: None,
        }))
        .await
        .expect_err("profile use without name must fail");
    assert_eq!(
        missing_name_err.code,
        rmcp::model::ErrorCode::INVALID_PARAMS
    );

    let unknown_prof_err = mcp
        .patchbay_profile(Parameters(PatchbayProfileParams {
            action: "use".into(),
            name: Some("DoesNotExist".into()),
            format: None,
        }))
        .await
        .expect_err("profile use with unknown name must fail");
    assert_eq!(
        unknown_prof_err.code,
        rmcp::model::ErrorCode::INVALID_PARAMS
    );

    let delete_default_err = mcp
        .patchbay_profile(Parameters(PatchbayProfileParams {
            action: "delete".into(),
            name: Some("default".into()),
            format: None,
        }))
        .await
        .expect_err("deleting default profile must fail");
    assert_eq!(
        delete_default_err.code,
        rmcp::model::ErrorCode::INVALID_PARAMS
    );

    let oversized_client_err = mcp
        .patchbay_connect(Parameters(PatchbayConnectParams {
            gear_id: "fgdp".into(),
            client_id: "a".repeat(129),
            takeover: Some(true),
            format: None,
        }))
        .await
        .expect_err("oversized client_id must fail");
    assert_eq!(
        oversized_client_err.code,
        rmcp::model::ErrorCode::INVALID_PARAMS
    );

    let mcp_takeover = mcp
        .patchbay_connect(Parameters(PatchbayConnectParams {
            gear_id: "fgdp".into(),
            client_id: "mf-studio".into(),
            takeover: Some(true),
            format: Some("kdl".into()),
        }))
        .await
        .expect("mcp takeover");
    let takeover_text = format!("{mcp_takeover:?}");
    assert!(
        takeover_text.contains(r#"edge from=\"fgdp\" to=\"mf-studio\""#)
            || takeover_text.contains(r#"edge from="fgdp" to="mf-studio""#),
        "expected edge to mf-studio in takeover result: {takeover_text}"
    );
    assert!(
        !takeover_text.contains("lnx-mcp"),
        "observer MCP client must not pollute apps list: {takeover_text}"
    );

    let mcp_drawio = mcp
        .patchbay_graph(Parameters(PatchbayGraphParams {
            format: Some("drawio".into()),
            connected_only: Some(true),
        }))
        .await
        .expect("mcp drawio");
    let drawio_debug = format!("{mcp_drawio:?}");
    assert!(drawio_debug.contains("<mxfile"));

    let mcp_prof = mcp
        .patchbay_profile(Parameters(PatchbayProfileParams {
            action: "save".into(),
            name: Some("Studio".into()),
            format: Some("kdl".into()),
        }))
        .await
        .expect("mcp profile save");
    assert!(format!("{mcp_prof:?}").contains("Studio"));

    let mcp_disc = mcp
        .patchbay_disconnect(Parameters(PatchbayDisconnectParams {
            gear_id: "fgdp".into(),
            format: Some("kdl".into()),
        }))
        .await
        .expect("mcp disconnect");
    assert!(!format!("{mcp_disc:?}").contains(r#"edge from="fgdp""#));

    // 6. Verify persisted state directory has ZERO observer UUID pollution (settings.json / rack.kdl)
    for entry in std::fs::read_dir(dir.path()).expect("read state dir") {
        let path = entry.unwrap().path();
        if path.is_file() {
            let content = std::fs::read_to_string(&path).unwrap_or_default();
            assert!(
                !content.contains("lnx-cli:") && !content.contains("lnx-mcp:"),
                "observer client_id leaked into persisted file {}: {}",
                path.display(),
                content
            );
        }
    }

    ladyland.close().await.unwrap();
    mf_studio.close().await.unwrap();
    service.shutdown().await.unwrap();
}
