//! KDL 単一正本 Gear カタログ (`builtin/catalog.kdl`) と USB `VID:PID` / MIDI-CI / 名前推定による型番自動認識。
//! Action: mem_1Ci5zR44QVXb8J6hKFCdhD

use std::collections::{BTreeMap, BTreeSet};

use club_kdl::Document;
use serde::{Deserialize, Serialize};

use crate::midi_identify::ProbedIdentity;

pub const BUILTIN_CATALOG_KDL: &str = include_str!("../builtin/catalog.kdl");

#[derive(Debug, thiserror::Error)]
pub enum CatalogError {
    #[error("catalog KDL parse error: {0}")]
    Kdl(String),
    #[error("catalog validation error: {0}")]
    Validation(String),
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum GearKind {
    Keyboard,
    PadController,
    Mixer,
    KnobController,
    FaderController,
    AudioInterface,
    #[default]
    Custom,
}

impl GearKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Keyboard => "keyboard",
            Self::PadController => "pad_controller",
            Self::Mixer => "mixer",
            Self::KnobController => "knob_controller",
            Self::FaderController => "fader_controller",
            Self::AudioInterface => "audio_interface",
            Self::Custom => "custom",
        }
    }

    pub fn from_id(s: &str) -> Option<Self> {
        match s.trim() {
            "keyboard" | "keys" => Some(Self::Keyboard),
            "pad_controller" | "pads" | "pad" => Some(Self::PadController),
            "mixer" => Some(Self::Mixer),
            "knob_controller" | "knobs" => Some(Self::KnobController),
            "fader_controller" | "faders" => Some(Self::FaderController),
            "audio_interface" | "audio_if" => Some(Self::AudioInterface),
            "custom" | "controller" => Some(Self::Custom),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum GearCapability {
    Keys,
    Pads,
    Faders,
    Knobs,
    Buttons,
    Display,
    Motorized,
    Audio,
}

impl GearCapability {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Keys => "keys",
            Self::Pads => "pads",
            Self::Faders => "faders",
            Self::Knobs => "knobs",
            Self::Buttons => "buttons",
            Self::Display => "display",
            Self::Motorized => "motorized",
            Self::Audio => "audio",
        }
    }

    pub fn from_id(s: &str) -> Option<Self> {
        match s.trim() {
            "keys" => Some(Self::Keys),
            "pads" => Some(Self::Pads),
            "faders" => Some(Self::Faders),
            "knobs" => Some(Self::Knobs),
            "buttons" => Some(Self::Buttons),
            "display" => Some(Self::Display),
            "motorized" => Some(Self::Motorized),
            "audio" => Some(Self::Audio),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct HardwareFingerprint {
    pub usb_vid_pid: Option<(u16, u16)>,
    pub manufacturer: Option<String>,
    pub device_model: Option<String>,
    pub device_name: Option<String>,
    pub serial_number: Option<String>,
    pub usb_location_id: u32,
    pub port_names: Vec<String>,
}

impl HardwareFingerprint {
    pub fn usb_id_string(&self) -> Option<String> {
        self.usb_vid_pid
            .map(|(vid, pid)| format!("{vid:04x}:{pid:04x}"))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct IdentifiedGear {
    pub base_id: String,
    pub profile_id: String,
    pub maker: String,
    pub model: String,
    pub kind: GearKind,
    pub capabilities: Vec<GearCapability>,
    pub asset_id: Option<String>,
    pub usb_id: Option<String>,
    pub serial: Option<String>,
    pub firmware: Option<String>,
    pub midi_ci_pe: bool,
    pub matched_catalog: bool,
}

impl IdentifiedGear {
    pub fn display_name(&self) -> String {
        if self.maker.is_empty()
            || self
                .model
                .to_ascii_lowercase()
                .starts_with(&self.maker.to_ascii_lowercase())
        {
            self.model.clone()
        } else {
            format!("{} {}", self.maker, self.model)
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SysexMatchRule {
    pub mfg_hex: String,
    pub family: u16,
    pub member: Option<u16>,
    pub model_override: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CatalogEntry {
    pub id: String,
    pub maker: String,
    pub model: String,
    pub kind: GearKind,
    pub capabilities: Vec<GearCapability>,
    pub asset_id: Option<String>,
    pub usb_ids: Vec<(u16, u16)>,
    pub sysex_rules: Vec<SysexMatchRule>,
    pub port_patterns: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct Catalog {
    pub vendors: BTreeMap<u16, String>,
    pub entries: Vec<CatalogEntry>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedUnit<T> {
    pub gear_id: String,
    pub identified: IdentifiedGear,
    pub payload: T,
}

fn parse_usb_pair(s: &str) -> Result<(u16, u16), CatalogError> {
    let (v, p) = s
        .split_once(':')
        .ok_or_else(|| CatalogError::Validation(format!("invalid usb VID:PID '{s}'")))?;
    let vid = u16::from_str_radix(v.trim_start_matches("0x"), 16)
        .map_err(|_| CatalogError::Validation(format!("invalid usb VID in '{s}'")))?;
    let pid = u16::from_str_radix(p.trim_start_matches("0x"), 16)
        .map_err(|_| CatalogError::Validation(format!("invalid usb PID in '{s}'")))?;
    Ok((vid, pid))
}

impl Catalog {
    pub fn builtin() -> &'static Self {
        static BUILTIN: std::sync::OnceLock<Catalog> = std::sync::OnceLock::new();
        BUILTIN.get_or_init(|| {
            Self::from_kdl(BUILTIN_CATALOG_KDL).expect("builtin catalog.kdl must be valid")
        })
    }

    pub fn from_kdl(kdl_text: &str) -> Result<Self, CatalogError> {
        let doc = Document::parse(kdl_text).map_err(|e| CatalogError::Kdl(e.to_string()))?;
        let mut vendors = BTreeMap::new();
        let mut entries = Vec::new();
        let mut seen_ids = BTreeSet::new();

        for node in doc.nodes() {
            match node.name() {
                "vendor" => {
                    let vid_i = node
                        .args()
                        .next()
                        .and_then(|v| v.as_integer())
                        .and_then(|v| u16::try_from(v).ok())
                        .ok_or_else(|| {
                            CatalogError::Validation("vendor requires u16 VID argument".into())
                        })?;
                    let name = node
                        .entries()
                        .iter()
                        .find(|e| e.name() == Some("name"))
                        .and_then(|e| e.value().as_string())
                        .filter(|s| !s.trim().is_empty())
                        .ok_or_else(|| {
                            CatalogError::Validation("vendor requires non-empty name".into())
                        })?;
                    vendors.insert(vid_i, name.trim().to_string());
                }
                "gear" => {
                    let id = node
                        .args()
                        .next()
                        .and_then(|v| v.as_string())
                        .filter(|s| !s.trim().is_empty())
                        .ok_or_else(|| CatalogError::Validation("gear requires string id".into()))?
                        .trim()
                        .to_string();
                    if !seen_ids.insert(id.clone()) {
                        return Err(CatalogError::Validation(format!(
                            "duplicate catalog gear id '{id}'"
                        )));
                    }
                    let prop_str = |k: &str| -> Option<String> {
                        node.entries()
                            .iter()
                            .find(|e| e.name() == Some(k))
                            .and_then(|e| e.value().as_string())
                            .map(|s| s.trim().to_string())
                            .filter(|s| !s.is_empty())
                    };
                    let maker = prop_str("maker").ok_or_else(|| {
                        CatalogError::Validation(format!("gear '{id}' missing maker"))
                    })?;
                    let model = prop_str("model").ok_or_else(|| {
                        CatalogError::Validation(format!("gear '{id}' missing model"))
                    })?;
                    let kind_str = prop_str("kind").ok_or_else(|| {
                        CatalogError::Validation(format!("gear '{id}' missing kind"))
                    })?;
                    let kind = GearKind::from_id(&kind_str).ok_or_else(|| {
                        CatalogError::Validation(format!("gear '{id}' unknown kind '{kind_str}'"))
                    })?;
                    let capabilities = prop_str("capabilities")
                        .map(|csv| {
                            csv.split(',')
                                .filter_map(GearCapability::from_id)
                                .collect::<Vec<_>>()
                        })
                        .unwrap_or_default();
                    let asset_id = prop_str("asset");

                    let mut usb_ids = Vec::new();
                    let mut sysex_rules = Vec::new();
                    let mut port_patterns = Vec::new();
                    for child in node.children() {
                        match child.name() {
                            "usb" => {
                                let pair_str =
                                    child.args().next().and_then(|v| v.as_string()).ok_or_else(
                                        || {
                                            CatalogError::Validation(format!(
                                                "gear '{id}' usb node requires VID:PID string"
                                            ))
                                        },
                                    )?;
                                usb_ids.push(parse_usb_pair(pair_str)?);
                            }
                            "sysex-identity" => {
                                let mfg_hex = child
                                    .entries()
                                    .iter()
                                    .find(|e| e.name() == Some("mfg"))
                                    .and_then(|e| e.value().as_string())
                                    .ok_or_else(|| {
                                        CatalogError::Validation(format!(
                                            "gear '{id}' sysex-identity requires mfg"
                                        ))
                                    })?
                                    .to_ascii_lowercase();
                                let family = child
                                    .entries()
                                    .iter()
                                    .find(|e| e.name() == Some("family"))
                                    .and_then(|e| e.value().as_integer())
                                    .and_then(|v| u16::try_from(v).ok())
                                    .ok_or_else(|| {
                                        CatalogError::Validation(format!(
                                            "gear '{id}' sysex-identity requires u16 family"
                                        ))
                                    })?;
                                let member = child
                                    .entries()
                                    .iter()
                                    .find(|e| e.name() == Some("member"))
                                    .and_then(|e| e.value().as_integer())
                                    .and_then(|v| u16::try_from(v).ok());
                                let model_override = child
                                    .entries()
                                    .iter()
                                    .find(|e| e.name() == Some("model"))
                                    .and_then(|e| e.value().as_string())
                                    .map(str::to_string);
                                sysex_rules.push(SysexMatchRule {
                                    mfg_hex,
                                    family,
                                    member,
                                    model_override,
                                });
                            }
                            "port-contains" => {
                                let pat = child
                                    .args()
                                    .next()
                                    .and_then(|v| v.as_string())
                                    .filter(|s| !s.trim().is_empty())
                                    .ok_or_else(|| {
                                        CatalogError::Validation(format!(
                                            "gear '{id}' port-contains requires string"
                                        ))
                                    })?;
                                port_patterns.push(pat.to_ascii_lowercase());
                            }
                            _ => {}
                        }
                    }
                    entries.push(CatalogEntry {
                        id,
                        maker,
                        model,
                        kind,
                        capabilities,
                        asset_id,
                        usb_ids,
                        sysex_rules,
                        port_patterns,
                    });
                }
                _ => {}
            }
        }
        Ok(Self { vendors, entries })
    }

    pub fn entry(&self, id: &str) -> Option<&CatalogEntry> {
        self.entries.iter().find(|e| e.id == id)
    }

    pub fn identify(
        &self,
        fp: &HardwareFingerprint,
        probed: Option<&ProbedIdentity>,
    ) -> IdentifiedGear {
        let device_info = probed.and_then(|p| p.device_info.as_ref());
        let sysex = probed.and_then(|p| p.sysex.as_ref());
        let midi_ci_pe = probed.is_some_and(|p| p.supports_property_exchange);
        let firmware = device_info
            .and_then(|d| d.version.clone())
            .or_else(|| sysex.map(|s| s.version_string()));

        // 1. Exact USB VID:PID match
        let mut matched: Option<&CatalogEntry> = fp
            .usb_vid_pid
            .and_then(|pair| self.entries.iter().find(|e| e.usb_ids.contains(&pair)));

        // 2. SysEx Identity match
        if matched.is_none()
            && let Some(sx) = sysex
        {
            let mfg_hex = sx.manufacturer_hex();
            matched = self.entries.iter().find(|e| {
                e.sysex_rules.iter().any(|r| {
                    r.mfg_hex == mfg_hex
                        && r.family == sx.family
                        && r.member.is_none_or(|m| m == sx.member)
                })
            });
        }

        // 3. Port / model / name substring match (longest pattern wins so specific variants beat generic stems)
        if matched.is_none() {
            let haystacks: Vec<String> = fp
                .device_model
                .iter()
                .chain(fp.device_name.iter())
                .chain(fp.port_names.iter())
                .map(|s| s.to_ascii_lowercase())
                .collect();
            let mut best: Option<(usize, &CatalogEntry)> = None;
            for entry in &self.entries {
                for pat in &entry.port_patterns {
                    if haystacks.iter().any(|h| h.contains(pat))
                        && best.is_none_or(|(len, _)| pat.len() > len)
                    {
                        best = Some((pat.len(), entry));
                    }
                }
            }
            matched = best.map(|(_, e)| e);
        }

        if let Some(entry) = matched {
            let mut model = entry.model.clone();
            if let Some(sx) = sysex {
                let mfg_hex = sx.manufacturer_hex();
                if let Some(ov) = entry
                    .sysex_rules
                    .iter()
                    .find(|r| {
                        r.mfg_hex == mfg_hex
                            && r.family == sx.family
                            && r.member.is_none_or(|m| m == sx.member)
                    })
                    .and_then(|r| r.model_override.as_ref())
                {
                    model = ov.clone();
                }
            }
            if let Some(ci_model) = device_info.and_then(|d| d.model.as_ref())
                && !ci_model.is_empty()
            {
                model = ci_model.clone();
            }

            return IdentifiedGear {
                base_id: entry.id.clone(),
                profile_id: entry.id.clone(),
                maker: entry.maker.clone(),
                model,
                kind: entry.kind,
                capabilities: entry.capabilities.clone(),
                asset_id: entry.asset_id.clone(),
                usb_id: fp.usb_id_string(),
                serial: fp.serial_number.clone(),
                firmware,
                midi_ci_pe,
                matched_catalog: true,
            };
        }

        // 4. First-class Unknown Gear synthesis (never ugly `generic:...`!)
        // Stage 1 (fp のみ) と Stage 2 (MIDI-CI DeviceInfo 到着後) で base_id が変化して
        // Offline Bay に重複エントリが残らないよう、base_id は fp (USB VID:PID / CoreMIDI 名) から決定的に導出する。
        let fp_maker = fp
            .manufacturer
            .as_deref()
            .and_then(clean_manufacturer_name)
            .or_else(|| {
                fp.usb_vid_pid
                    .and_then(|(vid, _)| self.vendors.get(&vid).cloned())
            })
            .unwrap_or_else(|| "MIDI".to_string());

        let fp_raw_model = fp
            .device_model
            .clone()
            .filter(|s| !is_unhelpful_model_name(s))
            .or_else(|| {
                fp.device_name
                    .clone()
                    .filter(|s| !is_unhelpful_model_name(s))
            })
            .or_else(|| {
                fp.port_names
                    .iter()
                    .find(|s| !is_unhelpful_model_name(s))
                    .cloned()
            })
            .or_else(|| fp.port_names.first().cloned())
            .or_else(|| fp.usb_id_string())
            .unwrap_or_else(|| "Controller".to_string());
        let fp_model = strip_leading_maker(&fp_raw_model, &fp_maker);
        let base_id = synthesize_gear_id(&fp_maker, &fp_model, fp.usb_vid_pid);

        let maker = device_info
            .and_then(|d| d.manufacturer.clone())
            .and_then(|s| clean_manufacturer_name(&s))
            .unwrap_or(fp_maker);

        let raw_model = device_info
            .and_then(|d| d.model.clone())
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(fp_raw_model);

        let model = strip_leading_maker(&raw_model, &maker);
        let (kind, capabilities) = infer_kind_and_capabilities(&maker, &model, &fp.port_names);

        IdentifiedGear {
            base_id,
            profile_id: "generic".to_string(),
            maker,
            model,
            kind,
            capabilities,
            asset_id: None,
            usb_id: fp.usb_id_string(),
            serial: fp.serial_number.clone(),
            firmware,
            midi_ci_pe,
            matched_catalog: false,
        }
    }
}

fn clean_manufacturer_name(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let lower = trimmed.to_ascii_lowercase();
    if matches!(
        lower.as_str(),
        "-" | "一般" | "generic" | "unknown" | "usb" | "midi"
    ) {
        return None;
    }
    let mut out = trimmed.to_string();
    for suffix in [
        " Corporation",
        " CORPORATION",
        " Corp.",
        ", Inc.",
        " Inc.",
        " INC.",
        " PROFESSIONAL,LP",
        " Co., Ltd.",
        " Ltd.",
    ] {
        if let Some(stripped) = out.strip_suffix(suffix) {
            out = stripped.trim().to_string();
        }
    }
    (!out.is_empty()).then_some(out)
}

fn is_unhelpful_model_name(s: &str) -> bool {
    let l = s.trim().to_ascii_lowercase();
    l.is_empty()
        || matches!(
            l.as_str(),
            "usb midi" | "usb midi port" | "usb midi device" | "midi" | "port 1"
        )
}

fn strip_leading_maker(model: &str, maker: &str) -> String {
    let m = model.trim();
    if !maker.is_empty()
        && m.len() > maker.len()
        && m.get(..maker.len())
            .is_some_and(|prefix| prefix.eq_ignore_ascii_case(maker))
        && m.get(maker.len()..)
            .is_some_and(|rest| rest.starts_with(' '))
    {
        return m[maker.len()..].trim().to_string();
    }
    m.to_string()
}

pub fn infer_kind_and_capabilities(
    maker: &str,
    model: &str,
    port_names: &[String],
) -> (GearKind, Vec<GearCapability>) {
    let mut product_text = strip_leading_maker(model, maker).to_ascii_lowercase();
    for p in port_names {
        product_text.push(' ');
        product_text.push_str(&strip_leading_maker(p, maker).to_ascii_lowercase());
    }

    let mut caps = BTreeSet::new();
    let kind = if product_text.contains("drum")
        || product_text.contains("pad")
        || product_text.contains("maschine")
        || product_text.contains("mpc")
    {
        caps.insert(GearCapability::Pads);
        GearKind::PadController
    } else if product_text.contains("mix") || product_text.contains("livetrak") {
        caps.insert(GearCapability::Faders);
        caps.insert(GearCapability::Knobs);
        GearKind::Mixer
    } else if product_text.contains("piano")
        || product_text.contains("key")
        || product_text.contains("synth")
        || product_text.contains("juno")
        || product_text.contains("nord")
        || product_text.contains("modx")
        || product_text.contains("montage")
        || product_text.contains("rd-")
        || product_text.contains("cp88")
        || product_text.contains("cp73")
    {
        caps.insert(GearCapability::Keys);
        GearKind::Keyboard
    } else if product_text.contains("fader")
        || product_text.contains("slider")
        || product_text.contains("kontrol")
    {
        caps.insert(GearCapability::Faders);
        caps.insert(GearCapability::Knobs);
        GearKind::FaderController
    } else if product_text.contains("knob")
        || product_text.contains("encoder")
        || product_text.contains("rotary")
        || product_text.contains("twister")
    {
        caps.insert(GearCapability::Knobs);
        caps.insert(GearCapability::Buttons);
        GearKind::KnobController
    } else if product_text.contains("audio") || product_text.contains("interface") {
        caps.insert(GearCapability::Audio);
        GearKind::AudioInterface
    } else if maker.to_ascii_lowercase().contains("nord") {
        caps.insert(GearCapability::Keys);
        GearKind::Keyboard
    } else {
        caps.insert(GearCapability::Knobs);
        caps.insert(GearCapability::Buttons);
        GearKind::Custom
    };

    (kind, caps.into_iter().collect())
}

fn slugify_ascii(s: &str) -> String {
    let mut slug = String::new();
    let mut prev_dash = false;
    for ch in s.chars() {
        if ch.is_ascii_alphanumeric() {
            slug.push(ch.to_ascii_lowercase());
            prev_dash = false;
        } else if !prev_dash && !slug.is_empty() {
            slug.push('-');
            prev_dash = true;
        }
    }
    while slug.ends_with('-') {
        slug.pop();
    }
    slug
}

fn synthesize_gear_id(maker: &str, model: &str, usb_vid_pid: Option<(u16, u16)>) -> String {
    if !is_unhelpful_model_name(model) {
        let raw = if maker.eq_ignore_ascii_case("MIDI") || maker.is_empty() {
            model.to_string()
        } else {
            format!("{maker}-{model}")
        };
        let slug = slugify_ascii(&raw);
        if slug.len() >= 2 {
            return slug;
        }
    }
    if let Some((vid, pid)) = usb_vid_pid {
        return format!("usb-{vid:04x}-{pid:04x}");
    }
    "midi-device".to_string()
}

pub fn assign_multi_unit_ids<T>(
    units: Vec<(HardwareFingerprint, IdentifiedGear, u32, T)>,
) -> Vec<ResolvedUnit<T>> {
    let mut by_base: BTreeMap<String, Vec<(HardwareFingerprint, IdentifiedGear, u32, T)>> =
        BTreeMap::new();
    for unit in units {
        by_base
            .entry(unit.1.base_id.clone())
            .or_default()
            .push(unit);
    }

    let mut out = Vec::new();
    for (base_id, mut group) in by_base {
        group.sort_by(|a, b| {
            let sa = a.0.serial_number.as_deref().unwrap_or("\u{ffff}");
            let sb = b.0.serial_number.as_deref().unwrap_or("\u{ffff}");
            sa.cmp(sb)
                .then_with(|| a.0.usb_location_id.cmp(&b.0.usb_location_id))
                .then_with(|| a.2.cmp(&b.2))
        });
        for (idx, (_fp, identified, _phys_uid, payload)) in group.into_iter().enumerate() {
            let gear_id = if idx == 0 {
                base_id.clone()
            } else {
                format!("{base_id}#{}", idx + 1)
            };
            out.push(ResolvedUnit {
                gear_id,
                identified,
                payload,
            });
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::midi_identify::{MidiCiDeviceInfo, SysexIdentity};

    #[test]
    fn identifies_yamaha_fgdp50_by_vid_pid_and_by_legacy_finger_drum_pad_name() {
        let cat = Catalog::builtin();

        let fp = HardwareFingerprint {
            usb_vid_pid: Some((0x0499, 0x175d)),
            manufacturer: Some("Yamaha Corporation".into()),
            device_model: Some("Finger Drum Pad".into()),
            device_name: Some("Finger Drum Pad".into()),
            serial_number: None,
            usb_location_id: 0x0013_4330,
            port_names: vec!["Finger Drum Pad".into()],
        };
        let fgdp = cat.identify(&fp, None);
        assert_eq!(fgdp.base_id, "fgdp");
        assert_eq!(fgdp.maker, "Yamaha");
        assert_eq!(fgdp.model, "FGDP-50");
        assert_eq!(fgdp.display_name(), "Yamaha FGDP-50");
        assert_eq!(fgdp.kind, GearKind::PadController);
        assert!(fgdp.capabilities.contains(&GearCapability::Pads));
        assert_eq!(fgdp.usb_id.as_deref(), Some("0499:175d"));
        assert!(fgdp.matched_catalog);

        let fp30 = HardwareFingerprint {
            usb_vid_pid: Some((0x0499, 0x175c)),
            port_names: vec!["Finger Drum Pad".into()],
            ..Default::default()
        };
        let fgdp30 = cat.identify(&fp30, None);
        assert_eq!(fgdp30.model, "FGDP-30");

        let legacy_fp = HardwareFingerprint {
            port_names: vec!["finger drum pad".into()],
            ..Default::default()
        };
        let migrated = cat.identify(&legacy_fp, None);
        assert_eq!(migrated.base_id, "fgdp");
        assert_eq!(migrated.model, "FGDP-50");
    }

    #[test]
    fn refines_keystage_49_vs_61_via_sysex_identity_and_unknown_midi2_via_device_info() {
        let cat = Catalog::builtin();

        let ks_fp = HardwareFingerprint {
            usb_vid_pid: Some((0x0944, 0x0219)),
            manufacturer: Some("KORG INC.".into()),
            device_name: Some("Keystage".into()),
            port_names: vec!["Keystage KBD/CTRL".into(), "Keystage DAW IN".into()],
            ..Default::default()
        };
        assert_eq!(cat.identify(&ks_fp, None).model, "Keystage 61");

        let probe_49 = ProbedIdentity {
            sysex: Some(SysexIdentity {
                manufacturer_id: vec![0x42],
                family: 0x0169,
                member: 0x0001,
                version_bytes: [1, 4, 0, 0],
            }),
            midi_ci_muid: Some(0x1234),
            supports_property_exchange: true,
            device_info: None,
        };
        let ks49 = cat.identify(&ks_fp, Some(&probe_49));
        assert_eq!(ks49.base_id, "keystage");
        assert_eq!(ks49.maker, "KORG");
        assert_eq!(ks49.model, "Keystage 49");
        assert_eq!(ks49.firmware.as_deref(), Some("1.4.0.0"));
        assert!(ks49.midi_ci_pe);

        let unknown_usb = HardwareFingerprint {
            usb_vid_pid: Some((0x0582, 0x9999)),
            port_names: vec!["USB MIDI Port".into()],
            ..Default::default()
        };
        let ci_probe = ProbedIdentity {
            sysex: None,
            midi_ci_muid: Some(0x7777),
            supports_property_exchange: true,
            device_info: Some(MidiCiDeviceInfo {
                manufacturer: Some("Roland".into()),
                family: Some("JUNO".into()),
                model: Some("JUNO-X2".into()),
                version: Some("1.02".into()),
            }),
        };
        let stage1_unknown = cat.identify(&unknown_usb, None);
        let juno = cat.identify(&unknown_usb, Some(&ci_probe));
        assert_eq!(
            juno.base_id, stage1_unknown.base_id,
            "Stage 2 MIDI-CI DeviceInfo refinement must keep base_id stable so Offline Bay never duplicates"
        );
        assert_eq!(juno.maker, "Roland");
        assert_eq!(juno.model, "JUNO-X2");
        assert_eq!(juno.display_name(), "Roland JUNO-X2");
        assert_eq!(juno.firmware.as_deref(), Some("1.02"));
        assert!(!juno.matched_catalog);
    }

    #[test]
    fn multibyte_utf8_model_name_never_panics_when_stripping_maker() {
        let cat = Catalog::builtin();
        let jp_fp = HardwareFingerprint {
            usb_vid_pid: Some((0x0944, 0x9876)),
            manufacturer: Some("KORG".into()),
            device_model: Some("コルグ 試作シンセ".into()),
            port_names: vec!["コルグ 試作シンセ".into()],
            ..Default::default()
        };
        let identified = cat.identify(&jp_fp, None);
        assert_eq!(identified.maker, "KORG");
        assert_eq!(identified.model, "コルグ 試作シンセ");
    }

    #[test]
    fn synthesizes_first_class_entry_for_unknown_studio_keyboard_and_splits_multi_units() {
        let cat = Catalog::builtin();

        let studio_keys = HardwareFingerprint {
            usb_vid_pid: Some((0x0499, 0x9991)),
            manufacturer: Some("一般".into()),
            device_name: Some("CP88 Stage Piano".into()),
            port_names: vec!["CP88 Stage Piano".into()],
            ..Default::default()
        };
        let cp88 = cat.identify(&studio_keys, None);
        assert_eq!(cp88.maker, "Yamaha");
        assert_eq!(cp88.model, "CP88 Stage Piano");
        assert_eq!(cp88.kind, GearKind::Keyboard);
        assert!(cp88.capabilities.contains(&GearCapability::Keys));

        let maru_a_fp = HardwareFingerprint {
            usb_vid_pid: Some((0x303a, 0x8000)),
            device_name: Some("MARU01".into()),
            serial_number: Some("maru01-0001".into()),
            usb_location_id: 0x0013_4320,
            port_names: vec!["MARU01".into()],
            ..Default::default()
        };
        let maru_b_fp = HardwareFingerprint {
            usb_vid_pid: Some((0x303a, 0x8000)),
            device_name: Some("MARU01".into()),
            serial_number: Some("maru01-0002".into()),
            usb_location_id: 0x0013_4340,
            port_names: vec!["MARU01".into()],
            ..Default::default()
        };
        let id_a = cat.identify(&maru_a_fp, None);
        let id_b = cat.identify(&maru_b_fp, None);

        let resolved = assign_multi_unit_ids(vec![
            (maru_b_fp, id_b, 200, "ports_b"),
            (maru_a_fp, id_a, 100, "ports_a"),
        ]);
        assert_eq!(resolved.len(), 2);
        assert_eq!(resolved[0].gear_id, "maru");
        assert_eq!(resolved[0].payload, "ports_a");
        assert_eq!(resolved[1].gear_id, "maru#2");
        assert_eq!(resolved[1].payload, "ports_b");
    }

    #[test]
    fn infers_knob_controller_for_unknown_rotary_or_encoder_gear_while_keeping_slider_knob_as_fader()
     {
        let (twister_kind, twister_caps) =
            infer_kind_and_capabilities("DJ TechTools", "Midi Fighter Twister", &[]);
        assert_eq!(twister_kind, GearKind::KnobController);
        assert!(twister_caps.contains(&GearCapability::Knobs));

        let (ec4_kind, _) =
            infer_kind_and_capabilities("Faderfox", "EC4", &["Faderfox EC4 Rotary Encoder".into()]);
        assert_eq!(ec4_kind, GearKind::KnobController);

        let (maudio_kind, _) = infer_kind_and_capabilities("M-Audio", "Hammer 88", &[]);
        assert_eq!(maudio_kind, GearKind::Custom);

        let (knob_kind, _) = infer_kind_and_capabilities("MIDI", "Custom Knob Box", &[]);
        assert_eq!(knob_kind, GearKind::KnobController);

        let (slider_kind, slider_caps) =
            infer_kind_and_capabilities("MIDI", "Studio Surface", &["Studio SLIDER/KNOB".into()]);
        assert_eq!(slider_kind, GearKind::FaderController);
        assert!(slider_caps.contains(&GearCapability::Faders));
    }
}
