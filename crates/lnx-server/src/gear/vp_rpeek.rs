//! Unison `"vp-rpeek"` チャネル（Vantage Point 汎用 R-Peek Plugin Host 向け宣言的 UI 配信）。
//! Action: mem_1Ci22EfJdByiBi5Ybr1Zga (docs/spec/04-vp-rpeek-plugin.md, docs/design/06-vp-rpeek-plugin.md)

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use lnx_protocol::AccessError;
use lnx_protocol::wire::{GearView, ProtocolError, SetEnabled};
use lnx_surface::{ControlEdit, EditMode};
use lnx_vp_plugin::{
    DispatchActionReply, DispatchActionRequest, LnxAction, NoticeTone, PaneChangedEvent,
    PaneNotice, PaneSnapshot, PendingTakeover, RPEEK_PROTOCOL_VERSION, RpeekHello, RpeekReply,
    RpeekSessionState, SurfaceViewInput, build_lnx_pane,
};
use tokio::sync::broadcast::error::RecvError;
use unison::network::{MessageType, NetworkError, channel::UnisonChannel};

use crate::console::{ConsoleHub, ConsoleSnapshot, ConsoleWireEvent};
use crate::gear::{runtime::Runtime, service::snapshot as gear_snapshot};

#[derive(PartialEq)]
struct StateFingerprint {
    gears: Vec<GearView>,
    surface_revs: Vec<(String, u64, bool, Option<String>)>,
    session_rev: u64,
}

