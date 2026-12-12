//! lnx-surface — spec 付き KDL (`club-kdl`) × サンドボックス Luau (`mlua`) Gear Surface ランタイム
//! Action: mem_1ChvHW1ooNUMqGpvidBHGQ (docs/spec/03-gear-surface-kdl.md)

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};
use std::time::SystemTime;

use club_kdl::{Document, KdlDeserialize, KdlSerialize, Node, Value as KdlValue};
use lnx_gear::l6max::{SILENCE_DB, cc_to_db, db_to_cc, ramp_ccs};
use mlua::{Function, Lua, LuaSerdeExt, RegistryKey, Table, Value as LuaValue, VmState};
use serde::{Deserialize, Serialize};

pub const BUILTIN_L6MAX_KDL: &str = include_str!("../builtin/l6max.kdl");
pub const BUILTIN_L6MAX_LUAU: &str = include_str!("../builtin/l6max.luau");

pub const DEFAULT_MEMORY_LIMIT: usize = 4 * 1024 * 1024;
pub const DEFAULT_INSTRUCTION_LIMIT: usize = 100_000;

#[derive(Debug, thiserror::Error)]
pub enum SurfaceError {
    #[error("KDL parse error: {0}")]
    Kdl(String),
    #[error("Surface spec validation error: {0}")]
    Spec(String),
    #[error("Luau runtime error: {0}")]
    Luau(String),
    #[error("Unknown control_id: {0}")]
    UnknownControl(String),
    #[error("I/O error ({path}): {source}")]
    Io {
        path: String,
        source: std::io::Error,
    },
}

#[derive(
    Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, KdlDeserialize, KdlSerialize,
)]
#[serde(rename_all = "snake_case")]
pub enum ControlKind {
    #[kdl(rename = "fader")]
    Fader,
    #[kdl(rename = "toggle")]
    Toggle,
    #[kdl(rename = "knob")]
    Knob,
    #[kdl(rename = "selector")]
    Selector,
    #[kdl(rename = "trigger")]
    Trigger,
}

#[derive(
    Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize, KdlDeserialize, KdlSerialize,
)]
#[serde(rename_all = "snake_case")]
pub enum TaperKind {
    #[default]
    #[kdl(rename = "linear")]
    Linear,
    #[kdl(rename = "l6_audio")]
    L6Audio,
    #[kdl(rename = "center_eq")]
    CenterEq,
    #[kdl(rename = "center_pan")]
    CenterPan,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, KdlDeserialize, KdlSerialize)]
#[kdl(name = "control")]
pub struct SurfaceControl {
    #[kdl(argument)]
    pub id: String,
    #[kdl(property)]
    pub kind: ControlKind,
    #[kdl(property)]
    pub section: String,
    #[kdl(property)]
    pub label: String,
    #[kdl(property, default)]
    pub unit: Option<String>,
    #[kdl(property)]
    pub min: f64,
    #[kdl(property)]
    pub max: f64,
    #[kdl(property)]
    pub step: f64,
    #[kdl(property(rename = "default"))]
    pub default_value: f64,
    #[kdl(property, default)]
    pub cc: Option<u8>,
    #[kdl(property, default)]
    pub note: Option<u8>,
    #[kdl(property(rename = "program-change"), default)]
    pub program_change: bool,
    #[kdl(property, default)]
    pub taper: TaperKind,
    #[kdl(property, default)]
    pub accent: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, KdlDeserialize, KdlSerialize)]
#[kdl(name = "strip")]
pub struct SurfaceStrip {
    #[kdl(argument)]
    pub index: u8,
    #[kdl(property)]
    pub label: String,
    #[kdl(property, default)]
    pub accent: Option<String>,
    #[kdl(children)]
    pub controls: Vec<SurfaceControl>,
}

#[derive(
    Debug, Clone, Default, PartialEq, Serialize, Deserialize, KdlDeserialize, KdlSerialize,
)]
#[kdl(name = "master")]
pub struct SurfaceMaster {
    #[kdl(property, default)]
    pub label: Option<String>,
    #[kdl(children)]
    pub controls: Vec<SurfaceControl>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, KdlDeserialize, KdlSerialize)]
