//! ペアリングトークン認証済み `"rack"` チャネル（iOS / iPadOS コンパニオン向け Rack 同期 & 操作）。
//! `runtime.hello(...)` は呼ばないため、Mac の「接続アプリ & 履歴」にダミー MIDI クライアントを増やさない。

use std::sync::{Arc, Mutex};
use std::time::Duration;

use lnx_protocol::wire::{
    AssignGear, ClientEntry, DeleteRackProfile, ForgetClient, ForgetGear, GearView, RackView,
    ReorderRack, SaveRackProfile, SelectRackProfile, ServiceInfo, Snapshot, UpdateGearMeta,
};
use lnx_protocol::{AccessError, PROTOCOL_VERSION};
use serde_json::{Value, json};
use tracing::warn;
use unison::network::{MessageType, NetworkError, channel::UnisonChannel};

use crate::gear::{runtime::Runtime, service::snapshot as gear_snapshot};

#[derive(Clone, PartialEq)]
struct RackFingerprint {
    gears: Vec<GearView>,
    clients: Vec<ClientEntry>,
    rack: RackView,
}

impl RackFingerprint {
    fn from_snapshot(snap: &Snapshot) -> Self {
        Self {
            gears: snap.gears.clone(),
            clients: snap.clients.clone(),
            rack: snap.rack.clone(),
        }
    }
}

fn empty_snapshot() -> Snapshot {
    Snapshot {
        sequence: 0,
        protocol_version: PROTOCOL_VERSION,
        server_epoch: String::new(),
        session_id: String::new(),
        service: ServiceInfo {
            version: env!("CARGO_PKG_VERSION").into(),
            executable: String::new(),
        },
        clients: Vec::new(),
        rack: RackView::default(),
        gears: Vec::new(),
    }
}

fn redact_lease_tokens(mut snap: Snapshot) -> Snapshot {
    for gear in &mut snap.gears {
        if let Some(lease) = &mut gear.state.lease {
            lease.token.clear();
        }
    }
    snap
}

fn current_snapshot(runtime: Option<&Arc<Mutex<Runtime>>>) -> Snapshot {
    let snap = match runtime {
        Some(shared) => {
            let rt = shared.lock().expect("runtime mutex poisoned");
            gear_snapshot(&rt, "")
        }
        None => empty_snapshot(),
    };
    redact_lease_tokens(snap)
}

fn error_code(err: &anyhow::Error) -> &'static str {
    match err.downcast_ref::<AccessError>() {
        Some(AccessError::Conflict) => "conflict",
        Some(AccessError::StaleRevision) => "stale_revision",
        Some(AccessError::StaleLease) => "stale_lease",
        Some(AccessError::Pending) => "pending",
        Some(AccessError::AlreadyConnected) => "already_connected",
        Some(AccessError::UnknownGear) => "unknown_gear",
        Some(AccessError::UnknownSession) => "unauthenticated",
        None => "invalid_request",
    }
}

fn action_reply(result: Result<(), anyhow::Error>, snap: &Snapshot) -> Value {
    match result {
        Ok(()) => json!({
            "ok": true,
            "snapshot": snap,
        }),
        Err(err) => json!({
            "ok": false,
            "error_code": error_code(&err),
            "error": err.to_string(),
            "snapshot": snap,
        }),
    }
}

fn run_mutation(
    runtime: Option<&Arc<Mutex<Runtime>>>,
    method: &str,
    payload: Value,
) -> (Value, RackFingerprint) {
    let Some(shared) = runtime else {
        let snap = empty_snapshot();
        let fp = RackFingerprint::from_snapshot(&snap);
        let resp = json!({
            "ok": false,
            "error_code": "unavailable",
            "error": "gear runtime unavailable",
            "snapshot": snap,
        });
        return (resp, fp);
    };

    let mut rt = shared.lock().expect("runtime mutex poisoned");
    let result = (|| -> anyhow::Result<()> {
        match method {
            "AssignGear" => {
                let req: AssignGear = serde_json::from_value(payload)?;
                rt.assign_gear(&req)
            }
            "SelectRackProfile" => {
                let req: SelectRackProfile = serde_json::from_value(payload)?;
                rt.select_rack_profile(&req.name)
            }
            "SaveRackProfile" => {
                let req: SaveRackProfile = serde_json::from_value(payload)?;
                rt.save_rack_profile(&req.name)
            }
            "DeleteRackProfile" => {
                let req: DeleteRackProfile = serde_json::from_value(payload)?;
                rt.delete_rack_profile(&req.name)
            }
            "ReorderRack" => {
                let req: ReorderRack = serde_json::from_value(payload)?;
                rt.reorder_rack(&req.gear_ids)
            }
            "UpdateGearMeta" => {
                let req: UpdateGearMeta = serde_json::from_value(payload)?;
                rt.update_gear_meta(&req)
            }
            "ForgetGear" => {
                let req: ForgetGear = serde_json::from_value(payload)?;
                rt.forget_gear(&req.gear_id)
            }
            "ForgetClient" => {
                let req: ForgetClient = serde_json::from_value(payload)?;
                rt.forget_client(&req.client_id)
            }
            other => {
                warn!(method = %other, "rack: unknown request");
                anyhow::bail!("unknown method: {other}")
            }
        }
    })();

    rt.plan_setup_switches();
    rt.log_flow();
    let snap = redact_lease_tokens(gear_snapshot(&rt, ""));
    let fp = RackFingerprint::from_snapshot(&snap);
    (action_reply(result, &snap), fp)
}

pub async fn serve_rack(
    runtime: Option<Arc<Mutex<Runtime>>>,
    channel: Arc<UnisonChannel>,
) -> Result<(), NetworkError> {
    let mut last_fp: Option<RackFingerprint> = None;
    let mut ticker = tokio::time::interval(Duration::from_millis(250));
    ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

    loop {
        tokio::select! {
            msg = channel.recv() => {
                let msg = match msg {
                    Ok(m) => m,
                    Err(e) if e.is_normal_close() => break Ok(()),
                    Err(e) => break Err(e),
                };
                if msg.msg_type != MessageType::Request {
                    continue;
                }
                let payload = msg.payload_as_value().unwrap_or_default();
                let resp = match msg.method.as_str() {
                    "GetSnapshot" => {
                        let snap = current_snapshot(runtime.as_ref());
                        last_fp = Some(RackFingerprint::from_snapshot(&snap));
                        json!({ "snapshot": snap })
                    }
                    other => {
                        let (reply, fp) = run_mutation(runtime.as_ref(), other, payload);
                        last_fp = Some(fp);
                        reply
                    }
                };
                if let Err(e) = channel.send_response(msg.id, &msg.method, &resp).await {
                    break Err(e);
                }
            }
            _ = ticker.tick() => {
                let snap = current_snapshot(runtime.as_ref());
                let fp = RackFingerprint::from_snapshot(&snap);
                match last_fp.as_ref() {
                    None => {
                        last_fp = Some(fp);
                    }
                    Some(prev) if prev != &fp => {
                        last_fp = Some(fp);
                        let ev = json!({
                            "kind": "state_changed",
                            "snapshot": snap,
                        });
                        if channel.send_event("RackEvent", &ev).await.is_err() {
                            break Ok(());
                        }
                    }
                    Some(_) => {}
                }
            }
        }
    }
}
