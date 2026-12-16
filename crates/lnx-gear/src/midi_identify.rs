//! Universal MIDI Identity Request/Reply (`F0 7E .. 06 01/02 .. F7`) と
//! MIDI 2.0 MIDI-CI Discovery (`0x70`/`0x71`) & Property Exchange `DeviceInfo` (`0x34`/`0x35`) の純粋計算。
//! Action: mem_1Ci5zR44QVXb8J6hKFCdhD

use serde::{Deserialize, Serialize};

/// Universal Non-Real-Time Identity Request (Broadcast device ID = 0x7F).
pub const IDENTITY_REQUEST_SYSEX: [u8; 6] = [0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7];

/// MIDI-CI Broadcast Destination MUID (28-bit all 1s = 0x0FFF_FFFF, encoded as four 7-bit `0x7F` bytes).
pub const MIDI_CI_BROADCAST_MUID: u32 = 0x0FFF_FFFF;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SysexIdentity {
    /// 1 byte (e.g. `[0x42]` KORG, `[0x43]` Yamaha) or 3 bytes (`[0x00, hi, lo]`).
    pub manufacturer_id: Vec<u8>,
    pub family: u16,
    pub member: u16,
    pub version_bytes: [u8; 4],
}

impl SysexIdentity {
    pub fn manufacturer_hex(&self) -> String {
        self.manufacturer_id
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<Vec<_>>()
            .join("")
    }

