//! lnx-vp-plugin — Vantage Point 汎用 R-Peek Plugin (`vp-rpeek` v1) 契約と Lnx Pane 投影の純粋計算。
//! Action: mem_1Ci22EfJdByiBi5Ybr1Zga (docs/spec/04-vp-rpeek-plugin.md, docs/design/06-vp-rpeek-plugin.md)

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use club_kdl::Document;
use lnx_protocol::wire::{GearView, Snapshot as GearSnapshot};
use lnx_protocol::{MACOS_APP_GROUP, Phase, real_user_home};
use lnx_surface::{ControlKind, SurfaceControl, SurfaceSpec, TaperKind};
use serde::{Deserialize, Serialize};

pub const RPEEK_PROTOCOL_VERSION: u32 = 1;
pub const RPEEK_CHANNEL: &str = "vp-rpeek";
pub const LNX_PLUGIN_ID: &str = "lnx";
pub const HOST_SLOT_MIDI_NAVIGATION: &str = "vp.midi_navigation";

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum RpeekError {
    #[error("KDL parse error: {0}")]
    Kdl(String),
    #[error("manifest validation error: {0}")]
    Manifest(String),
    #[error("invalid action ({action_id}): {reason}")]
    InvalidAction { action_id: String, reason: String },
}

// ---------------------------------------------------------------------------
// 1. Data & Calculations: KDL v2 Plugin Manifest (REQ-RPEEK-001)
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PluginManifest {
    pub plugin_id: String,
    pub title: String,
    pub icon: String,
    pub shortcut: Option<String>,
    pub protocol_version: u32,
    pub endpoint_file: PathBuf,
    pub channel: String,
    pub host_slots: Vec<String>,
}

impl PluginManifest {
    pub fn lnx_default(endpoint_file: PathBuf) -> Self {
        Self {
            plugin_id: LNX_PLUGIN_ID.to_string(),
            title: "Lnx".to_string(),
            icon: "plugs-connected".to_string(),
            shortcut: Some("cmd-shift-d".to_string()),
            protocol_version: RPEEK_PROTOCOL_VERSION,
            endpoint_file,
            channel: RPEEK_CHANNEL.to_string(),
            host_slots: vec![HOST_SLOT_MIDI_NAVIGATION.to_string()],
        }
    }

    pub fn validate(&self) -> Result<(), RpeekError> {
        let valid_id = !self.plugin_id.is_empty()
            && self
                .plugin_id
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-');
        if !valid_id {
            return Err(RpeekError::Manifest(format!(
                "plugin_id must match [a-z0-9-]+, got '{}'",
                self.plugin_id
            )));
        }
        if self.title.trim().is_empty() {
            return Err(RpeekError::Manifest("title must not be empty".into()));
        }
        if self.icon.trim().is_empty() {
            return Err(RpeekError::Manifest("icon must not be empty".into()));
        }
        if self.protocol_version != RPEEK_PROTOCOL_VERSION {
            return Err(RpeekError::Manifest(format!(
                "unsupported protocol-version {}, expected {}",
                self.protocol_version, RPEEK_PROTOCOL_VERSION
            )));
        }
        if !self.endpoint_file.is_absolute() {
            return Err(RpeekError::Manifest(format!(
                "endpoint-file must be an absolute path, got '{}'",
                self.endpoint_file.display()
            )));
        }
        if self.channel.trim().is_empty() {
            return Err(RpeekError::Manifest("channel must not be empty".into()));
        }
        for slot in &self.host_slots {
            if slot.trim().is_empty() {
                return Err(RpeekError::Manifest("host-slot must not be empty".into()));
            }
        }
        Ok(())
    }

    pub fn to_kdl(&self) -> Result<String, RpeekError> {
        self.validate()?;
        let endpoint_str = self.endpoint_file.to_str().ok_or_else(|| {
            RpeekError::Manifest("endpoint-file must be valid UTF-8 for KDL manifest".into())
        })?;
        let mut head = format!(
            "plugin {} title={} icon={}",
            kdl_quote(&self.plugin_id),
            kdl_quote(&self.title),
            kdl_quote(&self.icon),
        );
        if let Some(ref shortcut) = self.shortcut {
            head.push_str(&format!(" shortcut={}", kdl_quote(shortcut)));
        }
        head.push_str(&format!(" protocol-version={} {{\n", self.protocol_version));
        head.push_str(&format!("    endpoint-file {}\n", kdl_quote(endpoint_str)));
        head.push_str(&format!("    channel {}\n", kdl_quote(&self.channel)));
        for slot in &self.host_slots {
            head.push_str(&format!("    host-slot {}\n", kdl_quote(slot)));
        }
        head.push_str("}\n");
        Ok(head)
    }

    pub fn from_kdl(text: &str) -> Result<Self, RpeekError> {
        let doc = Document::parse(text).map_err(|e| RpeekError::Kdl(e.to_string()))?;
        let node = doc
            .nodes()
            .iter()
            .find(|n| n.name() == "plugin")
            .ok_or_else(|| RpeekError::Manifest("missing root 'plugin' node".into()))?;

        let plugin_id = node
            .args()
            .next()
            .and_then(|v| v.as_string())
            .ok_or_else(|| RpeekError::Manifest("plugin node requires string id argument".into()))?
            .to_string();

        let prop_str = |key: &str| -> Option<String> {
            node.entries()
                .iter()
                .find(|e| e.name() == Some(key))
                .and_then(|e| e.value().as_string())
                .map(str::to_string)
        };
        let protocol_version = node
            .entries()
            .iter()
            .find(|e| e.name() == Some("protocol-version"))
            .and_then(|e| e.value().as_integer())
            .and_then(|v| u32::try_from(v).ok())
            .ok_or_else(|| {
                RpeekError::Manifest("missing integer property 'protocol-version'".into())
            })?;

        let title = prop_str("title")
            .ok_or_else(|| RpeekError::Manifest("missing string property 'title'".into()))?;
        let icon = prop_str("icon")
            .ok_or_else(|| RpeekError::Manifest("missing string property 'icon'".into()))?;
        let shortcut = prop_str("shortcut");

        let mut endpoint_file: Option<PathBuf> = None;
        let mut channel = RPEEK_CHANNEL.to_string();
        let mut host_slots = Vec::new();
        for child in node.children() {
            match child.name() {
                "endpoint-file" => {
                    let p = child
                        .args()
                        .next()
                        .and_then(|v| v.as_string())
                        .ok_or_else(|| {
                            RpeekError::Manifest("endpoint-file requires string path".into())
                        })?;
                    endpoint_file = Some(PathBuf::from(p));
                }
                "channel" => {
                    let c = child
                        .args()
                        .next()
                        .and_then(|v| v.as_string())
                        .ok_or_else(|| {
                            RpeekError::Manifest("channel requires string name".into())
                        })?;
                    channel = c.to_string();
                }
                "host-slot" => {
                    let s = child
                        .args()
                        .next()
                        .and_then(|v| v.as_string())
                        .ok_or_else(|| {
                            RpeekError::Manifest("host-slot requires string slot id".into())
                        })?;
                    host_slots.push(s.to_string());
                }
                _ => {}
            }
        }

        let manifest = Self {
            plugin_id,
            title,
            icon,
            shortcut,
            protocol_version,
            endpoint_file: endpoint_file
                .ok_or_else(|| RpeekError::Manifest("missing child node 'endpoint-file'".into()))?,
            channel,
            host_slots,
        };
        manifest.validate()?;
        Ok(manifest)
    }
}