pub async fn serve_vp_rpeek(
    runtime: Arc<Mutex<Runtime>>,
    console: Option<Arc<ConsoleHub>>,
    auth_token: String,
    channel: UnisonChannel,
) -> Result<(), NetworkError> {
    let mut authenticated = false;
    let mut session = RpeekSessionState::default();
    let mut last_fingerprint: Option<StateFingerprint> = None;
    let mut emitted_revision = 0_u64;

    let mut console_rx = console.as_ref().map(|c| c.subscribe());
    let mut ticker = tokio::time::interval(Duration::from_millis(200));
    ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

    loop {
        tokio::select! {
            msg = channel.recv() => {
                let Ok(msg) = msg else { break; };
                if msg.msg_type != MessageType::Request {
                    continue;
                }
                let payload = msg.payload_as_value().unwrap_or_default();

                if !authenticated && msg.method != "Hello" {
                    let reply = rpeek_error("unauthenticated", "Hello is required");
                    if channel.send_response(msg.id, &msg.method, &reply).await.is_err() {
                        break;
                    }
                    continue;
                }

                match msg.method.as_str() {
                    "Hello" => {
                        let parsed: Result<RpeekHello, _> = serde_json::from_value(payload);
                        let reply = match parsed {
                            Ok(hello) if hello.auth_token != auth_token => {
                                rpeek_error("unauthenticated", "invalid auth token")
                            }
                            Ok(hello) if hello.protocol_version != RPEEK_PROTOCOL_VERSION => {
                                rpeek_error("incompatible_version", "unsupported vp-rpeek protocol version")
                            }
                            Ok(hello)
                                if hello.client_id.trim().is_empty()
                                    || hello.client_id.len() > 128
                                    || hello.client_id.chars().any(char::is_control) =>
                            {
                                rpeek_error("invalid_request", "invalid client_id")
                            }
                            Ok(hello) => {
                                authenticated = true;
                                session.client_id = hello.client_id;
                                let (mut pane, fp) =
                                    project_current(&runtime, console.as_deref(), &mut session);
                                emitted_revision += 1;
                                pane.revision = emitted_revision;
                                last_fingerprint = Some(fp);
                                RpeekReply {
                                    pane: Some(pane),
                                    error: None,
                                }
                            }
                            Err(err) => rpeek_error("invalid_request", &err.to_string()),
                        };
                        if channel.send_response(msg.id, &msg.method, &reply).await.is_err() {
                            break;
                        }
                    }
                    "GetPane" => {
                        let (mut pane, fp) =
                            project_current(&runtime, console.as_deref(), &mut session);
                        if last_fingerprint.as_ref() != Some(&fp) || emitted_revision == 0 {
                            emitted_revision += 1;
                            last_fingerprint = Some(fp);
                        }
                        pane.revision = emitted_revision;
                        let reply = RpeekReply {
                            pane: Some(pane),
                            error: None,
                        };
                        if channel.send_response(msg.id, &msg.method, &reply).await.is_err() {
                            break;
                        }
                    }
                    "DispatchAction" => {
                        let (mut reply, fp) = handle_dispatch_action(
                            &runtime,
                            console.as_deref(),
                            &mut session,
                            payload,
                        )
                        .await;
                        emitted_revision += 1;
                        reply.pane.revision = emitted_revision;
                        last_fingerprint = Some(fp);
                        if channel.send_response(msg.id, &msg.method, &reply).await.is_err() {
                            break;
                        }
                    }
                    other => {
                        let reply = rpeek_error("unknown_method", &format!("unknown method: {other}"));
                        if channel.send_response(msg.id, &msg.method, &reply).await.is_err() {
                            break;
                        }
                    }
                }
            }
            ev = async {
                match console_rx.as_mut() {
                    Some(rx) => rx.recv().await,
                    None => std::future::pending().await,
                }
            }, if authenticated => {
                let summary = match ev {
                    Ok(ConsoleWireEvent::SurfaceChanged { summary, .. }) => summary,
                    Ok(_) => continue,
                    Err(RecvError::Lagged(_)) => None,
                    Err(RecvError::Closed) => {
                        console_rx = None;
                        continue;
                    }
                };
                let (mut pane, fp) = project_current(&runtime, console.as_deref(), &mut session);
                if last_fingerprint.as_ref() != Some(&fp) {
                    emitted_revision += 1;
                    pane.revision = emitted_revision;
                    last_fingerprint = Some(fp);
                    let push = PaneChangedEvent { pane, summary };
                    if channel.send_event("PaneChanged", &push).await.is_err() {
                        break;
                    }
                }
            }
            _ = ticker.tick(), if authenticated => {
                let (mut pane, fp) = project_current(&runtime, console.as_deref(), &mut session);
                if last_fingerprint.as_ref() != Some(&fp) {
                    emitted_revision += 1;
                    pane.revision = emitted_revision;
                    last_fingerprint = Some(fp);
                    let push = PaneChangedEvent { pane, summary: None };
                    if channel.send_event("PaneChanged", &push).await.is_err() {
                        break;
                    }
                }
            }
        }
    }

    Ok(())
}

fn rpeek_error(code: &str, message: &str) -> RpeekReply {
    RpeekReply {
        pane: None,
        error: Some(ProtocolError {
            code: code.to_string(),
            message: message.to_string(),
        }),
    }
}

