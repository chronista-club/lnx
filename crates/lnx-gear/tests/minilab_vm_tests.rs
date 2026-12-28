//! Arturia MiniLab mkII 純粋 Gear VM（クッション①）の TDD テスト。
//! Action: `mem_1CiU2EBX8fuNAidHsNn31x`（派生元: `mem_1CiTQercLpu5Vex4Qt4WcC`）

use lnx_gear::minilab::{
    GearControlEvent, MiniLabEncoderMode, MiniLabLedColor, MiniLabVm, Rgb8,
    encode_minilab_pad_led_sysex, encode_minilab_param_get_sysex, pad_control_id,
    quantize_rgb_to_minilab,
};

#[test]
fn pad_led_sysex_and_8color_quantizer_match_lean_proof_and_palette() {
    assert_eq!(quantize_rgb_to_minilab(Rgb8::OFF), MiniLabLedColor::Off);
    assert_eq!(
        quantize_rgb_to_minilab(Rgb8::new(12, 18, 23)),
        MiniLabLedColor::Off
    );
    assert_eq!(
        quantize_rgb_to_minilab(Rgb8::new(235, 245, 255)),
        MiniLabLedColor::White
    );
    assert_eq!(
        quantize_rgb_to_minilab(Rgb8::new(16, 30, 56)),
        MiniLabLedColor::Blue
    );
    assert_eq!(
        quantize_rgb_to_minilab(Rgb8::new(255, 36, 64)),
        MiniLabLedColor::Red
    );
    assert_eq!(
        quantize_rgb_to_minilab(Rgb8::new(10, 96, 120)),
        MiniLabLedColor::Cyan
    );
    assert_eq!(
        quantize_rgb_to_minilab(Rgb8::new(255, 159, 46)),
        MiniLabLedColor::Yellow
    );
    assert_eq!(
        quantize_rgb_to_minilab(Rgb8::new(20, 220, 80)),
        MiniLabLedColor::Green
    );
    assert_eq!(
        quantize_rgb_to_minilab(Rgb8::new(220, 40, 220)),
        MiniLabLedColor::Magenta
    );

    for pad_idx in 0..16u8 {
        for color in [
            MiniLabLedColor::Off,
            MiniLabLedColor::Red,
            MiniLabLedColor::Green,
            MiniLabLedColor::Yellow,
            MiniLabLedColor::Blue,
            MiniLabLedColor::Magenta,
            MiniLabLedColor::Cyan,
            MiniLabLedColor::White,
        ] {
            let frame = encode_minilab_pad_led_sysex(pad_idx, color).expect("0..16 must be valid");
            assert_eq!(frame.len(), 12);
            assert_eq!(frame[0], 0xF0);
            assert_eq!(frame[11], 0xF7);
            assert_eq!(
                &frame[1..9],
                &[0x00, 0x20, 0x6B, 0x7F, 0x42, 0x02, 0x00, 0x10]
            );
            assert_eq!(frame[9], 0x70 + pad_idx);
            assert!(frame[1..11].iter().all(|&b| b < 128));
        }
    }
    assert!(encode_minilab_pad_led_sysex(16, MiniLabLedColor::White).is_none());
    assert_eq!(pad_control_id(0), Some(0x70));
    assert_eq!(pad_control_id(15), Some(0x7F));
    assert_eq!(pad_control_id(16), None);

    let get_frame = encode_minilab_param_get_sysex(0x06, 0x30);
    assert_eq!(
        get_frame,
        [
            0xF0, 0x00, 0x20, 0x6B, 0x7F, 0x42, 0x01, 0x00, 0x06, 0x30, 0xF7
        ]
    );
}

