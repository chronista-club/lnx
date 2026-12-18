//! `gear` channel の wire 型。ドメイン固有の Track / lane は含めない。
use crate::GearState;
use serde::{Deserialize, Serialize};

pub const CHANNEL: &str = "gear";

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Hello {
    pub protocol_version: u32,
    pub client_id: String,
    pub display_name: String,
    pub auth_token: String,
    #[serde(default)]
    pub native_midi: bool,
    #[serde(default)]
    pub initial_enabled_profiles: Vec<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SetEnabled {
    pub gear_id: String,
    pub enabled: bool,
    pub expected_revision: u64,
    #[serde(default)]
    pub takeover: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Quiesced {
    pub gear_id: String,
    pub lease_token: String,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Control {
    pub id: String,
    pub kind: String,
    #[serde(default)]
    pub outputs: Vec<String>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct NativePorts {
    pub inputs: Vec<String>,
    pub outputs: Vec<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct GearView {
    #[serde(flatten)]
    pub state: GearState,
    pub controls: Vec<Control>,
    pub native_ports: NativePorts,
    pub error: Option<String>,
    /// Gear の設定ポート（Roto の Serial 等）を開いて用事をしている間 true。その間 MIDI は止まる
    #[serde(default)]
    pub configuring: bool,
    /// lnx が最後に選んだ setup。本体の SEL で変えられた分は知らない
    #[serde(default)]
    pub current_setup: Option<u8>,
    /// setup の持ち主（client_id → setup）
    #[serde(default)]
    pub setup_owners: std::collections::BTreeMap<String, Vec<u8>>,
    /// 設定ポートの用事が失敗した理由（他のプロセスがポートを開いている など）
    #[serde(default)]
    pub config_error: Option<String>,
    #[serde(default)]
    pub maker: String,
    #[serde(default)]
    pub model: String,
    #[serde(default)]
    pub kind: String,
    #[serde(default)]
    pub capabilities: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub usb_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub serial: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub firmware: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub asset_id: Option<String>,
    #[serde(default)]
    pub midi_ci_pe: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_midi_summary: Option<String>,
}

impl GearView {
    pub fn display_title(&self) -> String {
        if !self.maker.is_empty() && !self.model.is_empty() {
            if self
                .model
                .to_ascii_lowercase()
                .starts_with(&self.maker.to_ascii_lowercase())
            {
                self.model.clone()
            } else {
                format!("{} {}", self.maker, self.model)
            }
        } else if !self.model.is_empty() {
            self.model.clone()
        } else {
            self.state.name.clone()
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ClientEntry {
    pub client_id: String,
    pub display_name: String,
    pub connected: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct RackView {
    #[serde(default)]
    pub active_profile: String,
    #[serde(default)]
    pub profiles: Vec<String>,
    #[serde(default)]
    pub order: Vec<String>,
}

impl Default for RackView {
    fn default() -> Self {
        Self {
            active_profile: "default".to_string(),
            profiles: vec!["default".to_string()],
            order: Vec::new(),
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct AssignGear {
    pub gear_id: String,
    pub client_id: Option<String>,
    pub expected_revision: u64,
    #[serde(default)]
    pub takeover: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ForgetGear {
    pub gear_id: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ForgetClient {
    pub client_id: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct UpdateGearMeta {
    pub gear_id: String,
    pub maker: String,
    pub model: String,
    pub kind: String,
    #[serde(default)]
    pub capabilities: Vec<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ReorderRack {
    pub gear_ids: Vec<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SaveRackProfile {
    pub name: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SelectRackProfile {
    pub name: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct DeleteRackProfile {
    pub name: String,
}

/// 自分の setup を登録する。空の配列で取り消し。他のアプリの setup は取れない
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SetGearSetups {
    pub gear_id: String,
    pub setups: Vec<u8>,
}

/// lease を持つアプリが、自分の setup の中で切り替える
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SelectSetup {
    pub gear_id: String,
    pub lease_token: String,
    pub setup: u8,
}

/// lease を持つアプリが、表に出すページ（Roto MIDI モードの Page 1–4 = 0..=3）を切り替える
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct SelectGearPage {
    pub gear_id: String,
    pub lease_token: String,
    pub page: u8,
}

/// setup の中身をまるごと書く。lease を持つアプリが、自分の台帳の setup にだけ。
/// サービスが 全席の backup → START → 差分だけ SET / CLEAR → END → 読み戻し照合 をやる。
/// 実行中は `configuring`、失敗は `config_error`。応答は受け付けた時点で返る
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct ApplyGearSetup {
    pub gear_id: String,
    pub lease_token: String,
    pub setup: u8,
    pub content: SetupContent,
}

/// setup 1 つの中身。載っていない席は未設定（CLEAR）にする
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct SetupContent {
    /// 12 文字までの ASCII（本体の画面に出る）
    pub name: String,
    #[serde(default)]
    pub knobs: Vec<KnobConfig>,
    #[serde(default)]
    pub switches: Vec<SwitchConfig>,
}

/// 送る MIDI の種類。つまみは cc7 / cc14 / nrpn7 / nrpn14、ボタンはそれに program_change / note も
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ControlMode {
    Cc7,
    Cc14,
    Nrpn7,
    Nrpn14,
    ProgramChange,
    Note,
}

/// つまみ 1 席（control 00–1F = 8 × 4 ページ）
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct KnobConfig {
    pub control: u8,
    pub mode: ControlMode,
    /// 1–16
    pub channel: u8,
    /// CC 番号（NRPN では未使用）
    #[serde(default)]
    pub param: u8,
    #[serde(default)]
    pub nrpn_address: u16,
    #[serde(default)]
    pub min: u16,
    /// 7bit なら 127 まで、14bit なら 16383 まで
    pub max: u16,
    /// 12 文字までの ASCII
    pub name: String,
    /// 色（0–82 の固定パレット。lnx-gear の roto_palette）
    pub color: u8,
    pub haptics: KnobHaptics,
}

/// つまみの手応え
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case", tag = "kind")]
pub enum KnobHaptics {
    /// 300 度のなめらかな回転。クリック位置（0–127）を 2 つまで
    Smooth {
        #[serde(default)]
        indents: Vec<u8>,
    },
    /// 2–16 段のクリック。段ごとの名前（12 文字まで。段の数 = 名前の数）
    Steps { names: Vec<String> },
    /// 300 度 + 中央のクリック
    CentreIndent,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwitchAction {
    /// 押している間だけ ON
    Push,
    /// 押すたびに ON / OFF
    Toggle,
}

/// ボタン 1 席（control 00–1F）
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct SwitchConfig {
    pub control: u8,
    pub mode: ControlMode,
    pub channel: u8,
    /// CC 番号 / Program 番号 / Note
    #[serde(default)]
    pub param: u8,
    /// NRPN のアドレス。program_change では bank（使わなければ 0xFFFF）
    #[serde(default)]
    pub nrpn_address: u16,
    /// OFF のとき送る値
    #[serde(default)]
    pub min: u16,
    /// ON のとき送る値
    pub max: u16,
    pub name: String,
    pub color: u8,
    pub led_on: u8,
    pub led_off: u8,
    pub action: SwitchAction,
    /// 段のあるボタンの段名（2–16。無ければ空）
    #[serde(default)]
    pub step_names: Vec<String>,
}

/// サービス自身の事実。app が「同梱版が動いているか」「.app を更新したが古い版のままか」を表示するために使う。
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct ServiceInfo {
    /// lnx-server の crate version（`CARGO_PKG_VERSION`）
    pub version: String,
    /// 実行ファイルの絶対パス。取れなければ空
    pub executable: String,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Snapshot {
    pub sequence: u64,
    pub protocol_version: u32,
    pub server_epoch: String,
    pub session_id: String,
    pub gears: Vec<GearView>,
    #[serde(default)]
    pub service: ServiceInfo,
    #[serde(default)]
    pub clients: Vec<ClientEntry>,
    #[serde(default)]
    pub rack: RackView,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProtocolError {
    pub code: String,
    pub message: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Reply {
    pub snapshot: Option<Snapshot>,
    pub error: Option<ProtocolError>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Event {
    State {
        snapshot: Snapshot,
    },
    Quiesce {
        gear_id: String,
        profile_id: String,
        lease_token: String,
    },
    Input {
        gear_id: String,
        lease_token: String,
        sequence: u64,
        timestamp_ns: u64,
        control_id: String,
        /// absolute / relative / button / touch / note の意味を明示する。
        value_kind: String,
        value: f64,
    },
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Present {
    pub gear_id: String,
    pub lease_token: String,
    pub controls: Vec<ControlPresentation>,
}

/// native_midi 拡張。仮想ポート受付ではなく物理 driver 完了を待つ送信。
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SendMidi {
    pub gear_id: String,
    pub lease_token: String,
    pub port_name: String,
    pub bytes: Vec<u8>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ControlPresentation {
    pub id: String,
    pub name: Option<String>,
    pub value: Option<f32>,
    pub color: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Endpoint {
    pub protocol_version: u32,
    pub port: u16,
    pub server_epoch: String,
    pub certificate_der: Vec<u8>,
    pub auth_token: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pid: Option<u32>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Assignment, Lease, Phase};

    #[test]
    fn endpoint_pid_is_optional_and_skips_when_none() {
        let legacy = r#"{"protocol_version":1,"port":54321,"server_epoch":"e1","certificate_der":[1,2],"auth_token":"t1"}"#;
        let parsed: Endpoint = serde_json::from_str(legacy).unwrap();
        assert_eq!(parsed.pid, None);
        let serialized = serde_json::to_string(&parsed).unwrap();
        assert!(!serialized.contains("\"pid\""));

        let with_pid = Endpoint {
            pid: Some(4242),
            ..parsed
        };
        let roundtrip: Endpoint =
            serde_json::from_str(&serde_json::to_string(&with_pid).unwrap()).unwrap();
        assert_eq!(roundtrip.pid, Some(4242));
    }

    #[test]
    fn real_user_home_strips_macos_sandbox_container_suffix() {
        use std::path::Path;
        assert_eq!(
            crate::real_user_home(Path::new(
                "/Users/makomac/Library/Containers/tech.anycreative.lnx/Data"
            )),
            Path::new("/Users/makomac")
        );
        assert_eq!(
            crate::real_user_home(Path::new("/Users/makomac")),
            Path::new("/Users/makomac")
        );
    }

    #[test]
    fn apply_gear_setup_roundtrips_and_defaults() {
        let request = ApplyGearSetup {
            gear_id: "roto".into(),
            lease_token: "boot:4".into(),
            setup: 6,
            content: SetupContent {
                name: "VP".into(),
                knobs: vec![
                    KnobConfig {
                        control: 0,
                        mode: ControlMode::Cc7,
                        channel: 3,
                        param: 20,
                        nrpn_address: 0,
                        min: 0,
                        max: 127,
                        name: "Lane 1".into(),
                        color: 12,
                        haptics: KnobHaptics::Smooth { indents: vec![64] },
                    },
                    KnobConfig {
                        control: 1,
                        mode: ControlMode::Cc14,
                        channel: 3,
                        param: 21,
                        nrpn_address: 0,
                        min: 0,
                        max: 16383,
                        name: "Mode".into(),
                        color: 5,
                        haptics: KnobHaptics::Steps {
                            names: vec!["PIN".into(), "LANE".into(), "FLOW".into()],
                        },
                    },
                    KnobConfig {
                        control: 2,
                        mode: ControlMode::Nrpn14,
                        channel: 3,
                        param: 0,
                        nrpn_address: 0x0102,
                        min: 0,
                        max: 16383,
                        name: "Pan".into(),
                        color: 30,
                        haptics: KnobHaptics::CentreIndent,
                    },
                ],
                switches: vec![SwitchConfig {
                    control: 7,
                    mode: ControlMode::Cc7,
                    channel: 3,
                    param: 27,
                    nrpn_address: 0,
                    min: 0,
                    max: 127,
                    name: "TALK".into(),
                    color: 2,
                    led_on: 2,
                    led_off: 70,
                    action: SwitchAction::Push,
                    step_names: vec![],
                }],
            },
        };
        let got = serde_json::to_string_pretty(&request).unwrap();
        let back: ApplyGearSetup = serde_json::from_str(&got).unwrap();
        assert_eq!(back, request);

        // 省略できる欄（param / nrpn_address / min / indents / step_names）は無くても読める
        let minimal: ApplyGearSetup = serde_json::from_str(
            r#"{"gear_id":"roto","lease_token":"t","setup":6,"content":{"name":"VP",
                "switches":[{"control":7,"mode":"cc7","channel":3,"param":27,"max":127,"name":"TALK",
                "color":2,"led_on":2,"led_off":70,"action":"push"}]}}"#,
        )
        .unwrap();
        assert_eq!(minimal.content.knobs.len(), 0);
        assert_eq!(minimal.content.switches[0].min, 0);
    }

    #[test]
    fn select_gear_page_roundtrips() {
        let request = SelectGearPage {
            gear_id: "roto".into(),
            lease_token: "boot:4".into(),
            page: 2,
        };
        let json = serde_json::to_string(&request).unwrap();
        assert_eq!(
            json,
            r#"{"gear_id":"roto","lease_token":"boot:4","page":2}"#
        );
        let back: SelectGearPage = serde_json::from_str(&json).unwrap();
        assert_eq!(back, request);
    }

    #[test]
    fn gear_setup_fields_roundtrip_and_defaults() {
        let snapshot = Snapshot {
            sequence: 7,
            protocol_version: 1,
            server_epoch: "boot".into(),
            session_id: "v".into(),
            gears: vec![GearView {
                state: GearState {
                    gear_id: "roto".into(),
                    profile_id: "roto".into(),
                    name: "Roto-Control".into(),
                    present: true,
                    assignment: Assignment {
                        client_id: Some("vp".into()),
                        revision: 3,
                        expected: false,
                    },
                    phase: Phase::Active,
                    lease: Some(Lease {
                        session_id: "v".into(),
                        token: "boot:4".into(),
                    }),
                    releasing_to: None,
                },
                controls: vec![],
                native_ports: NativePorts::default(),
                error: None,
                configuring: true,
                current_setup: Some(6),
                setup_owners: [
                    ("ladyland".to_string(), vec![0, 1, 2, 3]),
                    ("vp".to_string(), vec![6]),
                ]
                .into(),
                config_error: None,
                maker: String::new(),
                model: String::new(),
                kind: String::new(),
                capabilities: vec![],
                usb_id: None,
                serial: None,
                firmware: None,
                asset_id: None,
                midi_ci_pe: false,
                last_midi_summary: None,
            }],
            service: ServiceInfo::default(),
            clients: vec![],
            rack: RackView::default(),
        };
        let got = serde_json::to_string_pretty(&snapshot).unwrap();
        let back: Snapshot = serde_json::from_str(&got).unwrap();
        assert_eq!(back, snapshot);

        let minimal: GearView = serde_json::from_str(
            r#"{"gear_id":"nano","profile_id":"nanokontrol","name":"n","present":true,
                "assignment":{"client_id":null,"revision":0,"expected":false},"phase":"off","lease":null,
                "releasing_to":null,"controls":[],"native_ports":{"inputs":[],"outputs":[]},"error":null}"#,
        )
        .unwrap();
        assert!(
            !minimal.configuring
                && minimal.current_setup.is_none()
                && minimal.setup_owners.is_empty()
        );
    }
}
