//! ConsoleHub — `.luau` × `KDL` Gear Surface の状態正本・実機常時双方向 MIDI 同期・`@Generable` Agent リレー
//! Action: mem_1ChvHW1ooNUMqGpvidBHGQ

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicU64, Ordering},
};
use std::time::Duration;

use lnx_surface::{ControlEdit, SurfaceHost, SurfaceSpec};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::sync::{broadcast, mpsc, oneshot};
use tracing::{info, warn};
use unison::network::{MessageType, NetworkError, channel::UnisonChannel};

pub type MidiSink = Arc<dyn Fn(&str, Vec<Vec<u8>>) + Send + Sync>;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConsoleSnapshot {
    pub gear_id: String,
    pub spec: SurfaceSpec,
    pub values: BTreeMap<String, f64>,
    pub hardware_present: bool,
    pub leased_by_other: Option<String>,
    pub agent_available: bool,
    pub revision: u64,
    pub script_error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", content = "payload", rename_all = "snake_case")]
pub enum ConsoleWireEvent {
    SurfaceChanged {
        snapshot: ConsoleSnapshot,
        summary: Option<String>,
    },
    AgentPrompt {
        request_id: String,
        gear_id: String,
        prompt: String,
        locale: String,
        snapshot: ConsoleSnapshot,
    },
    CheckCallPrompt {
        request_id: String,
        prefix: String,
        locale: String,
    },
}

struct GearConsoleSlot {
    host: SurfaceHost,
    hardware_present: bool,
    leased_by_other: Option<String>,
}

struct SubmittedAgentPlan {
    ok: bool,
    reply: String,
    edits: Vec<ControlEdit>,
    error: Option<String>,
}

struct SubmittedCallCheck {
    ok: bool,
    addressed: bool,
    probability: Option<f64>,
    provider: String,
    error: Option<String>,
}

#[derive(Debug, Clone)]
pub struct ApplyEditsError {
    pub message: String,
    pub snapshot: Option<Box<ConsoleSnapshot>>,
}

#[derive(Debug, Clone)]
pub struct AskAgentOutcome {
    pub ok: bool,
    pub reply: String,
    pub summary: String,
    pub error: Option<String>,
    pub snapshot: Option<ConsoleSnapshot>,
}

pub struct ConsoleHub {
    surfaces_dir: PathBuf,
    slots: Mutex<BTreeMap<String, GearConsoleSlot>>,
    midi_sink: Mutex<Option<MidiSink>>,
    events_tx: broadcast::Sender<ConsoleWireEvent>,
    agent_tx: Mutex<Option<(u64, mpsc::UnboundedSender<ConsoleWireEvent>)>>,
    pending_requests: Mutex<BTreeMap<String, oneshot::Sender<SubmittedAgentPlan>>>,
    pending_call_checks: Mutex<BTreeMap<String, oneshot::Sender<SubmittedCallCheck>>>,
    next_conn_id: AtomicU64,
}

impl ConsoleHub {
    pub fn new(surfaces_dir: PathBuf) -> anyhow::Result<Arc<Self>> {
        let _ = std::fs::create_dir_all(&surfaces_dir);
        let l6max_host = SurfaceHost::new(surfaces_dir.clone(), "l6max")?;
        let mut initial = BTreeMap::new();
        initial.insert(
            "l6max".to_string(),
            GearConsoleSlot {
                host: l6max_host,
                hardware_present: false,
                leased_by_other: None,
            },
        );
        // ユーザーが追加したカスタム <gear_id>.kdl も起動時に自動認識する
        if let Ok(entries) = std::fs::read_dir(&surfaces_dir) {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.extension().and_then(|e| e.to_str()) == Some("kdl")
                    && let Some(stem) = path.file_stem().and_then(|s| s.to_str())
                    && !stem.starts_with('.')
                    && !initial.contains_key(stem)
                {
                    match SurfaceHost::new(surfaces_dir.clone(), stem) {
                        Ok(host) => {
                            initial.insert(
                                stem.to_string(),
                                GearConsoleSlot {
                                    host,
                                    hardware_present: false,
                                    leased_by_other: None,
                                },
                            );
                        }
                        Err(e) => warn!(
                            surface = %stem,
                            err = %e,
                            "console: failed to load custom surface"
                        ),
                    }
                }
            }
        }
        let (events_tx, _) = broadcast::channel(64);
        Ok(Arc::new(Self {
            surfaces_dir,
            slots: Mutex::new(initial),
            midi_sink: Mutex::new(None),
            events_tx,
            agent_tx: Mutex::new(None),
            pending_requests: Mutex::new(BTreeMap::new()),
            pending_call_checks: Mutex::new(BTreeMap::new()),
            next_conn_id: AtomicU64::new(1),
        }))
    }

    pub fn in_memory() -> Arc<Self> {
        let fallback_dir =
            std::env::temp_dir().join(format!("lnx-surfaces-{}", uuid::Uuid::new_v4()));
        Self::new(fallback_dir).expect("builtin l6max surface must always compile")
    }

    pub fn managed_gear_ids(&self) -> Vec<String> {
        self.slots
            .lock()
            .expect("console slots poisoned")
            .keys()
            .cloned()
            .collect()
    }

    pub fn subscribe(&self) -> broadcast::Receiver<ConsoleWireEvent> {
        self.events_tx.subscribe()
    }

    pub fn all_snapshots(&self) -> BTreeMap<String, ConsoleSnapshot> {
        let agent_available = self.is_agent_available();
        let slots = self.slots.lock().expect("console slots poisoned");
        slots
            .iter()
            .map(|(id, slot)| {
                (
                    id.clone(),
                    Self::build_snapshot_locked(slot, id, agent_available),
                )
            })
            .collect()
    }

    pub fn set_midi_sink(&self, sink: MidiSink) {
        *self.midi_sink.lock().expect("midi_sink lock poisoned") = Some(sink);
    }

    fn is_agent_available(&self) -> bool {
        self.agent_tx
            .lock()
            .expect("agent_tx lock poisoned")
            .as_ref()
            .is_some_and(|(_, tx)| !tx.is_closed())
    }

    fn build_snapshot_locked(
        slot: &GearConsoleSlot,
        gear_id: &str,
        agent_available: bool,
    ) -> ConsoleSnapshot {
        ConsoleSnapshot {
            gear_id: gear_id.to_string(),
            spec: slot.host.instance().spec().clone(),
            values: slot.host.instance().values().clone(),
            hardware_present: slot.hardware_present,
            leased_by_other: slot.leased_by_other.clone(),
            agent_available,
            revision: slot.host.revision(),
            script_error: slot.host.last_error().map(ToOwned::to_owned),
        }
    }

    pub fn snapshot(&self, gear_id: &str) -> Result<ConsoleSnapshot, String> {
        let agent_available = self.is_agent_available();
        let mut slots = self.slots.lock().expect("console slots poisoned");
        if !slots.contains_key(gear_id) {
            // 後から surfaces/<gear_id>.kdl が追加された場合の動的ロード
            if let Ok(host) = SurfaceHost::new(self.surfaces_dir.clone(), gear_id) {
                slots.insert(
                    gear_id.to_string(),
                    GearConsoleSlot {
                        host,
                        hardware_present: false,
                        leased_by_other: None,
                    },
                );
            }
        }
        let slot = slots
            .get(gear_id)
            .ok_or_else(|| format!("未登録の Surface です: {gear_id}"))?;
        Ok(Self::build_snapshot_locked(slot, gear_id, agent_available))
    }

    pub fn set_hardware_status(
        &self,
        gear_id: &str,
        present: bool,
        leased_by_other: Option<String>,
    ) {
        let agent_available = self.is_agent_available();
        let changed_snap = {
            let mut slots = self.slots.lock().expect("console slots poisoned");
            let Some(slot) = slots.get_mut(gear_id) else {
                return;
            };
            if slot.hardware_present == present && slot.leased_by_other == leased_by_other {
                return;
            }
            slot.hardware_present = present;
            slot.leased_by_other = leased_by_other;
            slot.host.bump_revision();
            Self::build_snapshot_locked(slot, gear_id, agent_available)
        };
        let _ = self.events_tx.send(ConsoleWireEvent::SurfaceChanged {
            snapshot: changed_snap,
            summary: None,
        });
    }

    pub fn observe_hardware_midi(&self, gear_id: &str, bytes: &[u8]) -> bool {
        let agent_available = self.is_agent_available();
        let maybe_snap = {
            let mut slots = self.slots.lock().expect("console slots poisoned");
            let Some(slot) = slots.get_mut(gear_id) else {
                return false;
            };
            let changed = slot.host.instance_mut().observe_midi(bytes);
            if changed.is_empty() {
                return false;
            }
            slot.host.bump_revision();
            Some(Self::build_snapshot_locked(slot, gear_id, agent_available))
        };
        if let Some(snapshot) = maybe_snap {
            let _ = self.events_tx.send(ConsoleWireEvent::SurfaceChanged {
                snapshot,
                summary: None,
            });
            return true;
        }
        false
    }

    pub fn poll_hot_reload(&self) -> bool {
        let agent_available = self.is_agent_available();
        let mut notifications = Vec::new();
        {
            let mut slots = self.slots.lock().expect("console slots poisoned");
            for (gear_id, slot) in slots.iter_mut() {
                let prev_err = slot.host.last_error().map(ToOwned::to_owned);
                let reloaded = slot.host.reload_if_changed();
                let cur_err = slot.host.last_error().map(ToOwned::to_owned);
                if reloaded || prev_err != cur_err {
                    notifications.push(Self::build_snapshot_locked(slot, gear_id, agent_available));
                }
            }
        }
        let any = !notifications.is_empty();
        for snapshot in notifications {
            let _ = self.events_tx.send(ConsoleWireEvent::SurfaceChanged {
                snapshot,
                summary: Some("Surface script hot-reloaded".into()),
            });
        }
        any
    }

    pub fn apply_edits(
        &self,
        gear_id: &str,
        edits: &[ControlEdit],
    ) -> Result<(String, ConsoleSnapshot), ApplyEditsError> {
        let agent_available = self.is_agent_available();
        let (summary, frames, should_send_hw, snapshot) = {
            let mut slots = self.slots.lock().expect("console slots poisoned");
            let Some(slot) = slots.get_mut(gear_id) else {
                return Err(ApplyEditsError {
                    message: format!("未知の Surface: {gear_id}"),
                    snapshot: None,
                });
            };
            if let Some(ref owner) = slot.leased_by_other {
                let snap = Self::build_snapshot_locked(slot, gear_id, agent_available);
                return Err(ApplyEditsError {
                    message: format!("{gear_id} は現在 {owner} が排他 lease 使用中です"),
                    snapshot: Some(Box::new(snap)),
                });
            }
            let outcome = match slot.host.instance_mut().apply_edits(edits) {
                Ok(out) => out,
                Err(err) => {
                    let snap = Self::build_snapshot_locked(slot, gear_id, agent_available);
                    return Err(ApplyEditsError {
                        message: err.to_string(),
                        snapshot: Some(Box::new(snap)),
                    });
                }
            };
            slot.host.bump_revision();
            let snap = Self::build_snapshot_locked(slot, gear_id, agent_available);
            (
                outcome.summaries.join(" / "),
                outcome.midi_frames,
                slot.hardware_present,
                snap,
            )
        };

        if should_send_hw
            && !frames.is_empty()
            && let Some(sink) = self.midi_sink.lock().expect("midi_sink poisoned").clone()
        {
            sink(gear_id, frames);
        }

        let _ = self.events_tx.send(ConsoleWireEvent::SurfaceChanged {
            snapshot: snapshot.clone(),
            summary: if summary.is_empty() {
                None
            } else {
                Some(summary.clone())
            },
        });
        Ok((summary, snapshot))
    }

    fn register_agent(&self, conn_id: u64, tx: mpsc::UnboundedSender<ConsoleWireEvent>) {
        *self.agent_tx.lock().expect("agent_tx poisoned") = Some((conn_id, tx));
        self.broadcast_all_snapshots();
    }

    fn unregister_agent_if_current(&self, conn_id: u64) {
        let mut guard = self.agent_tx.lock().expect("agent_tx poisoned");
        if guard.as_ref().is_some_and(|(id, _)| *id == conn_id) {
            *guard = None;
            drop(guard);
            self.broadcast_all_snapshots();
        }
    }

    fn broadcast_all_snapshots(&self) {
        let agent_available = self.is_agent_available();
        let snaps: Vec<_> = {
            let mut slots = self.slots.lock().expect("console slots poisoned");
            slots
                .iter_mut()
                .map(|(id, slot)| {
                    slot.host.bump_revision();
                    Self::build_snapshot_locked(slot, id, agent_available)
                })
                .collect()
        };
        for snapshot in snaps {
            let _ = self.events_tx.send(ConsoleWireEvent::SurfaceChanged {
                snapshot,
                summary: None,
            });
        }
    }

    pub async fn ask_agent(
        &self,
        gear_id: &str,
        prompt: String,
        locale: String,
    ) -> AskAgentOutcome {
        let snap = match self.snapshot(gear_id) {
            Ok(s) => s,
            Err(err) => {
                return AskAgentOutcome {
                    ok: false,
                    reply: String::new(),
                    summary: String::new(),
                    error: Some(err),
                    snapshot: None,
                };
            }
        };

        let agent_sender = self
            .agent_tx
            .lock()
            .expect("agent_tx poisoned")
            .as_ref()
            .map(|(_, tx)| tx.clone());
        let Some(agent_sender) = agent_sender else {
            return AskAgentOutcome {
                ok: false,
                reply: String::new(),
                summary: String::new(),
                error: Some("agent_unavailable".into()),
                snapshot: Some(snap),
            };
        };

        let request_id = uuid::Uuid::new_v4().to_string();
        let (tx, rx) = oneshot::channel();
        self.pending_requests
            .lock()
            .expect("pending_requests poisoned")
            .insert(request_id.clone(), tx);

        if agent_sender
            .send(ConsoleWireEvent::AgentPrompt {
                request_id: request_id.clone(),
                gear_id: gear_id.to_string(),
                prompt,
                locale,
                snapshot: snap.clone(),
            })
            .is_err()
        {
            self.pending_requests
                .lock()
                .expect("pending_requests poisoned")
                .remove(&request_id);
            return AskAgentOutcome {
                ok: false,
                reply: String::new(),
                summary: String::new(),
                error: Some("agent_unavailable".into()),
                snapshot: Some(snap),
            };
        }

        match tokio::time::timeout(Duration::from_secs(15), rx).await {
            Ok(Ok(plan)) => {
                if !plan.ok {
                    return AskAgentOutcome {
                        ok: false,
                        reply: plan.reply,
                        summary: String::new(),
                        error: Some(plan.error.unwrap_or_else(|| "agent_error".into())),
                        snapshot: self.snapshot(gear_id).ok(),
                    };
                }
                if plan.edits.is_empty() {
                    return AskAgentOutcome {
                        ok: true,
                        reply: plan.reply,
                        summary: String::new(),
                        error: None,
                        snapshot: self.snapshot(gear_id).ok(),
                    };
                }
                match self.apply_edits(gear_id, &plan.edits) {
                    Ok((summary, updated)) => AskAgentOutcome {
                        ok: true,
                        reply: if plan.reply.is_empty() {
                            summary.clone()
                        } else {
                            plan.reply
                        },
                        summary,
                        error: None,
                        snapshot: Some(updated),
                    },
                    Err(err) => AskAgentOutcome {
                        ok: false,
                        reply: plan.reply,
                        summary: String::new(),
                        error: Some(err.message),
                        snapshot: err.snapshot.map(|b| *b),
                    },
                }
            }
            _ => {
                self.pending_requests
                    .lock()
                    .expect("pending_requests poisoned")
                    .remove(&request_id);
                AskAgentOutcome {
                    ok: false,
                    reply: String::new(),
                    summary: String::new(),
                    error: Some("agent_timeout".into()),
                    snapshot: self.snapshot(gear_id).ok(),
                }
            }
        }
    }
}