#[test]
fn relative_1_2_3_and_absolute_encoders_decode_without_value_jump() {
    assert_eq!(MiniLabEncoderMode::Absolute.decode_relative_ticks(64), None);
    assert_eq!(
        MiniLabEncoderMode::Relative1.decode_relative_ticks(65),
        Some(1)
    );
    assert_eq!(
        MiniLabEncoderMode::Relative1.decode_relative_ticks(61),
        Some(-3)
    );
    assert_eq!(
        MiniLabEncoderMode::Relative2.decode_relative_ticks(2),
        Some(2)
    );
    assert_eq!(
        MiniLabEncoderMode::Relative2.decode_relative_ticks(0x7E),
        Some(-2)
    );
    assert_eq!(
        MiniLabEncoderMode::Relative2.decode_relative_ticks(0),
        Some(0)
    );
    assert_eq!(
        MiniLabEncoderMode::Relative2.decode_relative_ticks(64),
        Some(0)
    );
    assert_eq!(
        MiniLabEncoderMode::Relative3.decode_relative_ticks(17),
        Some(1)
    );
    assert_eq!(
        MiniLabEncoderMode::Relative3.decode_relative_ticks(13),
        Some(-3)
    );

    let mut vm = MiniLabVm::new();

    // Factory Memory 8: Encoder 1 (CC 112) & Encoder 9 (CC 114) are Relative #1
    assert_eq!(
        vm.decode_packet(&[0xB0, 112, 65]),
        vec![GearControlEvent::EncoderDelta { index: 0, ticks: 1 }]
    );
    assert_eq!(
        vm.decode_packet(&[0xB0, 112, 61]),
        vec![GearControlEvent::EncoderDelta {
            index: 0,
            ticks: -3
        }]
    );
    assert!(vm.decode_packet(&[0xB0, 112, 64]).is_empty());
    assert_eq!(
        vm.decode_packet(&[0xB0, 114, 66]),
        vec![GearControlEvent::EncoderDelta { index: 8, ticks: 2 }]
    );

    // Encoder 2 (CC 74) is Absolute out of the box
    assert_eq!(
        vm.decode_packet(&[0xB0, 74, 127]),
        vec![GearControlEvent::KnobAbsolute {
            index: 1,
            normalized: 1.0
        }]
    );

    // Push clicks on Enc 1 (CC 113) and Enc 9 (CC 115)
    assert_eq!(
        vm.decode_packet(&[0xB0, 113, 127]),
        vec![GearControlEvent::EncoderPush {
            index: 0,
            pressed: true
        }]
    );
    assert_eq!(
        vm.decode_packet(&[0xB0, 113, 0]),
        vec![GearControlEvent::EncoderPush {
            index: 0,
            pressed: false
        }]
    );
    assert_eq!(
        vm.decode_packet(&[0xB0, 115, 127]),
        vec![GearControlEvent::EncoderPush {
            index: 8,
            pressed: true
        }]
    );

    // Shift + Enc 1 (CC 7 -> idx 7) & Shift + Enc 9 (CC 116 -> idx 6)
    assert_eq!(
        vm.decode_packet(&[0xB0, 7, 127]),
        vec![GearControlEvent::KnobAbsolute {
            index: 7,
            normalized: 1.0
        }]
    );
    assert_eq!(
        vm.decode_packet(&[0xB0, 116, 0]),
        vec![GearControlEvent::KnobAbsolute {
            index: 6,
            normalized: 0.0
        }]
    );

    // Working Memory reply switches Encoder 2 (ctrl 0x01) to Relative #2 (opt = 0x02)
    assert!(
        vm.decode_packet(&[
            0xF0, 0x00, 0x20, 0x6B, 0x7F, 0x42, 0x02, 0x00, 0x06, 0x01, 0x02, 0xF7
        ])
        .is_empty()
    );
    assert_eq!(
        vm.decode_packet(&[0xB0, 74, 0x7E]),
        vec![GearControlEvent::EncoderDelta {
            index: 1,
            ticks: -2
        }]
    );

    // Working Memory reply switches Encoder 2 (ctrl 0x01) to Relative #3 (opt = 0x03)
    assert!(
        vm.decode_packet(&[
            0xF0, 0x00, 0x20, 0x6B, 0x7F, 0x42, 0x02, 0x00, 0x06, 0x01, 0x03, 0xF7
        ])
        .is_empty()
    );
    assert_eq!(
        vm.decode_packet(&[0xB0, 74, 19]),
        vec![GearControlEvent::EncoderDelta { index: 1, ticks: 3 }]
    );
}