fn project_current(
    runtime: &Arc<Mutex<Runtime>>,
    console: Option<&ConsoleHub>,
    session: &mut RpeekSessionState,
) -> (PaneSnapshot, StateFingerprint) {
    let gear_snap = {
        let rt = runtime.lock().expect("runtime mutex poisoned");
        let resolved_sess = rt
            .broker
            .session_for_client(&session.client_id)
            .unwrap_or("")
            .to_string();
        session.gear_session_id = resolved_sess.clone();
        // 古くなった Takeover バナーは実態に合わせて自動で外す
        if let Some(ref pending) = session.pending_takeover {
            let still_conflicting = rt.broker.gears.get(&pending.gear_id).is_some_and(|g| {
                g.assignment.client_id.is_some()
                    && g.assignment.client_id.as_deref() != Some(session.client_id.as_str())
            });
            if !still_conflicting {
                session.pending_takeover = None;
            }
        }
        gear_snapshot(&rt, &resolved_sess)
    };

    let console_snaps: BTreeMap<String, ConsoleSnapshot> =
        console.map(ConsoleHub::all_snapshots).unwrap_or_default();
    let surface_revs: Vec<_> = console_snaps
        .iter()
        .map(|(id, s)| {
            (
                id.clone(),
                s.revision,
                s.agent_available,
                s.script_error.clone(),
            )
        })
        .collect();

    let surface_inputs: BTreeMap<String, SurfaceViewInput<'_>> = console_snaps
        .iter()
        .map(|(id, s)| {
            (
                id.clone(),
                SurfaceViewInput {
                    gear_id: s.gear_id.as_str(),
                    spec: &s.spec,
                    values: &s.values,
                    agent_available: s.agent_available,
                    revision: s.revision,
                    script_error: s.script_error.as_deref(),
                },
            )
        })
        .collect();

    let pane = build_lnx_pane(session, &gear_snap, &surface_inputs);
    let fp = StateFingerprint {
        gears: gear_snap.gears,
        surface_revs,
        session_rev: session.revision,
    };
    (pane, fp)
}

