//! ZOOM LiveTrak L6max — dB ⇄ CC 非線形オーディオテーパー・なめらかランプ・ミキサー状態機械（純粋計算、I/O なし）
//! Action: mem_1ChvHW1ooNUMqGpvidBHGQ

use serde::{Deserialize, Serialize};

pub const TRACK_COUNT: usize = 6;
/// CC 0（完全絞り `-∞` 相当）。JSON シリアライズ可能な有限値として -90.0 dB で表現する。
pub const SILENCE_DB: f32 = -90.0;
pub const MIN_FINITE_DB: f32 = -60.0;
pub const MAX_DB: f32 = 10.0;
pub const UNITY_CC: u8 = 100;
pub const MAX_EQ_DB: f32 = 12.0;
const RAMP_MAX_STEPS: usize = 6;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EqBand {
    High,
    Mid,
    Low,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SendBus {
    Aux1,
    Aux2,
    Efx,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum L6maxPreset {
    McMode,
    AllUnmute,
    UnityReset,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum L6maxAction {
    AdjustTrackVolumeDb {
        track: u8,
        delta_db: f32,
    },
    SetTrackVolumeDb {
        track: u8,
        db: f32,
    },
    SetTrackMute {
        track: u8,
        muted: bool,
    },
    SetTrackPan {
        track: u8,
        pan: i8,
    },
    AdjustTrackEqDb {
        track: u8,
        band: EqBand,
        delta_db: f32,
    },
    SetTrackEqDb {
        track: u8,
        band: EqBand,
        db: f32,
    },
    AdjustTrackSendDb {
        track: u8,
        bus: SendBus,
        delta_db: f32,
    },
    SetTrackSendDb {
        track: u8,
        bus: SendBus,
        db: f32,
    },
    AdjustMasterVolumeDb {
        delta_db: f32,
    },
    SetMasterVolumeDb {
        db: f32,
    },
    AdjustMonitorVolumeDb {
        delta_db: f32,
    },
    SetMonitorVolumeDb {
        db: f32,
    },
    AdjustSubOutVolumeDb {
        delta_db: f32,
    },
    SetSubOutVolumeDb {
        db: f32,
    },
    RecallScene {
        scene: u8,
    },
    TriggerPad {
        pad: u8,
    },
    ApplyPreset {
        preset: L6maxPreset,
    },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TrackStrip {
    pub track: u8,
    pub label: String,
    pub volume_db: f32,
    pub volume_cc: u8,
    pub muted: bool,
    pub pan: i8,
    pub eq_high_db: f32,
    pub eq_mid_db: f32,
    pub eq_low_db: f32,
    pub aux1_db: f32,
    pub aux2_db: f32,
    pub efx_db: f32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct L6maxSnapshot {
    pub tracks: Vec<TrackStrip>,
    pub master_volume_db: f32,
    pub master_volume_cc: u8,
    pub monitor_volume_db: f32,
    pub monitor_volume_cc: u8,
    pub sub_out_volume_db: f32,
    pub sub_out_volume_cc: u8,
    pub scene: u8,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AppliedChange {
    pub summary: String,
    pub midi_frames: Vec<Vec<u8>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct L6maxCcMap {
    /// MIDI channel 1..=16 (default 1)
    pub channel: u8,
    pub track_volume: [u8; TRACK_COUNT],
    pub track_mute: [u8; TRACK_COUNT],
    pub track_pan: [u8; TRACK_COUNT],
    pub track_eq_high: [u8; TRACK_COUNT],
    pub track_eq_mid: [u8; TRACK_COUNT],
    pub track_eq_low: [u8; TRACK_COUNT],
    pub track_aux1: [u8; TRACK_COUNT],
    pub track_aux2: [u8; TRACK_COUNT],
    pub track_efx: [u8; TRACK_COUNT],
    pub master_volume: u8,
    pub monitor_volume: u8,
    pub sub_out_volume: u8,
    pub pad_notes: [u8; 4],
}

impl Default for L6maxCcMap {
    fn default() -> Self {
        Self {
            channel: 1,
            track_volume: [7, 8, 9, 10, 11, 12],
            track_mute: [20, 21, 22, 23, 24, 25],
            track_pan: [28, 29, 30, 31, 32, 33],
            track_eq_high: [40, 41, 42, 43, 44, 45],
            track_eq_mid: [48, 49, 50, 51, 52, 53],
            track_eq_low: [56, 57, 58, 59, 60, 61],
            track_aux1: [70, 71, 72, 73, 74, 75],
            track_aux2: [76, 77, 78, 79, 80, 81],
            track_efx: [84, 85, 86, 87, 88, 89],
            master_volume: 14,
            monitor_volume: 15,
            sub_out_volume: 16,
            pad_notes: [60, 61, 62, 63],
        }
    }
}

#[derive(Debug, Clone)]
pub struct L6maxMixer {
    map: L6maxCcMap,
    snapshot: L6maxSnapshot,
}

/// 非線形オーディオテーパー: dB → MIDI CC (0..=127)
/// - `<= -65 dB` または `-inf` → `0`
/// - `-60.0 ..= -20.0 dB` → `1 ..= 40`
/// - `-20.0 ..= 0.0 dB`   → `40 ..= 100`（実用域 0.33 dB / step、`0.0 dB = CC 100`）
/// - `0.0 ..= +10.0 dB`   → `100 ..= 127`
pub fn db_to_cc(db: f32) -> u8 {
    if db.is_nan() || db <= -65.0 {
        return 0;
    }
    let clamped = db.clamp(MIN_FINITE_DB, MAX_DB);
    let raw = if clamped <= -20.0 {
        1.0 + (clamped - MIN_FINITE_DB) / 40.0 * 39.0
    } else if clamped <= 0.0 {
        40.0 + (clamped - (-20.0)) / 20.0 * 60.0
    } else {
        100.0 + clamped / MAX_DB * 27.0
    };
    raw.round().clamp(1.0, 127.0) as u8
}

/// 非線形オーディオテーパー: MIDI CC (0..=127) → dB（0.1 dB 単位丸め、CC 0 は `SILENCE_DB`）
pub fn cc_to_db(cc: u8) -> f32 {
    let cc = cc.min(127);
    if cc == 0 {
        return SILENCE_DB;
    }
    let raw = if cc <= 40 {
        MIN_FINITE_DB + (cc as f32 - 1.0) / 39.0 * 40.0
    } else if cc <= UNITY_CC {
        -20.0 + (cc as f32 - 40.0) / 60.0 * 20.0
    } else {
        (cc as f32 - 100.0) / 27.0 * MAX_DB
    };
    (raw * 10.0).round() / 10.0
}

fn eq_db_to_cc(db: f32) -> u8 {
    let clamped = if db.is_nan() {
        0.0
    } else {
        db.clamp(-MAX_EQ_DB, MAX_EQ_DB)
    };
    if clamped >= 0.0 {
        (64.0 + clamped / MAX_EQ_DB * 63.0)
            .round()
            .clamp(64.0, 127.0) as u8
    } else {
        (64.0 + clamped / MAX_EQ_DB * 64.0).round().clamp(0.0, 64.0) as u8
    }
}

fn cc_to_eq_db(cc: u8) -> f32 {
    let cc = cc.min(127);
    let raw = if cc >= 64 {
        (cc as f32 - 64.0) / 63.0 * MAX_EQ_DB
    } else {
        (cc as f32 - 64.0) / 64.0 * MAX_EQ_DB
    };
    (raw * 10.0).round() / 10.0
}

fn pan_to_cc(pan: i8) -> u8 {
    let clamped = pan.clamp(-64, 63) as i16;
    (clamped + 64) as u8
}

fn cc_to_pan(cc: u8) -> i8 {
    (cc.min(127) as i16 - 64) as i8
}

/// `from` から `to` へ最大 `max_steps` ステップで単調に遷移する CC 列（最終要素は必ず `to`）。
pub fn ramp_ccs(from: u8, to: u8, max_steps: usize) -> Vec<u8> {
    let to = to.min(127);
    let from = from.min(127);
    if from == to || max_steps <= 1 {
        return vec![to];
    }
    let diff = (to as i32 - from as i32).unsigned_abs() as usize;
    let steps = diff.min(max_steps);
    let mut out = Vec::with_capacity(steps);
    for i in 1..=steps {
        let ratio = i as f32 / steps as f32;
        let v = (from as f32 + (to as f32 - from as f32) * ratio).round() as u8;
        if out.last().copied() != Some(v) {
            out.push(v);
        }
    }
    if out.last().copied() != Some(to) {
        out.push(to);
    }
    out
}

fn fmt_db(db: f32) -> String {
    if db <= -65.0 {
        "-∞ dB".to_string()
    } else if db > 0.0 {
        format!("+{db:.1} dB")
    } else {
        format!("{db:.1} dB")
    }
}

impl Default for L6maxMixer {
    fn default() -> Self {
        Self::new(L6maxCcMap::default())
    }
}

impl L6maxMixer {
    pub fn new(map: L6maxCcMap) -> Self {
        let default_labels = ["Ch 1", "Ch 2", "Ch 3", "Ch 4", "St 5", "St 6"];
        let init_cc = db_to_cc(-6.0);
        let init_db = cc_to_db(init_cc);
        let silence_db = cc_to_db(0);
        let tracks = (0..TRACK_COUNT)
            .map(|idx| TrackStrip {
                track: (idx + 1) as u8,
                label: default_labels[idx].to_string(),
                volume_db: init_db,
                volume_cc: init_cc,
                muted: false,
                pan: 0,
                eq_high_db: 0.0,
                eq_mid_db: 0.0,
                eq_low_db: 0.0,
                aux1_db: silence_db,
                aux2_db: silence_db,
                efx_db: silence_db,
            })
            .collect();
        Self {
            map,
            snapshot: L6maxSnapshot {
                tracks,
                master_volume_db: 0.0,
                master_volume_cc: UNITY_CC,
                monitor_volume_db: init_db,
                monitor_volume_cc: init_cc,
                sub_out_volume_db: init_db,
                sub_out_volume_cc: init_cc,
                scene: 1,
            },
        }
    }

    pub fn snapshot(&self) -> &L6maxSnapshot {
        &self.snapshot
    }

    fn ch_nibble(&self) -> u8 {
        self.map.channel.clamp(1, 16) - 1
    }

    fn cc_status(&self) -> u8 {
        0xB0 | self.ch_nibble()
    }

    fn track_index(track: u8) -> Result<usize, String> {
        if (1..=TRACK_COUNT as u8).contains(&track) {
            Ok((track - 1) as usize)
        } else {
            Err(format!("Track {track} は範囲外です（1..={TRACK_COUNT}）"))
        }
    }

    fn set_track_volume_internal(&mut self, idx: usize, target_db: f32) -> AppliedChange {
        let status = self.cc_status();
        let cc_num = self.map.track_volume[idx];
        let strip = &mut self.snapshot.tracks[idx];
        let prev_db = strip.volume_db;
        let prev_cc = strip.volume_cc;
        let next_cc = db_to_cc(target_db);
        let next_db = cc_to_db(next_cc);
        strip.volume_cc = next_cc;
        strip.volume_db = next_db;
        let frames = ramp_ccs(prev_cc, next_cc, RAMP_MAX_STEPS)
            .into_iter()
            .map(|val| vec![status, cc_num, val])
            .collect();
        AppliedChange {
            summary: format!(
                "Track {} ({}) Volume: {} → {}",
                strip.track,
                strip.label,
                fmt_db(prev_db),
                fmt_db(next_db)
            ),
            midi_frames: frames,
        }
    }

    pub fn apply(&mut self, action: &L6maxAction) -> Result<AppliedChange, String> {
        let status = self.cc_status();
        match *action {
            L6maxAction::AdjustTrackVolumeDb { track, delta_db } => {
                if !delta_db.is_finite() {
                    return Err("delta_db が有限値ではありません".into());
                }
                let idx = Self::track_index(track)?;
                let base = self.snapshot.tracks[idx].volume_db.max(MIN_FINITE_DB);
                Ok(self.set_track_volume_internal(idx, base + delta_db))
            }
            L6maxAction::SetTrackVolumeDb { track, db } => {
                let idx = Self::track_index(track)?;
                Ok(self.set_track_volume_internal(idx, db))
            }
            L6maxAction::SetTrackMute { track, muted } => {
                let idx = Self::track_index(track)?;
                let cc_num = self.map.track_mute[idx];
                self.snapshot.tracks[idx].muted = muted;
                let val = if muted { 127 } else { 0 };
                Ok(AppliedChange {
                    summary: format!(
                        "Track {} ({}): {}",
                        track,
                        self.snapshot.tracks[idx].label,
                        if muted { "Muted" } else { "Unmuted" }
                    ),
                    midi_frames: vec![vec![status, cc_num, val]],
                })
            }
            L6maxAction::SetTrackPan { track, pan } => {
                let idx = Self::track_index(track)?;
                let clamped = pan.clamp(-64, 63);
                self.snapshot.tracks[idx].pan = clamped;
                let cc_num = self.map.track_pan[idx];
                Ok(AppliedChange {
                    summary: format!("Track {track} Pan: {clamped}"),
                    midi_frames: vec![vec![status, cc_num, pan_to_cc(clamped)]],
                })
            }
            L6maxAction::AdjustTrackEqDb {
                track,
                band,
                delta_db,
            } => {
                if !delta_db.is_finite() {
                    return Err("delta_db が有限値ではありません".into());
                }
                let idx = Self::track_index(track)?;
                let cur = match band {
                    EqBand::High => self.snapshot.tracks[idx].eq_high_db,
                    EqBand::Mid => self.snapshot.tracks[idx].eq_mid_db,
                    EqBand::Low => self.snapshot.tracks[idx].eq_low_db,
                };
                self.apply(&L6maxAction::SetTrackEqDb {
                    track,
                    band,
                    db: cur + delta_db,
                })
            }
            L6maxAction::SetTrackEqDb { track, band, db } => {
                let idx = Self::track_index(track)?;
                let cc_val = eq_db_to_cc(db);
                let actual_db = cc_to_eq_db(cc_val);
                let (cc_num, band_name) = match band {
                    EqBand::High => {
                        self.snapshot.tracks[idx].eq_high_db = actual_db;
                        (self.map.track_eq_high[idx], "EQ High")
                    }
                    EqBand::Mid => {
                        self.snapshot.tracks[idx].eq_mid_db = actual_db;
                        (self.map.track_eq_mid[idx], "EQ Mid")
                    }
                    EqBand::Low => {
                        self.snapshot.tracks[idx].eq_low_db = actual_db;
                        (self.map.track_eq_low[idx], "EQ Low")
                    }
                };
                Ok(AppliedChange {
                    summary: format!("Track {track} {band_name}: {}", fmt_db(actual_db)),
                    midi_frames: vec![vec![status, cc_num, cc_val]],
                })
            }
            L6maxAction::AdjustTrackSendDb {
                track,
                bus,
                delta_db,
            } => {
                if !delta_db.is_finite() {
                    return Err("delta_db が有限値ではありません".into());
                }
                let idx = Self::track_index(track)?;
                let cur = match bus {
                    SendBus::Aux1 => self.snapshot.tracks[idx].aux1_db,
                    SendBus::Aux2 => self.snapshot.tracks[idx].aux2_db,
                    SendBus::Efx => self.snapshot.tracks[idx].efx_db,
                }
                .max(MIN_FINITE_DB);
                self.apply(&L6maxAction::SetTrackSendDb {
                    track,
                    bus,
                    db: cur + delta_db,
                })
            }
            L6maxAction::SetTrackSendDb { track, bus, db } => {
                let idx = Self::track_index(track)?;
                let cc_val = db_to_cc(db);
                let actual_db = cc_to_db(cc_val);
                let (cc_num, bus_name) = match bus {
                    SendBus::Aux1 => {
                        self.snapshot.tracks[idx].aux1_db = actual_db;
                        (self.map.track_aux1[idx], "AUX 1")
                    }
                    SendBus::Aux2 => {
                        self.snapshot.tracks[idx].aux2_db = actual_db;
                        (self.map.track_aux2[idx], "AUX 2")
                    }
                    SendBus::Efx => {
                        self.snapshot.tracks[idx].efx_db = actual_db;
                        (self.map.track_efx[idx], "EFX")
                    }
                };
                Ok(AppliedChange {
                    summary: format!("Track {track} {bus_name}: {}", fmt_db(actual_db)),
                    midi_frames: vec![vec![status, cc_num, cc_val]],
                })
            }
            L6maxAction::AdjustMasterVolumeDb { delta_db } => {
                if !delta_db.is_finite() {
                    return Err("delta_db が有限値ではありません".into());
                }
                let base = self.snapshot.master_volume_db.max(MIN_FINITE_DB);
                self.apply(&L6maxAction::SetMasterVolumeDb {
                    db: base + delta_db,
                })
            }
            L6maxAction::SetMasterVolumeDb { db } => {
                let prev_db = self.snapshot.master_volume_db;
                let prev_cc = self.snapshot.master_volume_cc;
                let next_cc = db_to_cc(db);
                let next_db = cc_to_db(next_cc);
                self.snapshot.master_volume_cc = next_cc;
                self.snapshot.master_volume_db = next_db;
                let frames = ramp_ccs(prev_cc, next_cc, RAMP_MAX_STEPS)
                    .into_iter()
                    .map(|val| vec![status, self.map.master_volume, val])
                    .collect();
                Ok(AppliedChange {
                    summary: format!("Master Volume: {} → {}", fmt_db(prev_db), fmt_db(next_db)),
                    midi_frames: frames,
                })
            }
            L6maxAction::AdjustMonitorVolumeDb { delta_db } => {
                if !delta_db.is_finite() {
                    return Err("delta_db が有限値ではありません".into());
                }
                let base = self.snapshot.monitor_volume_db.max(MIN_FINITE_DB);
                self.apply(&L6maxAction::SetMonitorVolumeDb {
                    db: base + delta_db,
                })
            }
            L6maxAction::SetMonitorVolumeDb { db } => {
                let prev_db = self.snapshot.monitor_volume_db;
                let prev_cc = self.snapshot.monitor_volume_cc;
                let next_cc = db_to_cc(db);
                let next_db = cc_to_db(next_cc);
                self.snapshot.monitor_volume_cc = next_cc;
                self.snapshot.monitor_volume_db = next_db;
                let frames = ramp_ccs(prev_cc, next_cc, RAMP_MAX_STEPS)
                    .into_iter()
                    .map(|val| vec![status, self.map.monitor_volume, val])
                    .collect();
                Ok(AppliedChange {
                    summary: format!("MONITOR Volume: {} → {}", fmt_db(prev_db), fmt_db(next_db)),
                    midi_frames: frames,
                })
            }
            L6maxAction::AdjustSubOutVolumeDb { delta_db } => {
                if !delta_db.is_finite() {
                    return Err("delta_db が有限値ではありません".into());
                }
                let base = self.snapshot.sub_out_volume_db.max(MIN_FINITE_DB);
                self.apply(&L6maxAction::SetSubOutVolumeDb {
                    db: base + delta_db,
                })
            }
            L6maxAction::SetSubOutVolumeDb { db } => {
                let prev_db = self.snapshot.sub_out_volume_db;
                let prev_cc = self.snapshot.sub_out_volume_cc;
                let next_cc = db_to_cc(db);
                let next_db = cc_to_db(next_cc);
                self.snapshot.sub_out_volume_cc = next_cc;
                self.snapshot.sub_out_volume_db = next_db;
                let frames = ramp_ccs(prev_cc, next_cc, RAMP_MAX_STEPS)
                    .into_iter()
                    .map(|val| vec![status, self.map.sub_out_volume, val])
                    .collect();
                Ok(AppliedChange {
                    summary: format!("SUB-OUT Volume: {} → {}", fmt_db(prev_db), fmt_db(next_db)),
                    midi_frames: frames,
                })
            }
            L6maxAction::RecallScene { scene } => {
                if !(1..=8).contains(&scene) {
                    return Err(format!("Scene {scene} は範囲外です（1..=8）"));
                }
                self.snapshot.scene = scene;
                let pc_status = 0xC0 | self.ch_nibble();
                Ok(AppliedChange {
                    summary: format!("Scene {scene} を呼び出しました"),
                    midi_frames: vec![vec![pc_status, scene - 1]],
                })
            }
            L6maxAction::TriggerPad { pad } => {
                if !(1..=4).contains(&pad) {
                    return Err(format!("Sound Pad {pad} は範囲外です（1..=4）"));
                }
                let note = self.map.pad_notes[(pad - 1) as usize];
                let ch = self.ch_nibble();
                Ok(AppliedChange {
                    summary: format!("Sound Pad {pad} をトリガーしました"),
                    midi_frames: vec![vec![0x90 | ch, note, 100], vec![0x80 | ch, note, 0]],
                })
            }
            L6maxAction::ApplyPreset { preset } => {
                let mut frames = Vec::new();
                let summary = match preset {
                    L6maxPreset::McMode => {
                        // MC Mode: Ch1 (MC Mic) を 0.0 dB & Unmute & EFX Off、他トラックを -18 dB にダッキング
                        let c1 = self.set_track_volume_internal(0, 0.0);
                        frames.extend(c1.midi_frames);
                        let m1 = self.apply(&L6maxAction::SetTrackMute {
                            track: 1,
                            muted: false,
                        })?;
                        frames.extend(m1.midi_frames);
                        let e1 = self.apply(&L6maxAction::SetTrackSendDb {
                            track: 1,
                            bus: SendBus::Efx,
                            db: SILENCE_DB,
                        })?;
                        frames.extend(e1.midi_frames);
                        for tr in 2..=TRACK_COUNT as u8 {
                            let duck = self.set_track_volume_internal((tr - 1) as usize, -18.0);
                            frames.extend(duck.midi_frames);
                        }
                        "Preset: MC Mode（Ch 1 0.0 dB / 他トラック -18.0 dB ダッキング）"
                            .to_string()
                    }
                    L6maxPreset::AllUnmute => {
                        for tr in 1..=TRACK_COUNT as u8 {
                            let u = self.apply(&L6maxAction::SetTrackMute {
                                track: tr,
                                muted: false,
                            })?;
                            frames.extend(u.midi_frames);
                        }
                        "Preset: 全トラックの Mute を解除しました".to_string()
                    }
                    L6maxPreset::UnityReset => {
                        for tr in 1..=TRACK_COUNT as u8 {
                            let idx = (tr - 1) as usize;
                            let v = self.set_track_volume_internal(idx, -6.0);
                            frames.extend(v.midi_frames);
                            let u = self.apply(&L6maxAction::SetTrackMute {
                                track: tr,
                                muted: false,
                            })?;
                            frames.extend(u.midi_frames);
                        }
                        let mv = self.apply(&L6maxAction::SetMasterVolumeDb { db: 0.0 })?;
                        frames.extend(mv.midi_frames);
                        "Preset: 全トラック -6.0 dB / Master 0.0 dB にリセットしました".to_string()
                    }
                };
                Ok(AppliedChange {
                    summary,
                    midi_frames: frames,
                })
            }
        }
    }

    /// 実機 L6max 側から届いた MIDI CC / Program Change を Shadow State へ反映する。
    pub fn observe_midi(&mut self, msg: &[u8]) -> bool {
        if msg.len() < 2 {
            return false;
        }
        let ch = self.ch_nibble();
        if msg[0] == (0xC0 | ch) {
            let scene = (msg[1] & 0x7F) + 1;
            if (1..=8).contains(&scene) {
                self.snapshot.scene = scene;
                return true;
            }
            return false;
        }
        if msg.len() < 3 || msg[0] != (0xB0 | ch) {
            return false;
        }
        let cc = msg[1] & 0x7F;
        let val = msg[2] & 0x7F;

        if cc == self.map.master_volume {
            self.snapshot.master_volume_cc = val;
            self.snapshot.master_volume_db = cc_to_db(val);
            return true;
        }
        if cc == self.map.monitor_volume {
            self.snapshot.monitor_volume_cc = val;
            self.snapshot.monitor_volume_db = cc_to_db(val);
            return true;
        }
        if cc == self.map.sub_out_volume {
            self.snapshot.sub_out_volume_cc = val;
            self.snapshot.sub_out_volume_db = cc_to_db(val);
            return true;
        }
        for idx in 0..TRACK_COUNT {
            if cc == self.map.track_volume[idx] {
                self.snapshot.tracks[idx].volume_cc = val;
                self.snapshot.tracks[idx].volume_db = cc_to_db(val);
                return true;
            }
            if cc == self.map.track_mute[idx] {
                self.snapshot.tracks[idx].muted = val >= 64;
                return true;
            }
            if cc == self.map.track_pan[idx] {
                self.snapshot.tracks[idx].pan = cc_to_pan(val);
                return true;
            }
            if cc == self.map.track_eq_high[idx] {
                self.snapshot.tracks[idx].eq_high_db = cc_to_eq_db(val);
                return true;
            }
            if cc == self.map.track_eq_mid[idx] {
                self.snapshot.tracks[idx].eq_mid_db = cc_to_eq_db(val);
                return true;
            }
            if cc == self.map.track_eq_low[idx] {
                self.snapshot.tracks[idx].eq_low_db = cc_to_eq_db(val);
                return true;
            }
            if cc == self.map.track_aux1[idx] {
                self.snapshot.tracks[idx].aux1_db = cc_to_db(val);
                return true;
            }
            if cc == self.map.track_aux2[idx] {
                self.snapshot.tracks[idx].aux2_db = cc_to_db(val);
                return true;
            }
            if cc == self.map.track_efx[idx] {
                self.snapshot.tracks[idx].efx_db = cc_to_db(val);
                return true;
            }
        }
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn audio_taper_maps_silence_unity_and_headroom_monotonically_and_serializes_to_json() {
        assert_eq!(db_to_cc(f32::NEG_INFINITY), 0);
        assert_eq!(db_to_cc(SILENCE_DB), 0);
        assert_eq!(db_to_cc(-80.0), 0);
        assert_eq!(db_to_cc(-60.0), 1);
        assert_eq!(db_to_cc(0.0), UNITY_CC);
        assert_eq!(db_to_cc(10.0), 127);
        assert_eq!(db_to_cc(24.0), 127);

        assert_eq!(cc_to_db(0), SILENCE_DB);
        assert!((cc_to_db(1) - (-60.0)).abs() < 0.01);
        assert!((cc_to_db(UNITY_CC) - 0.0).abs() < 0.01);
        assert!((cc_to_db(127) - 10.0).abs() < 0.01);

        let mut prev = cc_to_db(1);
        for cc in 2..=127 {
            let cur = cc_to_db(cc);
            assert!(cur > prev, "cc {cc}: {cur} must be > {prev}");
            prev = cur;
        }

        // SILENCE_DB を含む初期スナップショットが JSON round-trip で壊れないこと
        let mut mixer = L6maxMixer::default();
        mixer
            .apply(&L6maxAction::SetTrackVolumeDb {
                track: 1,
                db: SILENCE_DB,
            })
            .unwrap();
        let json = serde_json::to_string(mixer.snapshot()).unwrap();
        let back: L6maxSnapshot = serde_json::from_str(&json).unwrap();
        assert_eq!(back, *mixer.snapshot());
    }

    #[test]
    fn ramp_ccs_generates_smooth_bounded_glide_ending_at_target() {
        assert_eq!(ramp_ccs(91, 91, 6), vec![91]);
        let up = ramp_ccs(91, 100, 5);
        assert_eq!(*up.last().unwrap(), 100);
        assert!(up.len() <= 5);
        assert!(up.windows(2).all(|w| w[0] < w[1]));

        let down = ramp_ccs(100, 70, 6);
        assert_eq!(*down.last().unwrap(), 70);
        assert_eq!(down.len(), 6);
        assert!(down.windows(2).all(|w| w[0] > w[1]));
    }

    #[test]
    fn adjust_track_volume_by_plus_3db_glides_from_current_db_and_clamps() {
        let mut mixer = L6maxMixer::default();
        assert!((mixer.snapshot().tracks[0].volume_db - (-6.0)).abs() < 0.25);
        let start_cc = mixer.snapshot().tracks[0].volume_cc;

        let change = mixer
            .apply(&L6maxAction::AdjustTrackVolumeDb {
                track: 1,
                delta_db: 3.0,
            })
            .unwrap();

        let after = &mixer.snapshot().tracks[0];
        assert!(
            (after.volume_db - (-3.0)).abs() < 0.25,
            "got {}",
            after.volume_db
        );
        assert!(after.volume_cc > start_cc);
        assert!(change.summary.contains("Track 1"));
        assert!(!change.midi_frames.is_empty());
        assert_eq!(
            change.midi_frames.last().unwrap(),
            &vec![0xB0, 7, after.volume_cc]
        );

        mixer
            .apply(&L6maxAction::AdjustTrackVolumeDb {
                track: 1,
                delta_db: 50.0,
            })
            .unwrap();
        assert!((mixer.snapshot().tracks[0].volume_db - 10.0).abs() < 0.05);
        assert_eq!(mixer.snapshot().tracks[0].volume_cc, 127);
    }

    #[test]
    fn mute_eq_send_scene_pad_and_presets_emit_expected_midi() {
        let mut mixer = L6maxMixer::default();

        let mute = mixer
            .apply(&L6maxAction::SetTrackMute {
                track: 2,
                muted: true,
            })
            .unwrap();
        assert!(mixer.snapshot().tracks[1].muted);
        assert_eq!(mute.midi_frames, vec![vec![0xB0, 21, 127]]);

        let eq = mixer
            .apply(&L6maxAction::AdjustTrackEqDb {
                track: 3,
                band: EqBand::Low,
                delta_db: -3.0,
            })
            .unwrap();
        assert!((mixer.snapshot().tracks[2].eq_low_db - (-3.0)).abs() < 0.3);
        assert_eq!(eq.midi_frames[0][0], 0xB0);
        assert_eq!(eq.midi_frames[0][1], 58);

        let scene = mixer.apply(&L6maxAction::RecallScene { scene: 4 }).unwrap();
        assert_eq!(mixer.snapshot().scene, 4);
        assert_eq!(scene.midi_frames, vec![vec![0xC0, 3]]);

        let pad = mixer.apply(&L6maxAction::TriggerPad { pad: 2 }).unwrap();
        assert_eq!(
            pad.midi_frames,
            vec![vec![0x90, 61, 100], vec![0x80, 61, 0]]
        );

        let mc = mixer
            .apply(&L6maxAction::ApplyPreset {
                preset: L6maxPreset::McMode,
            })
            .unwrap();
        assert!(!mixer.snapshot().tracks[0].muted);
        assert!((mixer.snapshot().tracks[1].volume_db - (-18.0)).abs() < 0.3);
        assert!(!mc.midi_frames.is_empty());

        assert!(
            mixer
                .apply(&L6maxAction::SetTrackMute {
                    track: 9,
                    muted: true
                })
                .is_err()
        );
    }

    #[test]
    fn observe_midi_syncs_hardware_knob_and_program_change_to_shadow_state() {
        let mut mixer = L6maxMixer::default();
        assert!(mixer.observe_midi(&[0xB0, 7, UNITY_CC]));
        assert!((mixer.snapshot().tracks[0].volume_db - 0.0).abs() < 0.05);

        mixer
            .apply(&L6maxAction::AdjustTrackVolumeDb {
                track: 1,
                delta_db: 3.0,
            })
            .unwrap();
        assert!((mixer.snapshot().tracks[0].volume_db - 3.0).abs() < 0.25);

        assert!(mixer.observe_midi(&[0xC0, 2]));
        assert_eq!(mixer.snapshot().scene, 3);

        assert!(!mixer.observe_midi(&[0xB1, 7, 50]));
    }
}