#[test]
fn pad_bank1_ch10_notes_and_bank2_switched_ccs_never_collide_with_low_octave_keyboard() {
    let mut vm = MiniLabVm::new();

    // Pad 1 on ch 10 (status 0x99, note 36) -> PadPress(0)
    assert_eq!(
        vm.decode_packet(&[0x99, 36, 110]),
        vec![GearControlEvent::PadPress {
            index: 0,
            velocity: 110
        }]
    );
    assert_eq!(
        vm.decode_packet(&[0x89, 36, 0]),
        vec![GearControlEvent::PadRelease { index: 0 }]
    );

    // 25-key keyboard at Oct -2 sends Note 36 on ch 1 (status 0x90) -> KeyOn, NEVER PadPress
    assert_eq!(
        vm.decode_packet(&[0x90, 36, 95]),
        vec![GearControlEvent::KeyOn {
            channel: 0,
            note: 36,
            velocity: 95
        }]
    );
    // Velocity-0 NoteOn -> KeyOff
    assert_eq!(
        vm.decode_packet(&[0x90, 36, 0]),
        vec![GearControlEvent::KeyOff {
            channel: 0,
            note: 36
        }]
    );

    // Bank 2 Pads 9..16 (Switched CC 22..29) -> PadPress(8..16) / PadRelease(8..16)
    assert_eq!(
        vm.decode_packet(&[0xB0, 22, 127]),
        vec![GearControlEvent::PadPress {
            index: 8,
            velocity: 127
        }]
    );
    assert_eq!(
        vm.decode_packet(&[0xB0, 22, 0]),
        vec![GearControlEvent::PadRelease { index: 8 }]
    );
}

#[test]
fn touch_strips_and_split_sysex_with_realtime_bytes_decode_cleanly() {
    let mut vm = MiniLabVm::new();

    // Center pitch bend (8192 = 0x00, 0x40) -> 0.0
    assert_eq!(
        vm.decode_packet(&[0xE0, 0x00, 0x40]),
        vec![GearControlEvent::PitchBend { bipolar: 0.0 }]
    );
    // Max pitch bend (16383 = 0x7F, 0x7F) -> +1.0
    let max_ev = vm.decode_packet(&[0xE0, 0x7F, 0x7F]);
    assert_eq!(max_ev.len(), 1);
    match max_ev[0] {
        GearControlEvent::PitchBend { bipolar } => assert!((bipolar - 1.0).abs() < 1e-4),
        other => panic!("expected PitchBend, got {other:?}"),
    }

    // Mod strip (CC 1)
    assert_eq!(
        vm.decode_packet(&[0xB0, 1, 127]),
        vec![GearControlEvent::ModStrip { normalized: 1.0 }]
    );

    // Split SysEx across two packets with MIDI RealTime clock (0xF8) interleaved mid-frame:
    // Remap Encoder 2 (ctrl 0x01) CC number from 74 to 85 (param 0x03)
    assert!(
        vm.decode_packet(&[0xF0, 0x00, 0x20, 0xF8, 0x6B, 0x7F])
            .is_empty()
    );
    assert!(
        vm.decode_packet(&[0x42, 0x02, 0x00, 0x03, 0x01, 0xF8, 85, 0xF7])
            .is_empty()
    );
    assert_eq!(
        vm.decode_packet(&[0xB0, 85, 127]),
        vec![GearControlEvent::KnobAbsolute {
            index: 1,
            normalized: 1.0
        }]
    );
}

