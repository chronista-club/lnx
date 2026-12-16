//! 物理 CoreMIDI ポートとデバイス記述子から `lnx_gear::catalog::Catalog` で正確な型番・種別・複数台 ID を解決する。
//! Action: mem_1Ci5zR44QVXb8J6hKFCdhD

use std::collections::BTreeMap;

use lnx_gear::catalog::{Catalog, HardwareFingerprint, IdentifiedGear, assign_multi_unit_ids};
use lnx_gear::midi_identify::ProbedIdentity;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Port {
    pub uid: u32,
    pub physical_device: u32,
    pub name: String,
    pub input: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PhysicalDeviceInfo {
    pub usb_vid_pid: Option<(u16, u16)>,
    pub usb_location_id: u32,
    pub serial_number: Option<String>,
    pub manufacturer: Option<String>,
    pub device_model: Option<String>,
    pub device_name: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DevicePorts {
    pub ports: Vec<Port>,
    pub error: Option<String>,
    pub identified: Option<IdentifiedGear>,
    pub physical_device: Option<u32>,
}

/// 旧互換テスト・参照用プロファイル一覧（正本は `lnx_gear::catalog::BUILTIN_CATALOG_KDL`）。
pub const PROFILES: &[(&str, &str)] = &[
    ("roto", "Roto-Control"),
    ("lpd8", "LPD8 mk2"),
    ("nanokontrol", "nanoKONTROL2"),
    ("keystage", "Keystage"),
    ("numa", "Numa"),
    ("minilab", "MiniLab"),
    ("fgdp", "FGDP"),
    ("xtouch", "X-Touch"),
    ("l6max", "L6max"),
    ("zenith2", "Zenith 2"),
    ("maru", "maru"),
];

/// ポート名からカタログの正規 ID を引く（純粋）。`"Finger Drum Pad"` → `Some("fgdp")`、`"NCXse"` → `Some("numa")`。
pub fn profile_for_name(name: &str) -> Option<String> {
    let fp = HardwareFingerprint {
        port_names: vec![name.to_string()],
        ..Default::default()
    };
    let id = Catalog::builtin().identify(&fp, None);
    id.matched_catalog.then_some(id.base_id)
}

/// 保存済みの `generic:<ポート名>` が、今はカタログで認識される名前ならその `IdentifiedGear` を返す。
pub fn superseded_generic_gear(id: &str) -> Option<IdentifiedGear> {
    let raw_name = id.strip_prefix("generic:")?;
    let fp = HardwareFingerprint {
        port_names: vec![raw_name.to_string()],
        ..Default::default()
    };
    let identified = Catalog::builtin().identify(&fp, None);
    identified.matched_catalog.then_some(identified)
}

pub fn superseded_generic(id: &str) -> bool {
    superseded_generic_gear(id).is_some()
}

/// Plug & Identify 本番用: 実際に接続されている物理デバイスだけを型番認識し、同型複数台は `<id>#2` へ自動分離して返す。
pub fn discover_connected(
    ports: &[Port],
    devices: &BTreeMap<u32, PhysicalDeviceInfo>,
    probes: &BTreeMap<u32, ProbedIdentity>,
) -> BTreeMap<String, DevicePorts> {
    let mut by_phys: BTreeMap<u32, Vec<Port>> = BTreeMap::new();
    for port in ports {
        if port.physical_device == 0 || port.name.starts_with("Lnx/") {
            continue;
        }
        by_phys
            .entry(port.physical_device)
            .or_default()
            .push(port.clone());
    }

    let catalog = Catalog::builtin();
    let mut units = Vec::with_capacity(by_phys.len());
    for (phys_id, mut dev_ports) in by_phys {
        dev_ports.sort_by_key(|p| (p.input, p.name.contains(" EXT"), p.name.clone(), p.uid));
        let info = devices.get(&phys_id).cloned().unwrap_or_default();
        let fp = HardwareFingerprint {
            usb_vid_pid: info.usb_vid_pid,
            manufacturer: info.manufacturer,
            device_model: info.device_model,
            device_name: info.device_name,
            serial_number: info.serial_number,
            usb_location_id: info.usb_location_id,
            port_names: dev_ports.iter().map(|p| p.name.clone()).collect(),
        };
        let identified = catalog.identify(&fp, probes.get(&phys_id));
        units.push((fp, identified, phys_id, (phys_id, dev_ports)));
    }

    let mut out = BTreeMap::new();
    for resolved in assign_multi_unit_ids(units) {
        let (phys_id, dev_ports) = resolved.payload;
        out.insert(
            resolved.gear_id,
            DevicePorts {
                ports: dev_ports,
                error: None,
                identified: Some(resolved.identified),
                physical_device: Some(phys_id),
            },
        );
    }
    out
}

/// ポート一覧のみからの認識ヘルパー（単体テスト用）。
pub fn inventory(ports: &[Port]) -> BTreeMap<String, DevicePorts> {
    discover_connected(ports, &BTreeMap::new(), &BTreeMap::new())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn port(uid: u32, physical_device: u32, name: &str, input: bool) -> Port {
        Port {
            uid,
            physical_device,
            name: name.into(),
            input,
        }
    }

    #[test]
    fn hub_replacement_and_port_reordering_keep_the_profile_identity() {
        let before = inventory(&[port(1, 11, "nanoKONTROL2 SLIDER/KNOB", true)]);
        let after = inventory(&[
            port(33, 22, "nanoKONTROL2 CTRL", false),
            port(44, 22, "nanoKONTROL2 SLIDER/KNOB", true),
        ]);
        assert_eq!(before["nanokontrol"].ports.len(), 1);
        assert_eq!(after["nanokontrol"].ports.len(), 2);
        assert!(after["nanokontrol"].error.is_none());
    }

    #[test]
    fn multiport_device_is_one_device_and_two_units_split_cleanly_with_hash_index() {
        let ports = [
            port(1, 11, "Keystage KBD/CTRL", true),
            port(2, 11, "Keystage DAW IN", true),
            port(3, 11, "Keystage CTRL", false),
        ];
        assert_eq!(inventory(&ports)["keystage"].ports.len(), 3);

        let mut two_units = ports.to_vec();
        two_units.push(port(4, 22, "Keystage KBD/CTRL", true));
        let found = inventory(&two_units);
        assert_eq!(found["keystage"].ports.len(), 3);
        assert_eq!(found["keystage#2"].ports.len(), 1);
        assert!(found["keystage"].error.is_none());
        assert!(found["keystage#2"].error.is_none());
    }

    #[test]
    fn virtual_ports_are_ignored_and_unknown_physical_ports_become_first_class_entries() {
        let found = inventory(&[
            port(1, 0, "Lnx/vp/lease | Roto-Control", true),
            port(2, 55, "Lnx/ladyland/lease | Keystage", true),
            port(3, 0, "Ladyland RotoInject", false),
            port(4, 55, "Unknown Box", true),
        ]);
        assert_eq!(found.len(), 1);
        assert_eq!(found["unknown-box"].ports.len(), 1);
        assert_eq!(
            found["unknown-box"].identified.as_ref().unwrap().model,
            "Unknown Box"
        );
    }

    #[test]
    fn yamaha_fgdp50_finger_drum_pad_is_recognized_and_supersedes_old_generic_entry() {
        let mut devices = BTreeMap::new();
        devices.insert(
            77,
            PhysicalDeviceInfo {
                usb_vid_pid: Some((0x0499, 0x175d)),
                usb_location_id: 0x0013_4330,
                serial_number: None,
                manufacturer: Some("Yamaha Corporation".into()),
                device_model: Some("Finger Drum Pad".into()),
                device_name: Some("Finger Drum Pad".into()),
            },
        );
        let found = discover_connected(
            &[
                port(1, 77, "Finger Drum Pad", true),
                port(2, 77, "Finger Drum Pad", false),
            ],
            &devices,
            &BTreeMap::new(),
        );
        let fgdp = &found["fgdp"];
        assert_eq!(fgdp.ports.len(), 2);
        let id = fgdp.identified.as_ref().unwrap();
        assert_eq!(id.maker, "Yamaha");
        assert_eq!(id.model, "FGDP-50");
        assert_eq!(id.display_name(), "Yamaha FGDP-50");

        assert!(superseded_generic("generic:finger drum pad"));
        assert!(superseded_generic("generic:Zenith 2"));
        assert!(!superseded_generic("generic:studio keyboard midi"));
    }

    #[test]
    fn l6max_zenith2_maru_numa_and_xtouch_are_recognized() {
        let found = inventory(&[
            port(1, 61, "L6max Mixer Control Port", true),
            port(2, 61, "L6max Mixer Control Port", false),
            port(3, 61, "L6max MIDI I/O Port", true),
            port(4, 62, "Zenith 2", true),
            port(5, 62, "Zenith 2", false),
            port(6, 63, "MARU01", true),
            port(7, 63, "MARU01", false),
            port(8, 64, "NCXse-keyboard", true),
            port(9, 64, "NCXse-controller", true),
            port(10, 65, "X-Touch EXT", true),
            port(11, 65, "X-Touch INT", true),
        ]);
        assert_eq!(found["l6max"].ports.len(), 3);
        assert_eq!(found["zenith2"].ports.len(), 2);
        assert_eq!(found["maru"].ports.len(), 2);
        assert_eq!(found["numa"].ports.len(), 2);
        assert_eq!(found["xtouch"].ports.len(), 2);
        assert_eq!(found["xtouch"].ports[0].name, "X-Touch INT");
    }
}