#[kdl(name = "surface")]
pub struct SurfaceSpec {
    #[kdl(argument)]
    pub id: String,
    #[kdl(property)]
    pub title: String,
    #[kdl(property(rename = "midi-channel"))]
    pub midi_channel: u8,
    #[kdl(children)]
    pub strips: Vec<SurfaceStrip>,
    #[kdl(child)]
    pub master: Option<SurfaceMaster>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EditMode {
    Set,
    Delta,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ControlEdit {
    pub control_id: String,
    pub mode: EditMode,
    pub value: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EditOutcome {
    pub summaries: Vec<String>,
    pub midi_frames: Vec<Vec<u8>>,
    pub values: BTreeMap<String, f64>,
}

impl SurfaceSpec {
    pub fn from_kdl_checked(kdl_text: &str) -> Result<Self, SurfaceError> {
        let spec: Self =
            club_kdl::from_str(kdl_text).map_err(|e| SurfaceError::Kdl(e.to_string()))?;
        spec.validate()?;
        Ok(spec)
    }

    pub fn validate(&self) -> Result<(), SurfaceError> {
        if self.id.trim().is_empty() {
            return Err(SurfaceError::Spec("surface id must not be empty".into()));
        }
        if self.title.trim().is_empty() {
            return Err(SurfaceError::Spec("surface title must not be empty".into()));
        }
        if !(1..=16).contains(&self.midi_channel) {
            return Err(SurfaceError::Spec(format!(
                "midi-channel must be in 1..=16, got {}",
                self.midi_channel
            )));
        }
        let mut seen_ids = BTreeSet::new();
        let mut count = 0usize;
        for ctrl in self.all_controls() {
            count += 1;
            if ctrl.id.trim().is_empty() {
                return Err(SurfaceError::Spec("control id must not be empty".into()));
            }
            if !seen_ids.insert(ctrl.id.as_str()) {
                return Err(SurfaceError::Spec(format!(
                    "duplicate control id: '{}'",
                    ctrl.id
                )));
            }
            if ctrl.label.trim().is_empty() {
                return Err(SurfaceError::Spec(format!(
                    "control '{}' label must not be empty",
                    ctrl.id
                )));
            }
            if !ctrl.min.is_finite() || !ctrl.max.is_finite() || ctrl.min >= ctrl.max {
                return Err(SurfaceError::Spec(format!(
                    "control '{}' must satisfy finite min < max (got {} .. {})",
                    ctrl.id, ctrl.min, ctrl.max
                )));
            }
            if !ctrl.step.is_finite() || ctrl.step <= 0.0 {
                return Err(SurfaceError::Spec(format!(
                    "control '{}' step must be > 0 (got {})",
                    ctrl.id, ctrl.step
                )));
            }
            if !ctrl.default_value.is_finite() {
                return Err(SurfaceError::Spec(format!(
                    "control '{}' default must be finite",
                    ctrl.id
                )));
            }
            let allow_l6_silence = ctrl.taper == TaperKind::L6Audio
                && (ctrl.default_value - SILENCE_DB as f64).abs() < 1e-3;
            if !allow_l6_silence
                && (ctrl.default_value < ctrl.min - 1e-6 || ctrl.default_value > ctrl.max + 1e-6)
            {
                return Err(SurfaceError::Spec(format!(
                    "control '{}' default {} outside [{} .. {}]",
                    ctrl.id, ctrl.default_value, ctrl.min, ctrl.max
                )));
            }
            if let Some(cc) = ctrl.cc
                && cc > 127
            {
                return Err(SurfaceError::Spec(format!(
                    "control '{}' cc {} out of 0..=127",
                    ctrl.id, cc
                )));
            }
            if let Some(note) = ctrl.note
                && note > 127
            {
                return Err(SurfaceError::Spec(format!(
                    "control '{}' note {} out of 0..=127",
                    ctrl.id, note
                )));
            }
        }
        if count == 0 {
            return Err(SurfaceError::Spec(
                "surface must define at least one control".into(),
            ));
        }
        Ok(())
    }

    pub fn all_controls(&self) -> impl Iterator<Item = &SurfaceControl> {
        self.strips
            .iter()
            .flat_map(|s| s.controls.iter())
            .chain(self.master.iter().flat_map(|m| m.controls.iter()))
    }

    pub fn control(&self, id: &str) -> Option<&SurfaceControl> {
        self.all_controls().find(|c| c.id == id)
    }

    pub fn default_values(&self) -> BTreeMap<String, f64> {
        self.all_controls()
            .map(|c| (c.id.clone(), normalize_value(c, c.default_value)))
            .collect()
    }
}

fn normalize_value(ctrl: &SurfaceControl, raw: f64) -> f64 {
    if !raw.is_finite() {
        return ctrl.default_value;
    }
    match ctrl.kind {
        ControlKind::Toggle => {
            if raw >= 0.5 {
                1.0
            } else {
                0.0
            }
        }
        ControlKind::Selector | ControlKind::Trigger => raw.round().clamp(ctrl.min, ctrl.max),
        ControlKind::Fader | ControlKind::Knob => match ctrl.taper {
            TaperKind::L6Audio => {
                if raw <= -65.0 {
                    SILENCE_DB as f64
                } else {
                    let cc = db_to_cc(raw.clamp(ctrl.min, ctrl.max) as f32);
                    cc_to_db(cc) as f64
                }
            }
            TaperKind::CenterEq | TaperKind::CenterPan | TaperKind::Linear => {
                let clamped = raw.clamp(ctrl.min, ctrl.max);
                ((clamped * 10.0).round()) / 10.0
            }
        },
    }
}

fn value_to_cc(ctrl: &SurfaceControl, val: f64) -> u8 {
    match ctrl.kind {
        ControlKind::Toggle => {
            if val >= 0.5 {
                127
            } else {
                0
            }
        }
        _ => match ctrl.taper {
            TaperKind::L6Audio => db_to_cc(val as f32),
            TaperKind::CenterEq => {
                let max_abs = ctrl.max.abs().max(1.0);
                let clamped = val.clamp(-max_abs, max_abs);
                if clamped >= 0.0 {
                    (64.0 + clamped / max_abs * 63.0).round().clamp(64.0, 127.0) as u8
                } else {
                    (64.0 + clamped / max_abs * 64.0).round().clamp(0.0, 64.0) as u8
                }
            }
            TaperKind::CenterPan => (val.round().clamp(-64.0, 63.0) + 64.0) as u8,
            TaperKind::Linear => {
                let norm = ((val - ctrl.min) / (ctrl.max - ctrl.min)).clamp(0.0, 1.0);
                (norm * 127.0).round() as u8
            }
        },
    }
}

fn cc_to_value(ctrl: &SurfaceControl, cc_val: u8) -> f64 {
    let cc_val = cc_val.min(127);
    match ctrl.kind {
        ControlKind::Toggle => {
            if cc_val >= 64 {
                1.0
            } else {
                0.0
            }
        }
        _ => match ctrl.taper {
            TaperKind::L6Audio => cc_to_db(cc_val) as f64,
            TaperKind::CenterEq => {
                let max_abs = ctrl.max.abs().max(1.0);
                let raw = if cc_val >= 64 {
                    (cc_val as f64 - 64.0) / 63.0 * max_abs
                } else {
                    (cc_val as f64 - 64.0) / 64.0 * max_abs
                };
                (raw * 10.0).round() / 10.0
            }
            TaperKind::CenterPan => (cc_val as i16 - 64) as f64,
            TaperKind::Linear => {
                let raw = ctrl.min + (cc_val as f64 / 127.0) * (ctrl.max - ctrl.min);
                (raw * 100.0).round() / 100.0
            }
        },
    }
}

fn default_encode(
    ctrl: &SurfaceControl,
    midi_ch: u8,
    prev_val: f64,
    next_val: f64,
) -> Vec<Vec<u8>> {
    let ch = midi_ch.clamp(1, 16) - 1;
    if ctrl.program_change {
        let idx = ((next_val.round() as i32) - 1).clamp(0, 127) as u8;
        return vec![vec![0xC0 | ch, idx]];
    }
    if let Some(note) = ctrl.note {
        return vec![vec![0x90 | ch, note, 100], vec![0x80 | ch, note, 0]];
    }
    if let Some(cc) = ctrl.cc {
        let status = 0xB0 | ch;
        let to_cc = value_to_cc(ctrl, next_val);
        if ctrl.kind == ControlKind::Fader {
            let from_cc = value_to_cc(ctrl, prev_val);
            return ramp_ccs(from_cc, to_cc, 6)
                .into_iter()
                .map(|v| vec![status, cc, v])
                .collect();
        }
        return vec![vec![status, cc, to_cc]];
    }
    Vec::new()
}

fn format_control_summary(
    spec: &SurfaceSpec,
    ctrl: &SurfaceControl,
    prev: f64,
    next: f64,
) -> String {
    let strip_owner = spec
        .strips
        .iter()
        .find(|s| s.controls.iter().any(|c| c.id == ctrl.id))
        .map(|s| s.label.as_str());
    let title = match strip_owner {
        Some(owner) => format!("{owner} {}", ctrl.label),
        None => ctrl.label.clone(),
    };
    match ctrl.kind {
        ControlKind::Toggle => format!("{title}: {}", if next >= 0.5 { "ON" } else { "OFF" }),
        ControlKind::Trigger => format!("{} をトリガーしました", ctrl.label),
        ControlKind::Selector => format!("{}: {:.0}", ctrl.label, next),
        ControlKind::Fader | ControlKind::Knob => {
            let fmt_v = |v: f64| -> String {
                if ctrl.taper == TaperKind::L6Audio && v <= -65.0 {
                    "-∞ dB".into()
                } else if let Some(ref u) = ctrl.unit {
                    if v > 0.0 && u == "dB" {
                        format!("+{v:.1} {u}")
                    } else {
                        format!("{v:.1} {u}")
                    }
                } else {
                    format!("{v:.0}")
                }
            };
            format!("{title}: {} → {}", fmt_v(prev), fmt_v(next))
        }
    }
}

fn kdl_value_to_lua(lua: &Lua, val: &KdlValue<'_>) -> mlua::Result<LuaValue> {
    if val.is_null() {
        Ok(LuaValue::Nil)
    } else if let Some(b) = val.as_bool() {
        Ok(LuaValue::Boolean(b))
    } else if let Some(i) = val.as_integer() {
        Ok(LuaValue::Number(i as f64))
    } else if let Some(f) = val.as_float() {
        Ok(LuaValue::Number(f))
    } else if let Some(s) = val.as_string() {
        Ok(LuaValue::String(lua.create_string(s)?))
    } else {
        Ok(LuaValue::Nil)
    }
}

fn kdl_node_to_lua(lua: &Lua, node: &Node<'_>) -> mlua::Result<Table> {
    let t = lua.create_table()?;
    t.set("name", node.name())?;
    if let Some(ty) = node.ty() {
        t.set("ty", ty)?;
    }
    let args = lua.create_table()?;
    for (idx, a) in node.args().enumerate() {
        args.set(idx + 1, kdl_value_to_lua(lua, a)?)?;
    }
    t.set("args", args)?;

    let props = lua.create_table()?;
    for entry in node.entries() {
        if let Some(key) = entry.name() {
            props.set(key, kdl_value_to_lua(lua, entry.value())?)?;
        }
    }
    t.set("props", props)?;

    let children = lua.create_table()?;
    for (idx, child) in node.children().iter().enumerate() {
        children.set(idx + 1, kdl_node_to_lua(lua, child)?)?;
    }
    t.set("children", children)?;
    Ok(t)
}

pub struct SurfaceInstance {
    lua: Lua,
    steps: Arc<AtomicUsize>,
    encode_key: Option<RegistryKey>,
    on_midi_key: Option<RegistryKey>,
    spec: SurfaceSpec,
    values: BTreeMap<String, f64>,
}

impl SurfaceInstance {
    pub fn from_luau(luau_src: &str, kdl_src: &str) -> Result<Self, SurfaceError> {
        let lua = Lua::new();
        lua.set_memory_limit(DEFAULT_MEMORY_LIMIT)
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;

        let globals = lua.globals();
        globals
            .set("SURFACE_KDL", kdl_src)
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;

        // kdl モジュール（spec バリデーション付き kdl.surface と汎用 AST kdl.parse）
        let kdl_mod = lua
            .create_table()
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        let surface_fn = lua
            .create_function(|lua, text: String| {
                let spec = SurfaceSpec::from_kdl_checked(&text)
                    .map_err(|e| mlua::Error::RuntimeError(e.to_string()))?;
                let val = lua.to_value(&spec)?;
                if let LuaValue::Table(ref tbl) = val {
                    let cc_map = lua.create_table()?;
                    for c in spec.all_controls() {
                        if let Some(cc) = c.cc {
                            cc_map.set(c.id.as_str(), cc)?;
                        }
                    }
                    tbl.set("cc_by_id", cc_map)?;
                }
                Ok(val)
            })
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        kdl_mod
            .set("surface", surface_fn)
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;

        let parse_fn = lua
            .create_function(|lua, text: String| {
                let doc = Document::parse(&text)
                    .map_err(|e| mlua::Error::RuntimeError(format!("KDL parse error: {e}")))?;
                let out = lua.create_table()?;
                for (idx, node) in doc.nodes().iter().enumerate() {
                    out.set(idx + 1, kdl_node_to_lua(lua, node)?)?;
                }
                Ok(out)
            })
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        kdl_mod
            .set("parse", parse_fn)
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        globals
            .set("kdl", kdl_mod)
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;

        // taper ヘルパーモジュール
        let taper_mod = lua
            .create_table()
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        taper_mod
            .set(
                "l6_db_to_cc",
                lua.create_function(|_, db: f64| Ok(db_to_cc(db as f32)))
                    .map_err(|e| SurfaceError::Luau(e.to_string()))?,
            )
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        taper_mod
            .set(
                "l6_cc_to_db",
                lua.create_function(|_, cc: u8| Ok(cc_to_db(cc) as f64))
                    .map_err(|e| SurfaceError::Luau(e.to_string()))?,
            )
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        taper_mod
            .set(
                "ramp_ccs",
                lua.create_function(|lua, (from, to, max_steps): (u8, u8, usize)| {
                    let vec = ramp_ccs(from, to, max_steps.clamp(1, 32));
                    let tbl = lua.create_table_with_capacity(vec.len(), 0)?;
                    for (idx, v) in vec.into_iter().enumerate() {
                        tbl.set(idx + 1, v)?;
                    }
                    Ok(tbl)
                })
                .map_err(|e| SurfaceError::Luau(e.to_string()))?,
            )
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        globals
            .set("taper", taper_mod)
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;

        lua.sandbox(true)
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;

        let steps = Arc::new(AtomicUsize::new(0));
        let steps_ref = Arc::clone(&steps);
        lua.set_interrupt(move |_| {
            if steps_ref.fetch_add(1, Ordering::Relaxed) >= DEFAULT_INSTRUCTION_LIMIT {
                Err(mlua::Error::RuntimeError(format!(
                    "instruction limit exceeded ({DEFAULT_INSTRUCTION_LIMIT})"
                )))
            } else {
                Ok(VmState::Continue)
            }
        });

        steps.store(0, Ordering::Relaxed);
        let ret: Table = lua
            .load(luau_src)
            .set_name("@surface.luau")
            .eval()
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;

        let surface_val: LuaValue = ret
            .get("surface")
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        let spec: SurfaceSpec = lua.from_value(surface_val).map_err(|e| {
            SurfaceError::Spec(format!("invalid surface table returned by Luau: {e}"))
        })?;
        spec.validate()?;

        let encode_key = match ret
            .get::<LuaValue>("encode")
            .map_err(|e| SurfaceError::Luau(e.to_string()))?
        {
            LuaValue::Function(f) => Some(
                lua.create_registry_value(f)
                    .map_err(|e| SurfaceError::Luau(e.to_string()))?,
            ),
            LuaValue::Nil => None,
            other => {
                return Err(SurfaceError::Luau(format!(
                    "encode must be a function, got {}",
                    other.type_name()
                )));
            }
        };

        let on_midi_key = match ret
            .get::<LuaValue>("on_midi")
            .map_err(|e| SurfaceError::Luau(e.to_string()))?
        {
            LuaValue::Function(f) => Some(
                lua.create_registry_value(f)
                    .map_err(|e| SurfaceError::Luau(e.to_string()))?,
            ),
            LuaValue::Nil => None,
            other => {
                return Err(SurfaceError::Luau(format!(
                    "on_midi must be a function, got {}",
                    other.type_name()
                )));
            }
        };

        let values = spec.default_values();
        Ok(Self {
            lua,
            steps,
            encode_key,
            on_midi_key,
            spec,
            values,
        })
    }

    pub fn builtin_l6max() -> Result<Self, SurfaceError> {
        Self::from_luau(BUILTIN_L6MAX_LUAU, BUILTIN_L6MAX_KDL)
    }

    pub fn load_from_dir_or_builtin(
        surfaces_dir: &Path,
        gear_id: &str,
    ) -> Result<Self, SurfaceError> {
        let stem = sanitize_stem(gear_id)
            .ok_or_else(|| SurfaceError::Spec(format!("invalid gear_id: '{gear_id}'")))?;
        let kdl_path = surfaces_dir.join(format!("{stem}.kdl"));
        let luau_path = surfaces_dir.join(format!("{stem}.luau"));

        let kdl_src = if kdl_path.is_file() {
            std::fs::read_to_string(&kdl_path).map_err(|source| SurfaceError::Io {
                path: kdl_path.display().to_string(),
                source,
            })?
        } else if stem == "l6max" {
            BUILTIN_L6MAX_KDL.to_string()
        } else {
            return Err(SurfaceError::Spec(format!(
                "no surface KDL found for '{gear_id}'"
            )));
        };

        let luau_src = if luau_path.is_file() {
            std::fs::read_to_string(&luau_path).map_err(|source| SurfaceError::Io {
                path: luau_path.display().to_string(),
                source,
            })?
        } else if stem == "l6max" {
            BUILTIN_L6MAX_LUAU.to_string()
        } else {
            "return { surface = kdl.surface(SURFACE_KDL) }\n".to_string()
        };

        Self::from_luau(&luau_src, &kdl_src)
    }

    pub fn spec(&self) -> &SurfaceSpec {
        &self.spec
    }

    pub fn values(&self) -> &BTreeMap<String, f64> {
        &self.values
    }

    pub fn inherit_matching_values(&mut self, prev_values: &BTreeMap<String, f64>) {
        for ctrl in self.spec.all_controls() {
            if let Some(&old) = prev_values.get(&ctrl.id) {
                self.values
                    .insert(ctrl.id.clone(), normalize_value(ctrl, old));
            }
        }
    }

    pub fn apply_edits(&mut self, edits: &[ControlEdit]) -> Result<EditOutcome, SurfaceError> {
        let mut summaries = Vec::new();
        let mut midi_frames = Vec::new();

        for edit in edits {
            if !edit.value.is_finite() {
                return Err(SurfaceError::Spec(format!(
                    "edit value for '{}' must be finite",
                    edit.control_id
                )));
            }
            let ctrl = self
                .spec
                .control(&edit.control_id)
                .ok_or_else(|| SurfaceError::UnknownControl(edit.control_id.clone()))?
                .clone();

            let prev = self
                .values
                .get(&ctrl.id)
                .copied()
                .unwrap_or(ctrl.default_value);
            let raw_target = match edit.mode {
                EditMode::Set => edit.value,
                EditMode::Delta => {
                    let base =
                        if ctrl.taper == TaperKind::L6Audio && prev <= -65.0 && edit.value > 0.0 {
                            ctrl.min
                        } else {
                            prev
                        };
                    base + edit.value
                }
            };
            let next = normalize_value(&ctrl, raw_target);

            let custom_frames = self.call_luau_encode(&ctrl.id, next, prev)?;
            let frames = match custom_frames {
                Some(f) => f,
                None => default_encode(&ctrl, self.spec.midi_channel, prev, next),
            };
            self.values.insert(ctrl.id.clone(), next);
            summaries.push(format_control_summary(&self.spec, &ctrl, prev, next));
            midi_frames.extend(frames);
        }

        Ok(EditOutcome {
            summaries,
            midi_frames,
            values: self.values.clone(),
        })
    }

    fn call_luau_encode(
        &self,
        control_id: &str,
        next_val: f64,
        prev_val: f64,
    ) -> Result<Option<Vec<Vec<u8>>>, SurfaceError> {
        let Some(ref key) = self.encode_key else {
            return Ok(None);
        };
        self.steps.store(0, Ordering::Relaxed);
        let func: Function = self
            .lua
            .registry_value(key)
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        let values_tbl = self
            .lua
            .to_value(&self.values)
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        let res: LuaValue = func
            .call((control_id, next_val, prev_val, values_tbl))
            .map_err(|e| SurfaceError::Luau(e.to_string()))?;
        match res {
            LuaValue::Nil => Ok(None),
            LuaValue::Table(outer) => {
                let mut frames = Vec::new();
                for pair in outer.sequence_values::<Table>() {
                    let inner = pair.map_err(|e| SurfaceError::Luau(e.to_string()))?;
                    let mut bytes = Vec::new();
                    for b in inner.sequence_values::<u8>() {
                        bytes.push(b.map_err(|e| SurfaceError::Luau(e.to_string()))?);
                    }
                    if !bytes.is_empty() {
                        frames.push(bytes);
                    }
                }
                Ok(Some(frames))
            }
            other => Err(SurfaceError::Luau(format!(
                "encode must return table or nil, got {}",
                other.type_name()
            ))),
        }
    }

    pub fn observe_midi(&mut self, bytes: &[u8]) -> BTreeMap<String, f64> {
        let mut changed = BTreeMap::new();
        if bytes.len() < 2 {
            return changed;
        }

        if let Some(ref key) = self.on_midi_key {
            self.steps.store(0, Ordering::Relaxed);
            if let Ok(func) = self.lua.registry_value::<Function>(key)
                && let Ok(bytes_tbl) = self.lua.to_value(bytes)
                && let Ok(vals_tbl) = self.lua.to_value(&self.values)
                && let Ok(LuaValue::Table(map)) = func.call::<LuaValue>((bytes_tbl, vals_tbl))
            {
                for pair in map.pairs::<String, f64>().flatten() {
                    let (id, raw_v) = pair;
                    if let Some(ctrl) = self.spec.control(&id).cloned() {
                        let norm = normalize_value(&ctrl, raw_v);
                        self.values.insert(id.clone(), norm);
                        changed.insert(id, norm);
                    }
                }
                if !changed.is_empty() {
                    return changed;
                }
            }
        }

        let ch = self.spec.midi_channel.clamp(1, 16) - 1;
        if bytes[0] == (0xC0 | ch) {
            let pc = (bytes[1] & 0x7F) as f64 + 1.0;
            let targets: Vec<_> = self
                .spec
                .all_controls()
                .filter(|c| c.program_change)
                .cloned()
                .collect();
            for ctrl in targets {
                let norm = normalize_value(&ctrl, pc);
                self.values.insert(ctrl.id.clone(), norm);
                changed.insert(ctrl.id, norm);
            }
            return changed;
        }

        if bytes.len() >= 3 && bytes[0] == (0xB0 | ch) {
            let cc = bytes[1] & 0x7F;
            let val = bytes[2] & 0x7F;
            let targets: Vec<_> = self
                .spec
                .all_controls()
                .filter(|c| c.cc == Some(cc))
                .cloned()
                .collect();
            for ctrl in targets {
                let decoded = cc_to_value(&ctrl, val);
                let norm = normalize_value(&ctrl, decoded);
                self.values.insert(ctrl.id.clone(), norm);
                changed.insert(ctrl.id, norm);
            }
        }
        changed
    }
}

fn sanitize_stem(id: &str) -> Option<String> {
    let trimmed = id.trim();
    if trimmed.is_empty()
        || trimmed.starts_with('.')
        || trimmed.contains("..")
        || trimmed.contains('/')
        || trimmed.contains('\\')
        || trimmed.contains('\0')
    {
        return None;
    }
    Some(
        trimmed
            .chars()
            .map(|c| {
                if c == ':' || c.is_whitespace() {
                    '_'
                } else {
                    c
                }
            })
            .collect(),
    )
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct FileStamp {
    kdl: Option<(Option<SystemTime>, u64)>,
    luau: Option<(Option<SystemTime>, u64)>,
}

fn read_file_stamp(surfaces_dir: &Path, gear_id: &str) -> Option<FileStamp> {
    let stem = sanitize_stem(gear_id)?;
    let meta_pair = |p: PathBuf| -> Option<(Option<SystemTime>, u64)> {
        let m = std::fs::metadata(p).ok()?;
        Some((m.modified().ok(), m.len()))
    };
    Some(FileStamp {
        kdl: meta_pair(surfaces_dir.join(format!("{stem}.kdl"))),
        luau: meta_pair(surfaces_dir.join(format!("{stem}.luau"))),
    })
}

/// ファイルの `(mtime, len)` を監視して `.luau` / `.kdl` を無停止ホットリロードし、
/// エラー時は直前の正常インスタンスと現在値を保持するホスト。
pub struct SurfaceHost {
    surfaces_dir: PathBuf,
    gear_id: String,
    instance: SurfaceInstance,
    last_stamp: Option<FileStamp>,
    last_error: Option<String>,
    revision: u64,
}

impl SurfaceHost {
    pub fn new(surfaces_dir: PathBuf, gear_id: impl Into<String>) -> Result<Self, SurfaceError> {
        let gear_id = gear_id.into();
        let instance = SurfaceInstance::load_from_dir_or_builtin(&surfaces_dir, &gear_id)?;
        let last_stamp = read_file_stamp(&surfaces_dir, &gear_id);
        Ok(Self {
            surfaces_dir,
            gear_id,
            instance,
            last_stamp,
            last_error: None,
            revision: 1,
        })
    }

    /// ホットリロードを試み、再読込が行われた場合は `true` を返す。
    pub fn reload_if_changed(&mut self) -> bool {
        let current_stamp = read_file_stamp(&self.surfaces_dir, &self.gear_id);
        if current_stamp == self.last_stamp {
            return false;
        }
        self.last_stamp = current_stamp;
        match SurfaceInstance::load_from_dir_or_builtin(&self.surfaces_dir, &self.gear_id) {
            Ok(mut next) => {
                next.inherit_matching_values(self.instance.values());
                self.instance = next;
                self.last_error = None;
                self.revision += 1;
                true
            }
            Err(err) => {
                self.last_error = Some(err.to_string());
                false
            }
        }
    }

    pub fn instance(&self) -> &SurfaceInstance {
        &self.instance
    }

    pub fn instance_mut(&mut self) -> &mut SurfaceInstance {
        &mut self.instance
    }

    pub fn bump_revision(&mut self) -> u64 {
        self.revision += 1;
        self.revision
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn last_error(&self) -> Option<&str> {
        self.last_error.as_deref()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kdl_spec_validates_builtin_l6max_and_rejects_invalid_invariants() {
        let spec = SurfaceSpec::from_kdl_checked(BUILTIN_L6MAX_KDL).unwrap();
        assert_eq!(spec.id, "l6max");
        assert_eq!(spec.title, "ZOOM LiveTrak L6max");
        assert_eq!(spec.midi_channel, 1);
        assert_eq!(spec.strips.len(), 6);
        assert!(spec.master.is_some());

        let bad_ch = r#"
            surface "x" title="Bad" midi-channel=17 {
                strip 1 label="Ch 1" {
                    control "c1" kind="fader" section="faders" label="V" min=0.0 max=1.0 step=0.1 default=0.5 cc=7
                }
            }
        "#;
        assert!(matches!(
            SurfaceSpec::from_kdl_checked(bad_ch),
            Err(SurfaceError::Spec(_))
        ));

        let dup_id = r#"
            surface "x" title="Dup" midi-channel=1 {
                strip 1 label="Ch 1" {
                    control "dup" kind="fader" section="faders" label="V1" min=0.0 max=1.0 step=0.1 default=0.5 cc=7
                    control "dup" kind="fader" section="faders" label="V2" min=0.0 max=1.0 step=0.1 default=0.5 cc=8
                }
            }
        "#;
        assert!(matches!(
            SurfaceSpec::from_kdl_checked(dup_id),
            Err(SurfaceError::Spec(_))
        ));
    }

    #[test]
    fn luau_calls_kdl_surface_and_kdl_parse_and_customizes_strip_labels() {
        let custom_luau = r#"
            local spec = kdl.surface(SURFACE_KDL)
            local custom = kdl.parse('alias strip=1 label="Ryusei Vocal"; alias strip=2 label="Ouma Guitar"')
            for _, node in ipairs(custom) do
                if node.name == "alias" then
                    local idx = node.props.strip
                    local lbl = node.props.label
                    if spec.strips[idx] ~= nil then
                        spec.strips[idx].label = lbl
                    end
                end
            end
            return { surface = spec }
        "#;

        let mut inst = SurfaceInstance::from_luau(custom_luau, BUILTIN_L6MAX_KDL).unwrap();
        assert_eq!(inst.spec().strips[0].label, "Ryusei Vocal");
        assert_eq!(inst.spec().strips[1].label, "Ouma Guitar");

        let out = inst
            .apply_edits(&[ControlEdit {
                control_id: "track.1.volume".into(),
                mode: EditMode::Delta,
                value: 3.0,
            }])
            .unwrap();
        let next_db = inst.values()["track.1.volume"];
        assert!((next_db - (-3.0)).abs() < 0.25, "got {next_db}");
        assert!(out.midi_frames.len() >= 2);
        assert_eq!(out.midi_frames.last().unwrap()[0], 0xB0);
        assert_eq!(out.midi_frames.last().unwrap()[1], 7);
    }

    #[test]
    fn bidirectional_observe_midi_updates_live_values_in_sync_with_hardware() {
        let mut inst = SurfaceInstance::builtin_l6max().unwrap();
        let changed = inst.observe_midi(&[0xB0, 7, 100]);
        assert!((changed["track.1.volume"] - 0.0).abs() < 0.05);
        assert!((inst.values()["track.1.volume"] - 0.0).abs() < 0.05);

        inst.apply_edits(&[ControlEdit {
            control_id: "track.1.volume".into(),
            mode: EditMode::Delta,
            value: 3.0,
        }])
        .unwrap();
        assert!((inst.values()["track.1.volume"] - 3.0).abs() < 0.25);

        let scene_changed = inst.observe_midi(&[0xC0, 4]);
        assert_eq!(scene_changed["scene"], 5.0);

        // MONITOR (cc=15) と SUB-OUT (cc=16) の出力フェーダー操作＆実機 MIDI 逆方向同期
        let out_edits = inst
            .apply_edits(&[
                ControlEdit {
                    control_id: "monitor.volume".into(),
                    mode: EditMode::Delta,
                    value: 3.0,
                },
                ControlEdit {
                    control_id: "sub_out.volume".into(),
                    mode: EditMode::Set,
                    value: 0.0,
                },
            ])
            .unwrap();
        assert!((inst.values()["monitor.volume"] - (-3.0)).abs() < 0.25);
        assert!((inst.values()["sub_out.volume"] - 0.0).abs() < 0.05);
        assert!(out_edits.summaries.iter().any(|s| s.contains("MONITOR:")));
        assert!(out_edits.summaries.iter().any(|s| s.contains("SUB-OUT:")));
        assert!(
            out_edits
                .midi_frames
                .iter()
                .any(|f| f[0] == 0xB0 && f[1] == 15)
        );
        assert!(
            out_edits
                .midi_frames
                .iter()
                .any(|f| f == &vec![0xB0, 16, 100])
        );

        let mon_hw = inst.observe_midi(&[0xB0, 15, 100]);
        assert!((mon_hw["monitor.volume"] - 0.0).abs() < 0.05);
        let sub_hw = inst.observe_midi(&[0xB0, 16, 40]);
        assert!((sub_hw["sub_out.volume"] - (-20.0)).abs() < 0.05);
    }

    #[test]
    fn surface_host_hot_reloads_luau_preserving_live_values_and_survives_broken_script() {
        let dir = tempfile::tempdir().unwrap();
        let mut host = SurfaceHost::new(dir.path().to_path_buf(), "l6max").unwrap();
        host.instance_mut()
            .apply_edits(&[ControlEdit {
                control_id: "track.1.volume".into(),
                mode: EditMode::Set,
                value: -2.0,
            }])
            .unwrap();
        let saved_val = host.instance().values()["track.1.volume"];

        // ユーザーカスタムの l6max.luau を配置 -> ホットリロードされ、フェーダー現在値 (-2.0 dB) も維持される
        std::fs::write(
            dir.path().join("l6max.luau"),
            r#"
                local spec = kdl.surface(SURFACE_KDL)
                spec.strips[1].label = "Lead Vox"
                return { surface = spec }
            "#,
        )
        .unwrap();
        assert!(host.reload_if_changed());
        assert_eq!(host.instance().spec().strips[0].label, "Lead Vox");
        assert!((host.instance().values()["track.1.volume"] - saved_val).abs() < 0.01);
        assert!(host.last_error().is_none());

        // 壊れたスクリプトを保存しても旧 VM ("Lead Vox") が生き続け、last_error に記録される
        std::fs::write(dir.path().join("l6max.luau"), "return { broken = ").unwrap();
        assert!(!host.reload_if_changed());
        assert_eq!(host.instance().spec().strips[0].label, "Lead Vox");
        assert!(host.last_error().is_some());
    }

    #[test]
    fn custom_gear_kdl_without_luau_uses_neutral_passthrough_not_l6max_taper() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("customsynth.kdl"),
            r#"
                surface "customsynth" title="Custom Synth" midi-channel=1 {
                    strip 1 label="Synth" {
                        control "track.1.volume" kind="fader" section="faders" label="Level" min=0.0 max=100.0 step=1.0 default=0.0 cc=7 taper="linear"
                    }
                }
            "#,
        )
        .unwrap();

        let mut inst =
            SurfaceInstance::load_from_dir_or_builtin(dir.path(), "customsynth").unwrap();
        let out = inst
            .apply_edits(&[ControlEdit {
                control_id: "track.1.volume".into(),
                mode: EditMode::Set,
                value: 50.0,
            }])
            .unwrap();
        // linear 50% (0..100 -> CC 0..127) は CC 64 になる（L6max テーパーなら 50 dB -> CC 127 に張り付いてしまう）
        assert_eq!(out.midi_frames.last().unwrap(), &vec![0xB0, 7, 64]);
    }
}