fn kdl_quote(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// MAS App Sandbox 共存を含むマニフェスト配置先パス計算（純粋関数）。
pub fn manifest_output_paths(
    home: &Path,
    xdg_config_home: Option<&Path>,
    vp_profile: Option<&str>,
    state_dir: &Path,
    sandboxed: bool,
    default_state_mode: bool,
) -> Vec<PathBuf> {
    let filename = format!("{LNX_PLUGIN_ID}.kdl");
    if !default_state_mode {
        return vec![state_dir.join("vp-rpeek").join(filename)];
    }

    let real_home = real_user_home(home);
    let app_group_manifest = real_home
        .join("Library/Group Containers")
        .join(MACOS_APP_GROUP)
        .join("vp-rpeek")
        .join(&filename);

    if sandboxed {
        return vec![app_group_manifest];
    }

    let vp_dir_name = match vp_profile.map(str::trim).filter(|p| !p.is_empty()) {
        Some(profile) => format!("vp-{profile}"),
        None => "vp".to_string(),
    };
    let config_root = match xdg_config_home.filter(|p| p.is_absolute()) {
        Some(xdg) => xdg.to_path_buf(),
        None => real_home.join(".config"),
    };
    let xdg_manifest = config_root
        .join(vp_dir_name)
        .join("rpeek-plugins")
        .join(&filename);

    vec![xdg_manifest, app_group_manifest]
}

// ---------------------------------------------------------------------------
// 2. Data: Generic VP R-Peek Wire & Declarative `creo-ui` View Tree
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RpeekHello {
    pub protocol_version: u32,
    pub client_id: String,
    pub display_name: String,
    pub auth_token: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", content = "value", rename_all = "snake_case")]
pub enum ActionValue {
    Click,
    Bool(bool),
    Number(f64),
    Text(String),
    Select(String),
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DispatchActionRequest {
    pub action_id: String,
    pub value: ActionValue,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DispatchActionReply {
    pub ok: bool,
    pub notice: Option<String>,
    pub error: Option<String>,
    pub pane: PaneSnapshot,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RpeekReply {
    pub pane: Option<PaneSnapshot>,
    pub error: Option<lnx_protocol::wire::ProtocolError>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PaneChangedEvent {
    pub pane: PaneSnapshot,
    pub summary: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PanePresence {
    Online,
    Grace,
    Offline,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NoticeTone {
    Info,
    Warning,
    Error,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PaneBadge {
    pub count: Option<u32>,
    pub presence: PanePresence,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PaneNotice {
    pub tone: NoticeTone,
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PaneSnapshot {
    pub plugin_id: String,
    pub title: String,
    pub badge: Option<PaneBadge>,
    pub revision: u64,
    pub notice: Option<PaneNotice>,
    pub sections: Vec<PaneSection>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PaneSection {
    pub id: String,
    pub title: Option<String>,
    pub collapsible: bool,
    pub default_collapsed: bool,
    pub nodes: Vec<PaneNode>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChipItem {
    pub id: String,
    pub label: String,
    pub presence: Option<PanePresence>,
    pub accent: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PillItem {
    pub label: String,
    pub tone: NoticeTone,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SwitchControl {
    pub id: String,
    pub label: String,
    pub checked: bool,
    pub enabled: bool,
    pub action_id: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SegmentOption {
    pub id: String,
    pub label: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ButtonVariant {
    Primary,
    Secondary,
    Ghost,
    Danger,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ButtonItem {
    pub id: String,
    pub label: String,
    pub selected: bool,
    pub variant: ButtonVariant,
    pub action_id: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum PaneNode {
    Chips {
        id: String,
        selected_id: String,
        items: Vec<ChipItem>,
        action_id: String,
    },
    Card {
        id: String,
        title: String,
        subtitle: Option<String>,
        presence: Option<PanePresence>,
        pills: Vec<PillItem>,
        trailing_switch: Option<SwitchControl>,
        children: Vec<PaneNode>,
    },
    ConfirmBanner {
        id: String,
        tone: NoticeTone,
        message: String,
        confirm_label: String,
        confirm_action_id: String,
        cancel_label: String,
        cancel_action_id: String,
    },
    Segmented {
        id: String,
        selected_id: String,
        options: Vec<SegmentOption>,
        action_id: String,
    },
    Slider {
        id: String,
        label: String,
        value: f64,
        display_value: String,
        min: f64,
        max: f64,
        step: f64,
        unit: Option<String>,
        accent: Option<String>,
        muted: Option<bool>,
        mute_action_id: Option<String>,
        action_id: String,
    },
    Toggle {
        id: String,
        label: String,
        checked: bool,
        accent: Option<String>,
        action_id: String,
    },
    ButtonRow {
        id: String,
        label: Option<String>,
        buttons: Vec<ButtonItem>,
    },
    PromptInput {
        id: String,
        placeholder: String,
        submit_label: String,
        enabled: bool,
        last_reply: Option<String>,
        action_id: String,
    },
    HostSlot {
        slot_id: String,
        title: String,
        collapsible: bool,
        default_collapsed: bool,
    },
    KeyValue {
        label: String,
        value: String,
        tone: Option<NoticeTone>,
    },
}

// ---------------------------------------------------------------------------
// 3. Data & Calculations: Lnx R-Peek Projection & Typed Actions
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SurfaceSectionTab {
    #[default]
    Faders,
    EqPan,
    Sends,
    MasterScenes,
}

impl SurfaceSectionTab {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Faders => "faders",
            Self::EqPan => "eq_pan",
            Self::Sends => "sends",
            Self::MasterScenes => "master_scenes",
        }
    }

    pub fn from_id(s: &str) -> Option<Self> {
        match s {
            "faders" => Some(Self::Faders),
            "eq_pan" => Some(Self::EqPan),
            "sends" => Some(Self::Sends),
            "master_scenes" => Some(Self::MasterScenes),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PendingTakeover {
    pub gear_id: String,
    pub gear_name: String,
    pub owner: String,
    pub expected_revision: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RpeekSessionState {
    pub client_id: String,
    pub gear_session_id: String,
    pub selected_gear_id: Option<String>,
    pub selected_section: SurfaceSectionTab,
    pub pending_takeover: Option<PendingTakeover>,
    pub last_agent_reply: Option<String>,
    pub last_notice: Option<PaneNotice>,
    pub revision: u64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct SurfaceViewInput<'a> {
    pub gear_id: &'a str,
    pub spec: &'a SurfaceSpec,
    pub values: &'a BTreeMap<String, f64>,
    pub agent_available: bool,
    pub revision: u64,
    pub script_error: Option<&'a str>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum LnxAction {
    SelectGear {
        gear_id: String,
    },
    SetLease {
        gear_id: String,
        enabled: bool,
    },
    ConfirmTakeover {
        gear_id: String,
    },
    CancelTakeover,
    SelectSection {
        section: SurfaceSectionTab,
    },
    SetSurfaceControl {
        gear_id: String,
        control_id: String,
        value: f64,
    },
    TriggerSurfaceControl {
        gear_id: String,
        control_id: String,
        value: f64,
    },
    AskAgent {
        gear_id: String,
        prompt: String,
    },
}

impl LnxAction {
    pub fn parse(req: &DispatchActionRequest) -> Result<Self, RpeekError> {
        let id = req.action_id.as_str();
        let bad = |reason: &str| RpeekError::InvalidAction {
            action_id: req.action_id.clone(),
            reason: reason.to_string(),
        };

        if id == "gear.select" {
            return match &req.value {
                ActionValue::Select(gear_id) | ActionValue::Text(gear_id)
                    if !gear_id.trim().is_empty() =>
                {
                    Ok(Self::SelectGear {
                        gear_id: gear_id.trim().to_string(),
                    })
                }
                _ => Err(bad("expected non-empty Select(gear_id)")),
            };
        }
        if let Some(gear_id) = id.strip_prefix("gear.select:") {
            if gear_id.is_empty() {
                return Err(bad("missing gear_id"));
            }
            return Ok(Self::SelectGear {
                gear_id: gear_id.to_string(),
            });
        }
        if let Some(gear_id) = id.strip_prefix("gear.lease:") {
            if gear_id.is_empty() {
                return Err(bad("missing gear_id"));
            }
            return match &req.value {
                ActionValue::Bool(enabled) => Ok(Self::SetLease {
                    gear_id: gear_id.to_string(),
                    enabled: *enabled,
                }),
                _ => Err(bad("expected Bool(enabled)")),
            };
        }
        if let Some(gear_id) = id.strip_prefix("gear.takeover.confirm:") {
            if gear_id.is_empty() {
                return Err(bad("missing gear_id"));
            }
            return Ok(Self::ConfirmTakeover {
                gear_id: gear_id.to_string(),
            });
        }
        if id == "gear.takeover.cancel" {
            return Ok(Self::CancelTakeover);
        }
        if id == "surface.section" {
            return match &req.value {
                ActionValue::Select(sec) | ActionValue::Text(sec) => {
                    let section = SurfaceSectionTab::from_id(sec)
                        .ok_or_else(|| bad("unknown surface section"))?;
                    Ok(Self::SelectSection { section })
                }
                _ => Err(bad("expected Select(section_id)")),
            };
        }
        if let Some(sec_id) = id.strip_prefix("surface.section:") {
            let section =
                SurfaceSectionTab::from_id(sec_id).ok_or_else(|| bad("unknown surface section"))?;
            return Ok(Self::SelectSection { section });
        }
        if let Some(rest) = id.strip_prefix("surface.set:") {
            let (gear_id, control_id) = rest
                .split_once(':')
                .filter(|(g, c)| !g.is_empty() && !c.is_empty())
                .ok_or_else(|| bad("expected surface.set:<gear_id>:<control_id>"))?;
            let value = match &req.value {
                ActionValue::Number(v) if v.is_finite() => *v,
                ActionValue::Bool(b) => {
                    if *b {
                        1.0
                    } else {
                        0.0
                    }
                }
                _ => return Err(bad("expected finite Number or Bool")),
            };
            return Ok(Self::SetSurfaceControl {
                gear_id: gear_id.to_string(),
                control_id: control_id.to_string(),
                value,
            });
        }
        if let Some(rest) = id.strip_prefix("surface.trigger:") {
            let (gear_id, rest_ctrl) = rest
                .split_once(':')
                .filter(|(g, c)| !g.is_empty() && !c.is_empty())
                .ok_or_else(|| bad("expected surface.trigger:<gear_id>:<control_id>[:<val>]"))?;
            let (control_id, inline_val) = match rest_ctrl.rsplit_once('=') {
                Some((cid, num_s)) if !cid.is_empty() => (
                    cid,
                    Some(
                        num_s
                            .parse::<f64>()
                            .ok()
                            .filter(|v| v.is_finite())
                            .ok_or_else(|| bad("invalid trigger value"))?,
                    ),
                ),
                _ => (rest_ctrl, None),
            };
            let value = match (&req.value, inline_val) {
                (ActionValue::Number(v), _) if v.is_finite() => *v,
                (_, Some(v)) => v,
                (ActionValue::Click, None) => 1.0,
                _ => return Err(bad("expected Click or finite Number")),
            };
            return Ok(Self::TriggerSurfaceControl {
                gear_id: gear_id.to_string(),
                control_id: control_id.to_string(),
                value,
            });
        }
        if let Some(gear_id) = id.strip_prefix("agent.ask:") {
            if gear_id.is_empty() {
                return Err(bad("missing gear_id"));
            }
            return match &req.value {
                ActionValue::Text(prompt) if !prompt.trim().is_empty() => Ok(Self::AskAgent {
                    gear_id: gear_id.to_string(),
                    prompt: prompt.trim().to_string(),
                }),
                _ => Err(bad("expected non-empty Text(prompt)")),
            };
        }

        Err(bad("unrecognized action_id"))
    }
}

pub fn gear_presence(gear: &GearView, session_id: &str, client_id: &str) -> PanePresence {
    let held_by_us = gear.state.phase == Phase::Active
        && ((!session_id.is_empty()
            && gear
                .state
                .lease
                .as_ref()
                .is_some_and(|l| l.session_id == session_id))
            || (!client_id.is_empty()
                && gear.state.assignment.client_id.as_deref() == Some(client_id)));
    if held_by_us {
        PanePresence::Online
    } else if gear.state.present {
        PanePresence::Grace
    } else {
        PanePresence::Offline
    }
}

pub fn format_control_display(ctrl: &SurfaceControl, value: f64) -> String {
    match ctrl.kind {
        ControlKind::Toggle => {
            if value >= 0.5 {
                "ON".to_string()
            } else {
                "OFF".to_string()
            }
        }
        ControlKind::Selector | ControlKind::Trigger => format!("{:.0}", value.round()),
        ControlKind::Fader | ControlKind::Knob => match ctrl.taper {
            TaperKind::L6Audio => {
                if value <= -59.9 {
                    "-∞ dB".to_string()
                } else if value > 0.0 {
                    format!("+{value:.1} dB")
                } else {
                    format!("{value:.1} dB")
                }
            }
            TaperKind::CenterPan => {
                let rounded = value.round() as i32;
                if rounded == 0 {
                    "C".to_string()
                } else if rounded < 0 {
                    format!("L{}", -rounded)
                } else {
                    format!("R{rounded}")
                }
            }
            TaperKind::CenterEq | TaperKind::Linear => match ctrl.unit.as_deref() {
                Some("dB") if value > 0.0 => format!("+{value:.1} dB"),
                Some(unit) if !unit.is_empty() => format!("{value:.1} {unit}"),
                _ => format!("{value:.1}"),
            },
        },
    }
}

fn resolve_selected_gear_id(
    session: &RpeekSessionState,
    gear_snapshot: &GearSnapshot,
    surfaces: &BTreeMap<String, SurfaceViewInput<'_>>,
) -> Option<String> {
    if let Some(ref wanted) = session.selected_gear_id
        && (gear_snapshot
            .gears
            .iter()
            .any(|g| &g.state.gear_id == wanted)
            || surfaces.contains_key(wanted))
    {
        return Some(wanted.clone());
    }
    if let Some(present_surface) = gear_snapshot
        .gears
        .iter()
        .find(|g| g.state.present && surfaces.contains_key(&g.state.gear_id))
    {
        return Some(present_surface.state.gear_id.clone());
    }
    if let Some(present_any) = gear_snapshot.gears.iter().find(|g| g.state.present) {
        return Some(present_any.state.gear_id.clone());
    }
    if let Some(first_surface) = surfaces.keys().next() {
        return Some(first_surface.clone());
    }
    gear_snapshot.gears.first().map(|g| g.state.gear_id.clone())
}

pub fn build_lnx_pane(
    session: &RpeekSessionState,
    gear_snapshot: &GearSnapshot,
    surfaces: &BTreeMap<String, SurfaceViewInput<'_>>,
) -> PaneSnapshot {
    let selected_id = resolve_selected_gear_id(session, gear_snapshot, surfaces);

    let mut held_count = 0_u32;
    let mut any_present = false;
    let mut chip_items = Vec::new();
    for g in &gear_snapshot.gears {
        let pres = gear_presence(g, &session.gear_session_id, &session.client_id);
        if pres == PanePresence::Online {
            held_count += 1;
        }
        if g.state.present {
            any_present = true;
        }
        // 実機が接続中、または Surface 定義あり、または Lease 割当がある機材を上部に並べる
        if g.state.present
            || g.state.assignment.client_id.is_some()
            || surfaces.contains_key(&g.state.gear_id)
            || selected_id.as_deref() == Some(g.state.gear_id.as_str())
        {
            chip_items.push(ChipItem {
                id: g.state.gear_id.clone(),
                label: short_gear_label(&g.state.gear_id, &g.state.name),
                presence: Some(pres),
                accent: None,
            });
        }
    }
    // まだどれも繋がっていない場合でも全プロファイルを選べるようにする
    if chip_items.is_empty() {
        for g in &gear_snapshot.gears {
            chip_items.push(ChipItem {
                id: g.state.gear_id.clone(),
                label: short_gear_label(&g.state.gear_id, &g.state.name),
                presence: Some(PanePresence::Offline),
                accent: None,
            });
        }
    }

    let overall_presence = if held_count > 0 {
        PanePresence::Online
    } else if any_present {
        PanePresence::Grace
    } else {
        PanePresence::Offline
    };
    let badge = Some(PaneBadge {
        count: (held_count > 0).then_some(held_count),
        presence: overall_presence,
    });

    let mut sections = Vec::new();

    // 1. Gears & Lease section
    let mut gear_nodes = Vec::new();
    if let Some(ref sel) = selected_id {
        if chip_items.len() > 1 {
            gear_nodes.push(PaneNode::Chips {
                id: "gear.chips".into(),
                selected_id: sel.clone(),
                items: chip_items,
                action_id: "gear.select".into(),
            });
        }
        if let Some(gear) = gear_snapshot.gears.iter().find(|g| &g.state.gear_id == sel) {
            gear_nodes.push(build_gear_card(
                gear,
                session,
                surfaces.contains_key(sel.as_str()),
            ));
        }
        if let Some(ref pending) = session.pending_takeover
            && &pending.gear_id == sel
        {
            gear_nodes.push(PaneNode::ConfirmBanner {
                id: format!("takeover.{}", pending.gear_id),
                tone: NoticeTone::Warning,
                message: format!(
                    "{} は現在 {} が使用中です。Lease を引き継ぎますか？",
                    pending.gear_name, pending.owner
                ),
                confirm_label: "引き継ぐ".into(),
                confirm_action_id: format!("gear.takeover.confirm:{}", pending.gear_id),
                cancel_label: "キャンセル".into(),
                cancel_action_id: "gear.takeover.cancel".into(),
            });
        }
    }
    sections.push(PaneSection {
        id: "gears".into(),
        title: Some("Gear & Lease".into()),
        collapsible: false,
        default_collapsed: false,
        nodes: gear_nodes,
    });

    // 2. Surface section (if the selected gear has a KDL/Luau Console Surface)
    let mut surface_rev = 0_u64;
    if let Some(ref sel) = selected_id
        && let Some(surface) = surfaces.get(sel.as_str())
    {
        surface_rev = surface.revision;
        sections.push(build_surface_section(session, surface, gear_snapshot));
    }

    // 3. VP Host Slot section (absorbs former L-Peek Devices: MIDI Lane Pins #1..#8 & Luau scripts)
    sections.push(PaneSection {
        id: "vp_host".into(),
        title: Some("VP Lane Pins & Scripts".into()),
        collapsible: true,
        default_collapsed: true,
        nodes: vec![PaneNode::HostSlot {
            slot_id: HOST_SLOT_MIDI_NAVIGATION.into(),
            title: "MIDI Lane Pins (#1..#8) & Scripts".into(),
            collapsible: true,
            default_collapsed: true,
        }],
    });

    let combined_revision = gear_snapshot
        .sequence
        .wrapping_mul(1_000_003)
        .wrapping_add(surface_rev.wrapping_mul(1_009))
        .wrapping_add(session.revision);

    PaneSnapshot {
        plugin_id: LNX_PLUGIN_ID.into(),
        title: "Lnx".into(),
        badge,
        revision: combined_revision,
        notice: session.last_notice.clone(),
        sections,
    }
}

fn short_gear_label(gear_id: &str, full_name: &str) -> String {
    match gear_id {
        "l6max" => "L6max".into(),
        "roto" => "ROTO".into(),
        "nanokontrol2" => "nanoKONTROL2".into(),
        "lpd8_mk2" => "LPD8 mk2".into(),
        "keystage" => "Keystage".into(),
        _ => full_name.to_string(),
    }
}

fn build_gear_card(gear: &GearView, session: &RpeekSessionState, has_surface: bool) -> PaneNode {
    let pres = gear_presence(gear, &session.gear_session_id, &session.client_id);
    let assigned_to_us = !session.client_id.is_empty()
        && gear.state.assignment.client_id.as_deref() == Some(session.client_id.as_str());

    let mut pills = Vec::new();
    if gear.state.present {
        pills.push(PillItem {
            label: "USB 接続中".into(),
            tone: NoticeTone::Info,
        });
    } else {
        pills.push(PillItem {
            label: "未接続".into(),
            tone: NoticeTone::Warning,
        });
    }

    match (
        &gear.state.phase,
        gear.state.assignment.client_id.as_deref(),
    ) {
        (Phase::Active, Some(owner)) if pres == PanePresence::Online => {
            pills.push(PillItem {
                label: format!("Lease: {owner}"),
                tone: NoticeTone::Info,
            });
        }
        (Phase::Active | Phase::Releasing, Some(owner)) => {
            pills.push(PillItem {
                label: format!("他アプリ使用中: {owner}"),
                tone: NoticeTone::Warning,
            });
        }
        (Phase::Off, _) if has_surface => {
            pills.push(PillItem {
                label: "Surface 共有同期".into(),
                tone: NoticeTone::Info,
            });
        }
        _ => {}
    }

    if let Some(setup) = gear.current_setup {
        pills.push(PillItem {
            label: format!("Setup #{setup}"),
            tone: NoticeTone::Info,
        });
    }

    let mut children = Vec::new();
    if let Some(ref err) = gear.error {
        children.push(PaneNode::KeyValue {
            label: "Driver".into(),
            value: err.clone(),
            tone: Some(NoticeTone::Error),
        });
    }
    if let Some(ref cerr) = gear.config_error {
        children.push(PaneNode::KeyValue {
            label: "Setup".into(),
            value: cerr.clone(),
            tone: Some(NoticeTone::Error),
        });
    }

    let subtitle = if has_surface {
        Some("Surface 操作は常時同期（排他 Raw MIDI を使う時のみ Lease ON）".into())
    } else {
        Some("排他 MIDI Lease を ON にすると VP から利用できます".into())
    };

    PaneNode::Card {
        id: format!("gear.card.{}", gear.state.gear_id),
        title: gear.state.name.clone(),
        subtitle,
        presence: Some(pres),
        pills,
        trailing_switch: Some(SwitchControl {
            id: format!("gear.lease.{}", gear.state.gear_id),
            label: "Lease".into(),
            checked: pres == PanePresence::Online || assigned_to_us,
            enabled: !gear.configuring,
            action_id: format!("gear.lease:{}", gear.state.gear_id),
        }),
        children,
    }
}

fn build_surface_section(
    session: &RpeekSessionState,
    surface: &SurfaceViewInput<'_>,
    gear_snapshot: &GearSnapshot,
) -> PaneSection {
    let mut nodes = Vec::new();
    let gear_id = surface.gear_id;

    if let Some(err) = surface.script_error {
        nodes.push(PaneNode::KeyValue {
            label: "Script Error".into(),
            value: err.to_string(),
            tone: Some(NoticeTone::Error),
        });
    }

    // 排他 Lease 保持者がいる場合は Surface 共有ミラーが一時停止中であることを明示
    if let Some(g) = gear_snapshot
        .gears
        .iter()
        .find(|g| g.state.gear_id == gear_id)
        && matches!(g.state.phase, Phase::Active | Phase::Releasing)
        && let Some(ref owner) = g.state.assignment.client_id
    {
        nodes.push(PaneNode::KeyValue {
            label: "排他 Lease 中".into(),
            value: format!("{owner} が Raw MIDI を保持中（Lease OFF で Surface 同期再開）"),
            tone: Some(NoticeTone::Warning),
        });
    }

    nodes.push(PaneNode::Segmented {
        id: "surface.tabs".into(),
        selected_id: session.selected_section.as_str().into(),
        options: vec![
            SegmentOption {
                id: SurfaceSectionTab::Faders.as_str().into(),
                label: "Faders".into(),
            },
            SegmentOption {
                id: SurfaceSectionTab::EqPan.as_str().into(),
                label: "EQ · Pan".into(),
            },
            SegmentOption {
                id: SurfaceSectionTab::Sends.as_str().into(),
                label: "Sends".into(),
            },
            SegmentOption {
                id: SurfaceSectionTab::MasterScenes.as_str().into(),
                label: "Master".into(),
            },
        ],
        action_id: "surface.section".into(),
    });

    match session.selected_section {
        SurfaceSectionTab::Faders => {
            for strip in &surface.spec.strips {
                let mute_ctrl = strip
                    .controls
                    .iter()
                    .find(|c| c.section == "faders" && c.kind == ControlKind::Toggle);
                let muted = mute_ctrl.map(|mc| {
                    surface
                        .values
                        .get(&mc.id)
                        .copied()
                        .unwrap_or(mc.default_value)
                        >= 0.5
                });
                let mute_action_id = mute_ctrl.map(|mc| format!("surface.set:{gear_id}:{}", mc.id));

                for ctrl in strip
                    .controls
                    .iter()
                    .filter(|c| c.section == "faders" && c.kind != ControlKind::Toggle)
                {
                    let val = surface
                        .values
                        .get(&ctrl.id)
                        .copied()
                        .unwrap_or(ctrl.default_value);
                    nodes.push(PaneNode::Slider {
                        id: ctrl.id.clone(),
                        label: strip.label.clone(),
                        value: val,
                        display_value: format_control_display(ctrl, val),
                        min: ctrl.min,
                        max: ctrl.max,
                        step: ctrl.step,
                        unit: ctrl.unit.clone(),
                        accent: ctrl.accent.clone().or_else(|| strip.accent.clone()),
                        muted,
                        mute_action_id: mute_action_id.clone(),
                        action_id: format!("surface.set:{gear_id}:{}", ctrl.id),
                    });
                }
            }
            // Master faders (MASTER / MONITOR / SUB-OUT) も Faders タブ下部ですぐ触れるように並べる
            if let Some(ref master) = surface.spec.master {
                for ctrl in master
                    .controls
                    .iter()
                    .filter(|c| c.section == "faders" && c.kind == ControlKind::Fader)
                {
                    let val = surface
                        .values
                        .get(&ctrl.id)
                        .copied()
                        .unwrap_or(ctrl.default_value);
                    nodes.push(PaneNode::Slider {
                        id: ctrl.id.clone(),
                        label: ctrl.label.clone(),
                        value: val,
                        display_value: format_control_display(ctrl, val),
                        min: ctrl.min,
                        max: ctrl.max,
                        step: ctrl.step,
                        unit: ctrl.unit.clone(),
                        accent: ctrl.accent.clone(),
                        muted: None,
                        mute_action_id: None,
                        action_id: format!("surface.set:{gear_id}:{}", ctrl.id),
                    });
                }
            }
        }
        SurfaceSectionTab::EqPan | SurfaceSectionTab::Sends => {
            let target_sec = session.selected_section.as_str();
            for strip in &surface.spec.strips {
                for ctrl in strip.controls.iter().filter(|c| c.section == target_sec) {
                    let val = surface
                        .values
                        .get(&ctrl.id)
                        .copied()
                        .unwrap_or(ctrl.default_value);
                    nodes.push(PaneNode::Slider {
                        id: ctrl.id.clone(),
                        label: format!("{} {}", strip.label, ctrl.label),
                        value: val,
                        display_value: format_control_display(ctrl, val),
                        min: ctrl.min,
                        max: ctrl.max,
                        step: ctrl.step,
                        unit: ctrl.unit.clone(),
                        accent: ctrl.accent.clone().or_else(|| strip.accent.clone()),
                        muted: None,
                        mute_action_id: None,
                        action_id: format!("surface.set:{gear_id}:{}", ctrl.id),
                    });
                }
            }
        }
        SurfaceSectionTab::MasterScenes => {
            if let Some(ref master) = surface.spec.master {
                for ctrl in master.controls.iter() {
                    let val = surface
                        .values
                        .get(&ctrl.id)
                        .copied()
                        .unwrap_or(ctrl.default_value);
                    match ctrl.kind {
                        ControlKind::Fader | ControlKind::Knob => {
                            nodes.push(PaneNode::Slider {
                                id: ctrl.id.clone(),
                                label: ctrl.label.clone(),
                                value: val,
                                display_value: format_control_display(ctrl, val),
                                min: ctrl.min,
                                max: ctrl.max,
                                step: ctrl.step,
                                unit: ctrl.unit.clone(),
                                accent: ctrl.accent.clone(),
                                muted: None,
                                mute_action_id: None,
                                action_id: format!("surface.set:{gear_id}:{}", ctrl.id),
                            });
                        }
                        ControlKind::Toggle => {
                            nodes.push(PaneNode::Toggle {
                                id: ctrl.id.clone(),
                                label: ctrl.label.clone(),
                                checked: val >= 0.5,
                                accent: ctrl.accent.clone(),
                                action_id: format!("surface.set:{gear_id}:{}", ctrl.id),
                            });
                        }
                        ControlKind::Selector => {
                            let min_i = ctrl.min.round() as i32;
                            let max_i = ctrl.max.round() as i32;
                            let cur_i = val.round() as i32;
                            let buttons = (min_i..=max_i)
                                .map(|idx| ButtonItem {
                                    id: format!("{}.{idx}", ctrl.id),
                                    label: format!("{} {idx}", ctrl.label),
                                    selected: idx == cur_i,
                                    variant: if idx == cur_i {
                                        ButtonVariant::Primary
                                    } else {
                                        ButtonVariant::Secondary
                                    },
                                    action_id: format!(
                                        "surface.trigger:{gear_id}:{}={idx}",
                                        ctrl.id
                                    ),
                                })
                                .collect();
                            nodes.push(PaneNode::ButtonRow {
                                id: format!("selector.{}", ctrl.id),
                                label: Some(ctrl.label.clone()),
                                buttons,
                            });
                        }
                        ControlKind::Trigger => {}
                    }
                }

                let triggers: Vec<ButtonItem> = master
                    .controls
                    .iter()
                    .filter(|c| c.kind == ControlKind::Trigger)
                    .map(|ctrl| ButtonItem {
                        id: ctrl.id.clone(),
                        label: ctrl.label.clone(),
                        selected: false,
                        variant: ButtonVariant::Secondary,
                        action_id: format!("surface.trigger:{gear_id}:{}", ctrl.id),
                    })
                    .collect();
                if !triggers.is_empty() {
                    nodes.push(PaneNode::ButtonRow {
                        id: format!("triggers.{gear_id}"),
                        label: Some("Sound Pads".into()),
                        buttons: triggers,
                    });
                }
            }
        }
    }

    nodes.push(PaneNode::PromptInput {
        id: format!("agent.prompt.{gear_id}"),
        placeholder: if surface.agent_available {
            "リンクに指示（例: Ch1 を少し下げて / モニター -6dB）".into()
        } else {
            "Mac 版 Lnx Create 起動時に「リンク」指示が使えます".into()
        },
        submit_label: "送信".into(),
        enabled: surface.agent_available,
        last_reply: session.last_agent_reply.clone(),
        action_id: format!("agent.ask:{gear_id}"),
    });

    PaneSection {
        id: "surface".into(),
        title: Some(surface.spec.title.clone()),
        collapsible: false,
        default_collapsed: false,
        nodes,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use lnx_protocol::{Assignment, GearState, Lease};
    use lnx_surface::{BUILTIN_L6MAX_KDL, BUILTIN_L6MAX_LUAU, SurfaceInstance};

    fn sample_gear_view(
        gear_id: &str,
        name: &str,
        present: bool,
        phase: Phase,
        owner: Option<&str>,
        session_id: Option<&str>,
    ) -> GearView {
        GearView {
            state: GearState {
                gear_id: gear_id.to_string(),
                profile_id: gear_id.to_string(),
                name: name.to_string(),
                present,
                assignment: Assignment {
                    client_id: owner.map(str::to_string),
                    revision: 3,
                    expected: owner.is_some(),
                },
                phase,
                lease: session_id.map(|s| Lease {
                    session_id: s.to_string(),
                    token: "tok-1".to_string(),
                }),
                releasing_to: None,
            },
            controls: vec![],
            native_ports: Default::default(),
            error: None,
            configuring: false,
            current_setup: None,
            setup_owners: Default::default(),
            config_error: None,
        }
    }

    #[test]
    fn manifest_kdl_roundtrips_and_rejects_invalid_fields() {
        let ep = PathBuf::from(
            "/Users/alice/Library/Application Support/tech.anycreative.lnx-server/endpoint.json",
        );
        let manifest = PluginManifest::lnx_default(ep);
        let kdl = manifest.to_kdl().expect("serialize kdl");
        assert!(kdl.contains("plugin \"lnx\""), "kdl was: {kdl}");
        assert!(
            kdl.contains("host-slot \"vp.midi_navigation\""),
            "kdl was: {kdl}"
        );

        let parsed = PluginManifest::from_kdl(&kdl).expect("parse kdl");
        assert_eq!(parsed, manifest);

        let mut bad_rel = manifest.clone();
        bad_rel.endpoint_file = PathBuf::from("relative/endpoint.json");
        assert!(bad_rel.validate().is_err());

        let mut bad_id = manifest;
        bad_id.plugin_id = "../escape".to_string();
        assert!(bad_id.validate().is_err());
    }

    #[test]
    fn manifest_output_paths_respect_mas_sandbox_and_vp_profile() {
        let container_home =
            Path::new("/Users/alice/Library/Containers/tech.anycreative.lnx-server/Data");
        let state_dir = Path::new(
            "/Users/alice/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx/server",
        );

        // MAS App Sandbox 稼働時は ~/.config/vp へ書き込まず App Group のみ
        let sandbox_paths =
            manifest_output_paths(container_home, None, None, state_dir, true, true);
        assert_eq!(
            sandbox_paths,
            vec![PathBuf::from(
                "/Users/alice/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx/vp-rpeek/lnx.kdl"
            )]
        );

        // 非 Sandbox 既定起動時は XDG (~/.config/vp[-profile]/rpeek-plugins/lnx.kdl) と App Group の両方
        let real_home = Path::new("/Users/alice");
        let std_state =
            Path::new("/Users/alice/Library/Application Support/tech.anycreative.lnx-server");
        let unsandboxed =
            manifest_output_paths(real_home, None, Some("dev"), std_state, false, true);
        assert_eq!(
            unsandboxed,
            vec![
                PathBuf::from("/Users/alice/.config/vp-dev/rpeek-plugins/lnx.kdl"),
                PathBuf::from(
                    "/Users/alice/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx/vp-rpeek/lnx.kdl"
                ),
            ]
        );

        // --state-dir 明示（テスト等）は外部を汚さず state_dir 配下のみ
        let custom_state = Path::new("/tmp/lnx-test-state");
        let isolated = manifest_output_paths(real_home, None, None, custom_state, false, false);
        assert_eq!(
            isolated,
            vec![PathBuf::from("/tmp/lnx-test-state/vp-rpeek/lnx.kdl")]
        );
    }

    #[test]
    fn build_lnx_pane_projects_gears_inline_mute_sliders_takeover_and_host_slot() {
        let inst = SurfaceInstance::from_luau(BUILTIN_L6MAX_LUAU, BUILTIN_L6MAX_KDL)
            .expect("builtin l6max");
        let spec = inst.spec().clone();
        let values = inst.values().clone();

        let gear_snap = GearSnapshot {
            protocol_version: 1,
            server_epoch: "epoch-1".into(),
            sequence: 7,
            session_id: "sess-vp".into(),
            service: Default::default(),
            gears: vec![
                sample_gear_view(
                    "l6max",
                    "ZOOM LiveTrak L6max",
                    true,
                    Phase::Active,
                    Some("ladyland"),
                    Some("sess-other"),
                ),
                sample_gear_view(
                    "roto",
                    "Melbourne ROTO-CONTROL",
                    true,
                    Phase::Off,
                    None,
                    None,
                ),
            ],
        };

        let mut surfaces = BTreeMap::new();
        surfaces.insert(
            "l6max".to_string(),
            SurfaceViewInput {
                gear_id: "l6max",
                spec: &spec,
                values: &values,
                agent_available: true,
                revision: 2,
                script_error: None,
            },
        );

        let mut session = RpeekSessionState {
            client_id: "vantage-point".into(),
            gear_session_id: "sess-vp".into(),
            selected_gear_id: Some("l6max".into()),
            selected_section: SurfaceSectionTab::Faders,
            pending_takeover: Some(PendingTakeover {
                gear_id: "l6max".into(),
                gear_name: "ZOOM LiveTrak L6max".into(),
                owner: "ladyland".into(),
                expected_revision: 3,
            }),
            last_agent_reply: Some("Ch 1 を -6.0 dB に設定しました".into()),
            last_notice: None,
            revision: 1,
        };

        let pane = build_lnx_pane(&session, &gear_snap, &surfaces);
        assert_eq!(pane.plugin_id, "lnx");
        assert_eq!(
            pane.badge,
            Some(PaneBadge {
                count: None,
                presence: PanePresence::Grace
            })
        );

        let gear_sec = pane
            .sections
            .iter()
            .find(|s| s.id == "gears")
            .expect("gears section");
        assert!(
            gear_sec.nodes.iter().any(|n| matches!(
                n,
                PaneNode::ConfirmBanner { confirm_action_id, .. }
                    if confirm_action_id == "gear.takeover.confirm:l6max"
            )),
            "expected takeover confirm banner"
        );

        let surf_sec = pane
            .sections
            .iter()
            .find(|s| s.id == "surface")
            .expect("surface section");
        let ch1_slider = surf_sec.nodes.iter().find_map(|n| match n {
            PaneNode::Slider {
                id,
                display_value,
                muted,
                mute_action_id,
                ..
            } if id == "track.1.volume" => {
                Some((display_value.clone(), *muted, mute_action_id.clone()))
            }
            _ => None,
        });
        assert_eq!(
            ch1_slider,
            Some((
                "-6.0 dB".to_string(),
                Some(false),
                Some("surface.set:l6max:track.1.mute".to_string())
            ))
        );
        assert!(
            surf_sec
                .nodes
                .iter()
                .any(|n| matches!(n, PaneNode::PromptInput { enabled: true, .. })),
            "expected enabled Link prompt input"
        );

        // MasterScenes セクションへの切替で Scene 1..8 と Sound Pads が出ること
        session.selected_section = SurfaceSectionTab::MasterScenes;
        let master_pane = build_lnx_pane(&session, &gear_snap, &surfaces);
        let master_sec = master_pane
            .sections
            .iter()
            .find(|s| s.id == "surface")
            .expect("surface section");
        assert!(
            master_sec.nodes.iter().any(|n| matches!(
                n,
                PaneNode::ButtonRow { id, buttons, .. } if id == "selector.scene" && buttons.len() == 8
            )),
            "expected 8 scene buttons in MasterScenes"
        );

        let host_sec = pane
            .sections
            .iter()
            .find(|s| s.id == "vp_host")
            .expect("vp_host section");
        assert!(host_sec.nodes.iter().any(|n| matches!(
            n,
            PaneNode::HostSlot { slot_id, .. } if slot_id == HOST_SLOT_MIDI_NAVIGATION
        )));
    }

    #[test]
    fn parse_lnx_action_decodes_all_supported_interactions() {
        let select_gear = LnxAction::parse(&DispatchActionRequest {
            action_id: "gear.select".into(),
            value: ActionValue::Select("roto".into()),
        })
        .unwrap();
        assert_eq!(
            select_gear,
            LnxAction::SelectGear {
                gear_id: "roto".into()
            }
        );

        let lease = LnxAction::parse(&DispatchActionRequest {
            action_id: "gear.lease:l6max".into(),
            value: ActionValue::Bool(true),
        })
        .unwrap();
        assert_eq!(
            lease,
            LnxAction::SetLease {
                gear_id: "l6max".into(),
                enabled: true
            }
        );

        let fader = LnxAction::parse(&DispatchActionRequest {
            action_id: "surface.set:l6max:track.1.volume".into(),
            value: ActionValue::Number(-12.5),
        })
        .unwrap();
        assert_eq!(
            fader,
            LnxAction::SetSurfaceControl {
                gear_id: "l6max".into(),
                control_id: "track.1.volume".into(),
                value: -12.5
            }
        );

        let mute = LnxAction::parse(&DispatchActionRequest {
            action_id: "surface.set:l6max:track.1.mute".into(),
            value: ActionValue::Bool(true),
        })
        .unwrap();
        assert_eq!(
            mute,
            LnxAction::SetSurfaceControl {
                gear_id: "l6max".into(),
                control_id: "track.1.mute".into(),
                value: 1.0
            }
        );

        let scene_trigger = LnxAction::parse(&DispatchActionRequest {
            action_id: "surface.trigger:l6max:scene=3".into(),
            value: ActionValue::Click,
        })
        .unwrap();
        assert_eq!(
            scene_trigger,
            LnxAction::TriggerSurfaceControl {
                gear_id: "l6max".into(),
                control_id: "scene".into(),
                value: 3.0
            }
        );

        let ask = LnxAction::parse(&DispatchActionRequest {
            action_id: "agent.ask:l6max".into(),
            value: ActionValue::Text("モニター少し下げて".into()),
        })
        .unwrap();
        assert_eq!(
            ask,
            LnxAction::AskAgent {
                gear_id: "l6max".into(),
                prompt: "モニター少し下げて".into()
            }
        );

        let invalid = LnxAction::parse(&DispatchActionRequest {
            action_id: "unknown.op".into(),
            value: ActionValue::Click,
        });
        assert!(invalid.is_err());
    }
}