async fn handle_dispatch_action(
    runtime: &Arc<Mutex<Runtime>>,
    console: Option<&ConsoleHub>,
    session: &mut RpeekSessionState,
    payload: serde_json::Value,
) -> (DispatchActionReply, StateFingerprint) {
    let req: DispatchActionRequest = match serde_json::from_value(payload) {
        Ok(r) => r,
        Err(err) => {
            let (pane, fp) = project_current(runtime, console, session);
            return (
                DispatchActionReply {
                    ok: false,
                    notice: None,
                    error: Some(format!("invalid DispatchAction payload: {err}")),
                    pane,
                },
                fp,
            );
        }
    };

    let action = match LnxAction::parse(&req) {
        Ok(a) => a,
        Err(err) => {
            let (pane, fp) = project_current(runtime, console, session);
            return (
                DispatchActionReply {
                    ok: false,
                    notice: None,
                    error: Some(err.to_string()),
                    pane,
                },
                fp,
            );
        }
    };

    let mut ok = true;
    let mut notice: Option<String> = None;
    let mut error: Option<String> = None;
    session.last_notice = None;

    match action {
        LnxAction::SelectGear { gear_id } => {
            session.selected_gear_id = Some(gear_id);
            session.pending_takeover = None;
            session.revision = session.revision.wrapping_add(1);
        }
        LnxAction::SelectSection { section } => {
            session.selected_section = section;
            session.revision = session.revision.wrapping_add(1);
        }
        LnxAction::CancelTakeover => {
            session.pending_takeover = None;
            session.revision = session.revision.wrapping_add(1);
        }
        LnxAction::SetLease { gear_id, enabled } => {
            let mut rt = runtime.lock().expect("runtime mutex poisoned");
            let cur_info = rt.broker.gears.get(&gear_id).map(|g| {
                (
                    g.name.clone(),
                    g.assignment.revision,
                    g.assignment.client_id.clone(),
                )
            });
            match cur_info {
                Some((gear_name, rev, owner)) => {
                    let res = rt.set_enabled_for_client(
                        &session.client_id,
                        &SetEnabled {
                            gear_id: gear_id.clone(),
                            enabled,
                            expected_revision: rev,
                            takeover: false,
                        },
                    );
                    rt.plan_setup_switches();
                    rt.log_flow();
                    match res {
                        Ok(()) => {
                            session.pending_takeover = None;
                            session.revision = session.revision.wrapping_add(1);
                        }
                        Err(err)
                            if matches!(
                                err.downcast_ref::<AccessError>(),
                                Some(AccessError::Conflict)
                            ) =>
                        {
                            session.pending_takeover = Some(PendingTakeover {
                                gear_id,
                                gear_name,
                                owner: owner.unwrap_or_else(|| "他アプリ".into()),
                                expected_revision: rev,
                            });
                            session.revision = session.revision.wrapping_add(1);
                            notice = Some("他アプリが使用中のため確認が必要です".into());
                        }
                        Err(err) => {
                            ok = false;
                            let msg = err.to_string();
                            session.last_notice = Some(PaneNotice {
                                tone: NoticeTone::Error,
                                message: msg.clone(),
                            });
                            session.revision = session.revision.wrapping_add(1);
                            error = Some(msg);
                        }
                    }
                }
                None => {
                    ok = false;
                    error = Some(format!("unknown gear: {gear_id}"));
                }
            }
        }
        LnxAction::ConfirmTakeover { gear_id } => {
            let mut rt = runtime.lock().expect("runtime mutex poisoned");
            let expected_rev = session
                .pending_takeover
                .as_ref()
                .filter(|p| p.gear_id == gear_id)
                .map(|p| p.expected_revision)
                .or_else(|| rt.broker.gears.get(&gear_id).map(|g| g.assignment.revision));
            match expected_rev {
                Some(rev) => {
                    let res = rt.set_enabled_for_client(
                        &session.client_id,
                        &SetEnabled {
                            gear_id,
                            enabled: true,
                            expected_revision: rev,
                            takeover: true,
                        },
                    );
                    rt.plan_setup_switches();
                    rt.log_flow();
                    session.pending_takeover = None;
                    session.revision = session.revision.wrapping_add(1);
                    if let Err(err) = res {
                        ok = false;
                        let msg = err.to_string();
                        session.last_notice = Some(PaneNotice {
                            tone: NoticeTone::Error,
                            message: msg.clone(),
                        });
                        error = Some(msg);
                    } else {
                        notice = Some("Lease を引き継ぎました".into());
                    }
                }
                None => {
                    ok = false;
                    error = Some(format!("unknown gear: {gear_id}"));
                }
            }
        }
        LnxAction::SetSurfaceControl {
            gear_id,
            control_id,
            value,
        }
        | LnxAction::TriggerSurfaceControl {
            gear_id,
            control_id,
            value,
        } => match console {
            Some(hub) => {
                match hub.apply_edits(
                    &gear_id,
                    &[ControlEdit {
                        control_id,
                        mode: EditMode::Set,
                        value,
                    }],
                ) {
                    Ok((summary, _)) => {
                        if !summary.is_empty() {
                            notice = Some(summary);
                        }
                    }
                    Err(err) => {
                        ok = false;
                        session.last_notice = Some(PaneNotice {
                            tone: NoticeTone::Error,
                            message: err.message.clone(),
                        });
                        session.revision = session.revision.wrapping_add(1);
                        error = Some(err.message);
                    }
                }
            }
            None => {
                ok = false;
                error = Some("ConsoleHub is not enabled".into());
            }
        },
        LnxAction::AskAgent { gear_id, prompt } => match console {
            Some(hub) => {
                let out = hub.ask_agent(&gear_id, prompt, "ja".into()).await;
                if out.ok {
                    if !out.reply.is_empty() {
                        session.last_agent_reply = Some(out.reply.clone());
                        notice = Some(out.reply);
                    } else if !out.summary.is_empty() {
                        session.last_agent_reply = Some(out.summary.clone());
                        notice = Some(out.summary);
                    }
                    session.revision = session.revision.wrapping_add(1);
                } else {
                    ok = false;
                    let msg = out.error.unwrap_or_else(|| "agent_error".into());
                    session.last_notice = Some(PaneNotice {
                        tone: NoticeTone::Warning,
                        message: format!("リンク応答不可: {msg}"),
                    });
                    session.revision = session.revision.wrapping_add(1);
                    error = Some(msg);
                }
            }
            None => {
                ok = false;
                error = Some("ConsoleHub is not enabled".into());
            }
        },
    }

    let (pane, fp) = project_current(runtime, console, session);
    (
        DispatchActionReply {
            ok,
            notice,
            error,
            pane,
        },
        fp,
    )
}