#[test]
fn led_shadow_diff_memory_recall_resync_quiesce_and_reset_session_cleanup() {
    let mut vm = MiniLabVm::new();

    // Probe burst contains ONLY read-only Working Memory GET (cmd = 0x01, slot = 0x00) frames
    let probes = vm.build_working_memory_probe_sysex();
    assert!(!probes.is_empty());
    for frame in &probes {
        assert_eq!(frame[0], 0xF0);
        assert_eq!(
            frame[6], 0x01,
            "must be read-only GET (0x01), never Flash write"
        );
        assert_eq!(frame[7], 0x00, "must target Working Memory (0x00)");
        assert_eq!(*frame.last().unwrap(), 0xF7);
    }

    let mut desired = [Rgb8::OFF; 16];
    desired[0] = Rgb8::new(235, 245, 255); // White
    desired[8] = Rgb8::new(20, 220, 80); // Green

    // Initial sync sends all 16 pads; repeat sync sends 0; single pad edit sends 1
    assert_eq!(vm.sync_pad_leds(&desired).len(), 16);
    assert!(vm.sync_pad_leds(&desired).is_empty());

    desired[1] = Rgb8::new(255, 36, 64); // Red
    let diff = vm.sync_pad_leds(&desired);
    assert_eq!(diff.len(), 1);
    assert_eq!(diff[0][9], 0x71);
    assert_eq!(diff[0][10], MiniLabLedColor::Red.to_sysex_byte());

    // Hold a keyboard note + non-zero PitchBend, then receive CMD_MEMORY_RECALL (0x05)
    let _ = vm.decode_packet(&[0x90, 60, 100, 0xE0, 0x7F, 0x7F]);
    let recall_events = vm.decode_packet(&[0xF0, 0x00, 0x20, 0x6B, 0x7F, 0x42, 0x05, 0x02, 0xF7]);
    assert_eq!(
        recall_events,
        vec![
            GearControlEvent::KeyOff {
                channel: 0,
                note: 60
            },
            GearControlEvent::PitchBend { bipolar: 0.0 },
        ]
    );
    assert!(vm.take_reprobe_needed());
    assert!(!vm.take_reprobe_needed());
    assert_eq!(vm.sync_pad_leds(&desired).len(), 16);

    // Hold another note + downward PitchBend and trigger Quiesce -> KeyOff + PitchBend(0.0) + 16 Off LEDs
    let _ = vm.decode_packet(&[0x90, 64, 90, 0xE0, 0x00, 0x00]);
    let (quiesce_events, off_frames) = vm.quiesce();
    assert_eq!(
        quiesce_events,
        vec![
            GearControlEvent::KeyOff {
                channel: 0,
                note: 64
            },
            GearControlEvent::PitchBend { bipolar: 0.0 },
        ]
    );
    assert_eq!(off_frames.len(), 16);
    assert!(off_frames.iter().all(|f| f[10] == 0x00));

    // Multi-channel same-note hold (ch1 60 + ch2 60) + non-zero PitchBend + latches -> reset_session() drains all
    let _ = vm.decode_packet(&[
        0xB0, 22, 127, 0xB0, 113, 127, 0x90, 60, 100, 0xE0, 0x7F, 0x7F,
    ]);
    assert_ne!(vm.active_notes_bitmap()[60 / 8] & (1 << (60 % 8)), 0);

    let _ = vm.decode_packet(&[0x91, 60, 100, 0x80, 60, 0]);
    assert_ne!(
        vm.active_notes_bitmap()[60 / 8] & (1 << (60 % 8)),
        0,
        "ch2 still holds note 60, so bitmap bit 60 must remain set"
    );

    let drained = vm.reset_session();
    assert_eq!(vm.active_notes_bitmap(), [0u8; 16]);
    assert_eq!(
        drained,
        vec![
            GearControlEvent::KeyOff {
                channel: 1,
                note: 60
            },
            GearControlEvent::PitchBend { bipolar: 0.0 },
        ]
    );
    assert_eq!(
        vm.decode_packet(&[0xB0, 22, 127]),
        vec![GearControlEvent::PadPress {
            index: 8,
            velocity: 127
        }]
    );
    assert_eq!(
        vm.decode_packet(&[0xB0, 113, 127]),
        vec![GearControlEvent::EncoderPush {
            index: 0,
            pressed: true
        }]
    );
}