pub async fn serve_console(
    hub: Arc<ConsoleHub>,
    channel: Arc<UnisonChannel>,
) -> Result<(), NetworkError> {
    let conn_id = hub.next_conn_id.fetch_add(1, Ordering::Relaxed);
    let mut broadcast_rx = hub.events_tx.subscribe();
    let (direct_tx, mut direct_rx) = mpsc::unbounded_channel::<ConsoleWireEvent>();

    let sender_ch = Arc::clone(&channel);
    let pusher = tokio::spawn(async move {
        loop {
            let ev = tokio::select! {
                b = broadcast_rx.recv() => match b {
                    Ok(ev) => ev,
                    Err(broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(broadcast::error::RecvError::Closed) => break,
                },
                d = direct_rx.recv() => match d {
                    Some(ev) => ev,
                    None => break,
                },
            };
            if let Ok(val) = serde_json::to_value(&ev)
                && sender_ch.send_event("ConsoleEvent", &val).await.is_err()
            {
                break;
            }
        }
    });

    let result = loop {
        match channel.recv().await {
            Ok(msg) if msg.msg_type == MessageType::Request => {
                let payload = msg.payload_as_value().unwrap_or_default();
                let response =
                    handle_request(&hub, conn_id, &direct_tx, &msg.method, payload).await;
                if let Err(e) = channel.send_response(msg.id, &msg.method, &response).await {
                    break Err(e);
                }
            }
            Ok(_) => continue,
            Err(e) if e.is_normal_close() => break Ok(()),
            Err(e) => break Err(e),
        }
    };

    pusher.abort();
    hub.unregister_agent_if_current(conn_id);
    result
}

fn parse_optional_edits(payload: &Value) -> Result<Vec<ControlEdit>, String> {
    match payload.get("edits") {
        None | Some(Value::Null) => Ok(Vec::new()),
        Some(v) => serde_json::from_value(v.clone()).map_err(|e| format!("invalid edits: {e}")),
    }
}

async fn handle_request(
    hub: &Arc<ConsoleHub>,
    conn_id: u64,
    direct_tx: &mpsc::UnboundedSender<ConsoleWireEvent>,
    method: &str,
    payload: Value,
) -> Value {
    match method {
        "GetSurface" => {
            let gear_id = payload
                .get("gear_id")
                .and_then(|v| v.as_str())
                .unwrap_or("l6max");
            match hub.snapshot(gear_id) {
                Ok(snap) => json!({ "snapshot": snap }),
                Err(err) => json!({ "error": err, "snapshot": Value::Null }),
            }
        }
        "ApplyEdits" => {
            let gear_id = payload
                .get("gear_id")
                .and_then(|v| v.as_str())
                .unwrap_or("l6max");
            let edits = match parse_optional_edits(&payload) {
                Ok(edits) => edits,
                Err(err) => {
                    return json!({
                        "ok": false,
                        "summary": "",
                        "error": err,
                        "snapshot": hub.snapshot(gear_id).ok(),
                    });
                }
            };
            match hub.apply_edits(gear_id, &edits) {
                Ok((summary, snap)) => json!({
                    "ok": true,
                    "summary": summary,
                    "snapshot": snap,
                }),
                Err(err) => json!({
                    "ok": false,
                    "summary": "",
                    "error": err.message,
                    "snapshot": err.snapshot,
                }),
            }
        }
        "RegisterAgent" => {
            let name = payload
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("Mac Agent");
            info!("console: @Generable Agent registered ({name}, conn #{conn_id})");
            hub.register_agent(conn_id, direct_tx.clone());
            json!({ "ok": true })
        }
        "SubmitAgentPlan" => {
            let request_id = payload
                .get("request_id")
                .and_then(|v| v.as_str())
                .unwrap_or_default()
                .to_string();
            let ok = payload.get("ok").and_then(|v| v.as_bool()).unwrap_or(false);
            let reply = payload
                .get("reply")
                .and_then(|v| v.as_str())
                .unwrap_or_default()
                .to_string();
            let error = payload
                .get("error")
                .and_then(|v| v.as_str())
                .map(ToOwned::to_owned);
            let edits = match parse_optional_edits(&payload) {
                Ok(edits) => edits,
                Err(err) => {
                    if let Some(tx) = hub
                        .pending_requests
                        .lock()
                        .expect("pending_requests poisoned")
                        .remove(&request_id)
                    {
                        let _ = tx.send(SubmittedAgentPlan {
                            ok: false,
                            reply: String::new(),
                            edits: Vec::new(),
                            error: Some(err.clone()),
                        });
                    }
                    return json!({ "ok": false, "error": err });
                }
            };

            let tx = hub
                .pending_requests
                .lock()
                .expect("pending_requests poisoned")
                .remove(&request_id);
            if let Some(tx) = tx {
                let _ = tx.send(SubmittedAgentPlan {
                    ok,
                    reply,
                    edits,
                    error,
                });
                json!({ "ok": true })
            } else {
                json!({ "ok": false })
            }
        }
        "AskAgent" => {
            let gear_id = payload
                .get("gear_id")
                .and_then(|v| v.as_str())
                .unwrap_or("l6max")
                .to_string();
            let prompt = payload
                .get("prompt")
                .and_then(|v| v.as_str())
                .unwrap_or_default()
                .trim()
                .to_string();
            let locale = payload
                .get("locale")
                .and_then(|v| v.as_str())
                .unwrap_or("ja")
                .to_string();

            let out = hub.ask_agent(&gear_id, prompt, locale).await;
            let mut resp = json!({
                "ok": out.ok,
                "reply": out.reply,
                "summary": out.summary,
                "snapshot": out.snapshot,
            });
            if let Some(err) = out.error {
                resp["error"] = json!(err);
            }
            resp
        }
        "SubmitCallCheck" => {
            let request_id = payload
                .get("request_id")
                .and_then(|v| v.as_str())
                .unwrap_or_default()
                .to_string();
            let ok = payload.get("ok").and_then(|v| v.as_bool()).unwrap_or(false);
            let addressed = payload
                .get("addressed")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let probability = payload.get("probability").and_then(|v| v.as_f64());
            let provider = payload
                .get("provider")
                .and_then(|v| v.as_str())
                .unwrap_or("generable")
                .to_string();
            let error = payload
                .get("error")
                .and_then(|v| v.as_str())
                .map(ToOwned::to_owned);

            let tx = hub
                .pending_call_checks
                .lock()
                .expect("pending_call_checks poisoned")
                .remove(&request_id);
            if let Some(tx) = tx {
                let _ = tx.send(SubmittedCallCheck {
                    ok,
                    addressed,
                    probability,
                    provider,
                    error,
                });
                json!({ "ok": true })
            } else {
                json!({ "ok": false })
            }
        }
        "CheckCall" => {
            let prefix = payload
                .get("prefix")
                .and_then(|v| v.as_str())
                .unwrap_or_default()
                .trim()
                .to_string();
            let locale = payload
                .get("locale")
                .and_then(|v| v.as_str())
                .unwrap_or("ja")
                .to_string();

            let agent_sender = hub
                .agent_tx
                .lock()
                .expect("agent_tx poisoned")
                .as_ref()
                .map(|(_, tx)| tx.clone());
            let Some(agent_sender) = agent_sender else {
                return json!({
                    "ok": false,
                    "addressed": false,
                    "probability": Value::Null,
                    "provider": "unavailable",
                    "error": "agent_unavailable",
                });
            };

            let request_id = uuid::Uuid::new_v4().to_string();
            let (tx, rx) = oneshot::channel();
            hub.pending_call_checks
                .lock()
                .expect("pending_call_checks poisoned")
                .insert(request_id.clone(), tx);

            if agent_sender
                .send(ConsoleWireEvent::CheckCallPrompt {
                    request_id: request_id.clone(),
                    prefix,
                    locale,
                })
                .is_err()
            {
                hub.pending_call_checks
                    .lock()
                    .expect("pending_call_checks poisoned")
                    .remove(&request_id);
                return json!({
                    "ok": false,
                    "addressed": false,
                    "probability": Value::Null,
                    "provider": "unavailable",
                    "error": "agent_unavailable",
                });
            }

            match tokio::time::timeout(Duration::from_secs(4), rx).await {
                Ok(Ok(res)) => json!({
                    "ok": res.ok,
                    "addressed": res.addressed,
                    "probability": res.probability,
                    "provider": res.provider,
                    "error": res.error,
                }),
                _ => {
                    hub.pending_call_checks
                        .lock()
                        .expect("pending_call_checks poisoned")
                        .remove(&request_id);
                    json!({
                        "ok": false,
                        "addressed": false,
                        "probability": Value::Null,
                        "provider": "timeout",
                        "error": "agent_timeout",
                    })
                }
            }
        }
        other => {
            warn!(method = %other, "console: unknown request");
            json!({ "ok": false, "error": format!("unknown method: {other}") })
        }
    }
}