    pub fn version_string(&self) -> String {
        if self
            .version_bytes
            .iter()
            .all(|&b| (0x20..=0x7e).contains(&b))
        {
            String::from_utf8_lossy(&self.version_bytes)
                .trim()
                .to_string()
        } else {
            format!(
                "{}.{}.{}.{}",
                self.version_bytes[0],
                self.version_bytes[1],
                self.version_bytes[2],
                self.version_bytes[3]
            )
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct MidiCiDeviceInfo {
    pub manufacturer: Option<String>,
    pub family: Option<String>,
    pub model: Option<String>,
    pub version: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MidiCiEvent {
    DiscoveryReply {
        source_muid: u32,
        identity: SysexIdentity,
        supports_property_exchange: bool,
    },
    DeviceInfoReply {
        source_muid: u32,
        request_id: u8,
        info: MidiCiDeviceInfo,
    },
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProbedIdentity {
    pub sysex: Option<SysexIdentity>,
    pub midi_ci_muid: Option<u32>,
    pub supports_property_exchange: bool,
    pub device_info: Option<MidiCiDeviceInfo>,
}

fn encode_u14_le(v: usize) -> [u8; 2] {
    [(v & 0x7F) as u8, ((v >> 7) & 0x7F) as u8]
}

fn decode_u14_le(b: &[u8]) -> u16 {
    (b[0] as u16) | ((b[1] as u16) << 7)
}

pub fn encode_muid_7bit(muid: u32) -> [u8; 4] {
    [
        (muid & 0x7F) as u8,
        ((muid >> 7) & 0x7F) as u8,
        ((muid >> 14) & 0x7F) as u8,
        ((muid >> 21) & 0x7F) as u8,
    ]
}

pub fn decode_muid_7bit(b: &[u8]) -> Option<u32> {
    if b.len() < 4 || b[..4].iter().any(|&x| x >= 0x80) {
        return None;
    }
    Some((b[0] as u32) | ((b[1] as u32) << 7) | ((b[2] as u32) << 14) | ((b[3] as u32) << 21))
}

fn is_valid_sysex_envelope(bytes: &[u8], min_len: usize) -> bool {
    bytes.len() >= min_len
        && bytes.first() == Some(&0xF0)
        && bytes.last() == Some(&0xF7)
        && bytes[1..bytes.len() - 1].iter().all(|&b| b < 0x80)
}

pub fn build_identity_request() -> Vec<u8> {
    IDENTITY_REQUEST_SYSEX.to_vec()
}

pub fn parse_identity_reply(bytes: &[u8]) -> Option<SysexIdentity> {
    if !is_valid_sysex_envelope(bytes, 15) {
        return None;
    }
    if bytes[1] != 0x7E || bytes[3] != 0x06 || bytes[4] != 0x02 {
        return None;
    }
    let (manufacturer_id, offset) = if bytes[5] == 0x00 {
        if bytes.len() < 17 {
            return None;
        }
        (bytes[5..8].to_vec(), 8)
    } else {
        (vec![bytes[5]], 6)
    };
    if offset + 8 >= bytes.len() {
        return None;
    }
    let family = decode_u14_le(&bytes[offset..offset + 2]);
    let member = decode_u14_le(&bytes[offset + 2..offset + 4]);
    let version_bytes = [
        bytes[offset + 4],
        bytes[offset + 5],
        bytes[offset + 6],
        bytes[offset + 7],
    ];
    Some(SysexIdentity {
        manufacturer_id,
        family,
        member,
        version_bytes,
    })
}

pub fn build_midi_ci_discovery(source_muid: u32) -> Vec<u8> {
    let mut out = Vec::with_capacity(32);
    out.extend_from_slice(&[0xF0, 0x7E, 0x7F, 0x0D, 0x70, 0x02]);
    out.extend_from_slice(&encode_muid_7bit(source_muid));
    out.extend_from_slice(&encode_muid_7bit(MIDI_CI_BROADCAST_MUID));
    // Initiator Manufacturer (3 bytes), Family (2), Model (2), Version (4)
    out.extend_from_slice(&[0x00, 0x21, 0x09, 0x01, 0x00, 0x01, 0x00, 0, 4, 1, 0]);
    // CI Category Supported (0x08 = Property Exchange) + Receivable Max SysEx Size (4096) + Output Path ID
    out.extend_from_slice(&[0x08, 0x00, 0x20, 0x00, 0x00, 0x00, 0xF7]);
    out
}

pub fn build_midi_ci_get_device_info(source_muid: u32, dest_muid: u32, request_id: u8) -> Vec<u8> {
    let header = br#"{"resource":"DeviceInfo"}"#;
    let mut out = Vec::with_capacity(24 + header.len());
    out.extend_from_slice(&[0xF0, 0x7E, 0x7F, 0x0D, 0x34, 0x02]);
    out.extend_from_slice(&encode_muid_7bit(source_muid));
    out.extend_from_slice(&encode_muid_7bit(dest_muid));
    out.push(request_id & 0x7F);
    out.extend_from_slice(&encode_u14_le(header.len()));
    out.extend_from_slice(header);
    // number of chunks = 1, chunk # = 1, property data length = 0
    out.extend_from_slice(&[0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0xF7]);
    out
}

pub fn parse_midi_ci_event(bytes: &[u8]) -> Option<MidiCiEvent> {
    if !is_valid_sysex_envelope(bytes, 24) || bytes[1] != 0x7E || bytes[3] != 0x0D {
        return None;
    }
    let sub_id2 = bytes[4];
    let source_muid = decode_muid_7bit(&bytes[6..10])?;
    let _dest_muid = decode_muid_7bit(&bytes[10..14])?;

    match sub_id2 {
        // Discovery Reply
        0x71 => {
            if bytes.len() < 30 {
                return None;
            }
            let mfg_field = &bytes[14..17];
            let manufacturer_id =
                if mfg_field[0] != 0x00 && mfg_field[1] == 0x00 && mfg_field[2] == 0x00 {
                    vec![mfg_field[0]]
                } else {
                    mfg_field.to_vec()
                };
            let family = decode_u14_le(&bytes[17..19]);
            let member = decode_u14_le(&bytes[19..21]);
            let version_bytes = [bytes[21], bytes[22], bytes[23], bytes[24]];
            let ci_categories = bytes[25];
            Some(MidiCiEvent::DiscoveryReply {
                source_muid,
                identity: SysexIdentity {
                    manufacturer_id,
                    family,
                    member,
                    version_bytes,
                },
                supports_property_exchange: (ci_categories & 0x08) != 0,
            })
        }
        // Reply to Get Property Data
        0x35 => {
            if bytes.len() < 24 {
                return None;
            }
            let request_id = bytes[14];
            let header_len = decode_u14_le(&bytes[15..17]) as usize;
            let meta_offset = 17usize.checked_add(header_len)?;
            let data_offset = meta_offset.checked_add(6)?;
            if data_offset >= bytes.len() {
                return None;
            }
            if let Ok(hdr_json) =
                serde_json::from_slice::<serde_json::Value>(&bytes[17..meta_offset])
                && let Some(status) = hdr_json.get("status").and_then(|v| v.as_i64())
                && status != 200
            {
                return None;
            }
            let data_len = decode_u14_le(&bytes[meta_offset + 4..meta_offset + 6]) as usize;
            let data_end = data_offset.checked_add(data_len)?;
            if data_end > bytes.len() - 1 {
                return None;
            }
            let body: serde_json::Value =
                serde_json::from_slice(&bytes[data_offset..data_end]).ok()?;
            let str_field = |keys: &[&str]| -> Option<String> {
                for k in keys {
                    if let Some(s) = body.get(*k).and_then(|v| v.as_str()) {
                        let trimmed = s.trim();
                        if !trimmed.is_empty() {
                            return Some(trimmed.to_string());
                        }
                    }
                }
                None
            };
            let info = MidiCiDeviceInfo {
                manufacturer: str_field(&["manufacturer", "manufacturerName"]),
                family: str_field(&["family", "familyName"]),
                model: str_field(&["model", "modelName", "product"]),
                version: str_field(&["version", "softwareRevision"]),
            };
            if info.manufacturer.is_none() && info.model.is_none() && info.family.is_none() {
                return None;
            }
            Some(MidiCiEvent::DeviceInfoReply {
                source_muid,
                request_id,
                info,
            })
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_1byte_and_3byte_universal_identity_replies() {
        let korg_ks61 = [
            0xF0, 0x7E, 0x00, 0x06, 0x02, 0x42, 0x69, 0x02, 0x09, 0x00, 1, 5, 0, 0, 0xF7,
        ];
        let id = parse_identity_reply(&korg_ks61).expect("parse korg identity");
        assert_eq!(id.manufacturer_id, vec![0x42]);
        assert_eq!(id.manufacturer_hex(), "42");
        assert_eq!(id.family, 0x0169);
        assert_eq!(id.member, 0x0009);
        assert_eq!(id.version_string(), "1.5.0.0");

        let ext = [
            0xF0, 0x7E, 0x7F, 0x06, 0x02, 0x00, 0x21, 0x09, 0x01, 0x00, 0x02, 0x00, b'2', b'.',
            b'1', b'0', 0xF7,
        ];
        let id3 = parse_identity_reply(&ext).expect("parse 3-byte mfg identity");
        assert_eq!(id3.manufacturer_hex(), "002109");
        assert_eq!(id3.family, 1);
        assert_eq!(id3.member, 2);
        assert_eq!(id3.version_string(), "2.10");
    }

    #[test]
    fn builds_and_parses_midi_ci_discovery_and_device_info_property_exchange() {
        let src_muid = 0x0123_4567;
        let disc_req = build_midi_ci_discovery(src_muid);
        assert_eq!(disc_req.first(), Some(&0xF0));
        assert_eq!(disc_req.last(), Some(&0xF7));
        assert_eq!(&disc_req[1..5], &[0x7E, 0x7F, 0x0D, 0x70]);

        let dev_muid = 0x0005_6AAA;
        let reply = vec![
            0xF0, 0x7E, 0x7F, 0x0D, 0x71, 0x02, 0x2A, 0x55, 0x15, 0x00, 0x67, 0x0A, 0x0D, 0x09,
            0x42, 0x00, 0x00, 0x69, 0x02, 0x01, 0x00, 1, 4, 0, 0, 0x0C, 0x00, 0x02, 0x00, 0x00,
            0xF7,
        ];
        let ev = parse_midi_ci_event(&reply).expect("parse discovery reply");
        assert_eq!(
            ev,
            MidiCiEvent::DiscoveryReply {
                source_muid: dev_muid,
                identity: SysexIdentity {
                    manufacturer_id: vec![0x42],
                    family: 0x0169,
                    member: 0x0001,
                    version_bytes: [1, 4, 0, 0],
                },
                supports_property_exchange: true,
            }
        );

        let pe_req = build_midi_ci_get_device_info(src_muid, dev_muid, 7);
        assert_eq!(&pe_req[1..5], &[0x7E, 0x7F, 0x0D, 0x34]);

        let header = br#"{"status":200}"#;
        let body =
            br#"{"manufacturer":"Expressive E","family":"Osmose","model":"Osmose 49","version":"2.1.3"}"#;
        let mut pe_reply = vec![
            0xF0,
            0x7E,
            0x7F,
            0x0D,
            0x35,
            0x02,
            0x2A,
            0x55,
            0x15,
            0x00,
            0x67,
            0x0A,
            0x0D,
            0x09,
            7,
            (header.len() & 0x7F) as u8,
            ((header.len() >> 7) & 0x7F) as u8,
        ];
        pe_reply.extend_from_slice(header);
        pe_reply.extend_from_slice(&[1, 0, 1, 0]);
        pe_reply.push((body.len() & 0x7F) as u8);
        pe_reply.push(((body.len() >> 7) & 0x7F) as u8);
        pe_reply.extend_from_slice(body);
        pe_reply.push(0xF7);

        let pe_ev = parse_midi_ci_event(&pe_reply).expect("parse PE DeviceInfo reply");
        assert_eq!(
            pe_ev,
            MidiCiEvent::DeviceInfoReply {
                source_muid: dev_muid,
                request_id: 7,
                info: MidiCiDeviceInfo {
                    manufacturer: Some("Expressive E".into()),
                    family: Some("Osmose".into()),
                    model: Some("Osmose 49".into()),
                    version: Some("2.1.3".into()),
                },
            }
        );
    }
}
