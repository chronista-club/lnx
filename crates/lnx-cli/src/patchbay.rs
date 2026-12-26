//! 純粋パッチベイ・グラフ変換層（I/O なし）
//!
//! `lnx-protocol::wire::Snapshot` から決定論的な [`PatchbayGraph`] を構築し、
//! 主軸の **KDL**（情報のみ・KDL v2 準拠）および **Draw.io XML**（視覚配線図）、
//! 補助の **JSON** へ変換する。

use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;

use lnx_protocol::Phase;
use lnx_protocol::wire::{ClientEntry, GearView, Snapshot};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum GraphFormat {
    #[default]
    Kdl,
    Drawio,
    Json,
}

impl GraphFormat {
    pub fn parse(raw: &str) -> anyhow::Result<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "kdl" => Ok(Self::Kdl),
            "drawio" | "draw.io" | "xml" => Ok(Self::Drawio),
            "json" => Ok(Self::Json),
            other => anyhow::bail!("unsupported format {other:?} (expected: kdl, drawio, json)"),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PatchbayEdgeState {
    Active,
    Waiting,
    Releasing,
}

impl PatchbayEdgeState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Active => "active",
            Self::Waiting => "waiting",
            Self::Releasing => "releasing",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PatchbayGearNode {
    pub id: String,
    pub title: String,
    pub kind: String,
    pub present: bool,
    pub phase: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub owner: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub releasing_to: Option<String>,
    pub revision: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PatchbayAppNode {
    pub id: String,
    pub name: String,
    pub connected: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PatchbayEdge {
    pub from: String,
    pub to: String,
    pub state: PatchbayEdgeState,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PatchbayGraph {
    pub active_profile: String,
    pub profiles: Vec<String>,
    pub gears: Vec<PatchbayGearNode>,
    pub apps: Vec<PatchbayAppNode>,
    pub edges: Vec<PatchbayEdge>,
}

fn phase_str(phase: &Phase) -> &'static str {
    match phase {
        Phase::Off => "off",
        Phase::Waiting => "waiting",
        Phase::Active => "active",
        Phase::Releasing => "releasing",
        Phase::Error => "error",
    }
}

fn ordered_gears(snapshot: &Snapshot) -> Vec<&GearView> {
    let mut by_id: BTreeMap<&str, &GearView> = snapshot
        .gears
        .iter()
        .map(|g| (g.state.gear_id.as_str(), g))
        .collect();
    let mut out = Vec::with_capacity(by_id.len());
    for gid in &snapshot.rack.order {
        if let Some(g) = by_id.remove(gid.as_str()) {
            out.push(g);
        }
    }
    for (_, g) in by_id {
        out.push(g);
    }
    out
}

impl PatchbayGraph {
    /// `Snapshot` から決定論的な Gear ⇄ App パッチベイグラフを構築する。
    pub fn from_snapshot(snapshot: &Snapshot, connected_only: bool) -> Self {
        let active_profile = if snapshot.rack.active_profile.is_empty() {
            "default".to_string()
        } else {
            snapshot.rack.active_profile.clone()
        };
        let mut profiles = snapshot.rack.profiles.clone();
        if !profiles.iter().any(|p| p == "default") {
            profiles.insert(0, "default".to_string());
        }

        let mut gears = Vec::new();
        let mut edges = Vec::new();
        let mut referenced_apps = BTreeSet::new();

        for g in ordered_gears(snapshot) {
            if connected_only && !g.state.present {
                continue;
            }
            let owner = g.state.assignment.client_id.clone();
            let releasing_to = g.state.releasing_to.clone();
            if let Some(ref cid) = owner {
                referenced_apps.insert(cid.clone());
                let edge_state = match g.state.phase {
                    Phase::Active => PatchbayEdgeState::Active,
                    Phase::Releasing => PatchbayEdgeState::Releasing,
                    Phase::Waiting | Phase::Off | Phase::Error => PatchbayEdgeState::Waiting,
                };
                edges.push(PatchbayEdge {
                    from: g.state.gear_id.clone(),
                    to: cid.clone(),
                    state: edge_state,
                });
            }
            if let Some(ref target) = releasing_to {
                referenced_apps.insert(target.clone());
            }

            gears.push(PatchbayGearNode {
                id: g.state.gear_id.clone(),
                title: g.display_title(),
                kind: if g.kind.is_empty() {
                    "midi".to_string()
                } else {
                    g.kind.clone()
                },
                present: g.state.present,
                phase: phase_str(&g.state.phase).to_string(),
                owner,
                releasing_to,
                revision: g.state.assignment.revision,
            });
        }

        let mut clients_by_id: BTreeMap<String, ClientEntry> = snapshot
            .clients
            .iter()
            .map(|c| (c.client_id.clone(), c.clone()))
            .collect();
        for cid in &referenced_apps {
            clients_by_id
                .entry(cid.clone())
                .or_insert_with(|| ClientEntry {
                    client_id: cid.clone(),
                    display_name: cid.clone(),
                    connected: false,
                });
        }

        let mut apps: Vec<PatchbayAppNode> = clients_by_id
            .into_values()
            .filter(|c| !connected_only || c.connected || referenced_apps.contains(&c.client_id))
            .map(|c| PatchbayAppNode {
                id: c.client_id.clone(),
                name: if c.display_name.is_empty() {
                    c.client_id
                } else {
                    c.display_name
                },
                connected: c.connected,
            })
            .collect();
        // 接続中アプリを上、履歴アプリを下、同グループ内は id 昇順で安定整列
        apps.sort_by(|a, b| b.connected.cmp(&a.connected).then_with(|| a.id.cmp(&b.id)));

        Self {
            active_profile,
            profiles,
            gears,
            apps,
            edges,
        }
    }

    pub fn render(&self, format: GraphFormat) -> anyhow::Result<String> {
        match format {
            GraphFormat::Kdl => Ok(self.render_kdl()),
            GraphFormat::Drawio => Ok(self.render_drawio()),
            GraphFormat::Json => Ok(serde_json::to_string_pretty(self)?),
        }
    }

    /// 情報のみの正本表現（KDL v2 準拠）
    pub fn render_kdl(&self) -> String {
        let mut out = String::new();
        let _ = writeln!(
            out,
            "patchbay profile={} {{",
            kdl_quote(&self.active_profile)
        );

        if !self.profiles.is_empty() {
            let mut joined = String::new();
            for p in &self.profiles {
                joined.push(' ');
                joined.push_str(&kdl_quote(p));
            }
            let _ = writeln!(out, "    profiles{joined}");
        }

        let _ = writeln!(out, "    gears {{");
        for g in &self.gears {
            let _ = write!(
                out,
                "        gear {} title={} kind={} present={} phase={} rev={}",
                kdl_quote(&g.id),
                kdl_quote(&g.title),
                kdl_quote(&g.kind),
                kdl_bool(g.present),
                kdl_quote(&g.phase),
                g.revision,
            );
            if let Some(ref owner) = g.owner {
                let _ = write!(out, " owner={}", kdl_quote(owner));
            }
            if let Some(ref rel) = g.releasing_to {
                let _ = write!(out, " releasing_to={}", kdl_quote(rel));
            }
            out.push('\n');
        }
        let _ = writeln!(out, "    }}");

        let _ = writeln!(out, "    apps {{");
        for a in &self.apps {
            let _ = writeln!(
                out,
                "        app {} name={} connected={}",
                kdl_quote(&a.id),
                kdl_quote(&a.name),
                kdl_bool(a.connected),
            );
        }
        let _ = writeln!(out, "    }}");

        let _ = writeln!(out, "    edges {{");
        for e in &self.edges {
            let _ = writeln!(
                out,
                "        edge from={} to={} state={}",
                kdl_quote(&e.from),
                kdl_quote(&e.to),
                kdl_quote(e.state.as_str()),
            );
        }
        let _ = writeln!(out, "    }}");
        let _ = writeln!(out, "}}");
        out
    }

    /// 図として即座に開ける Draw.io (`mxfile`) XML を生成する。
    /// 左列: Gears / 右列: Apps / 中央: 状態色分けされた直交エッジ
    pub fn render_drawio(&self) -> String {
        const LEFT_X: i32 = 40;
        const RIGHT_X: i32 = 540;
        const START_Y: i32 = 88;
        const GEAR_W: i32 = 260;
        const APP_W: i32 = 230;
        const NODE_H: i32 = 54;
        const ROW_GAP: i32 = 16;

        let max_rows = self.gears.len().max(self.apps.len()).max(1) as i32;
        let canvas_h = (START_Y + max_rows * (NODE_H + ROW_GAP) + 60).max(420);
        let canvas_w = RIGHT_X + APP_W + 60;

        let mut out = String::new();
        let _ = writeln!(
            out,
            r#"<mxfile host="lnx-cli" modified="2026-12-26T00:00:00Z" agent="lnx" version="24.0.0">"#
        );
        let _ = writeln!(
            out,
            r#"  <diagram id="lnx-patchbay" name="{}">"#,
            xml_escape(&format!("LNX Patchbay ({})", self.active_profile))
        );
        let _ = writeln!(
            out,
            r##"    <mxGraphModel dx="1200" dy="800" grid="1" gridSize="10" guides="1" tooltips="1" connect="1" arrows="1" fold="1" page="1" pageScale="1" pageWidth="{canvas_w}" pageHeight="{canvas_h}" background="#0F172A">"##
        );
        let _ = writeln!(out, "      <root>");
        let _ = writeln!(out, r#"        <mxCell id="0"/>"#);
        let _ = writeln!(out, r#"        <mxCell id="1" parent="0"/>"#);

        // Header banner & column labels
        let header_title = format!(
            "LNX Patchbay · Profile: {}  (Gears: {}, Apps: {}, Links: {})",
            self.active_profile,
            self.gears.len(),
            self.apps.len(),
            self.edges.len()
        );
        let _ = writeln!(
            out,
            r#"        <mxCell id="title" value="{}" style="text;html=0;strokeColor=none;fillColor=none;align=left;verticalAlign=middle;fontFamily=Helvetica;fontSize=15;fontStyle=1;fontColor=#F8FAFC;" vertex="1" parent="1">"#,
            xml_escape(&header_title)
        );
        let _ = writeln!(
            out,
            r#"          <mxGeometry x="{LEFT_X}" y="16" width="720" height="28" as="geometry"/>"#
        );
        let _ = writeln!(out, "        </mxCell>");

        let _ = writeln!(
            out,
            r#"        <mxCell id="col_gears" value="GEARS (Physical / Virtual)" style="text;html=0;strokeColor=none;fillColor=none;align=left;verticalAlign=middle;fontFamily=Helvetica;fontSize=11;fontStyle=1;fontColor=#94A3B8;" vertex="1" parent="1">"#
        );
        let _ = writeln!(
            out,
            r#"          <mxGeometry x="{LEFT_X}" y="54" width="{GEAR_W}" height="24" as="geometry"/>"#
        );
        let _ = writeln!(out, "        </mxCell>");

        let _ = writeln!(
            out,
            r#"        <mxCell id="col_apps" value="APPS (Clients)" style="text;html=0;strokeColor=none;fillColor=none;align=left;verticalAlign=middle;fontFamily=Helvetica;fontSize=11;fontStyle=1;fontColor=#94A3B8;" vertex="1" parent="1">"#
        );
        let _ = writeln!(
            out,
            r#"          <mxGeometry x="{RIGHT_X}" y="54" width="{APP_W}" height="24" as="geometry"/>"#
        );
        let _ = writeln!(out, "        </mxCell>");

        // Left column: Gear nodes
        let mut gear_cell_ids: BTreeMap<&str, String> = BTreeMap::new();
        for (idx, g) in self.gears.iter().enumerate() {
            let cell_id = format!("gear_{idx}");
            gear_cell_ids.insert(g.id.as_str(), cell_id.clone());
            let y = START_Y + (idx as i32) * (NODE_H + ROW_GAP);
            let status_tag = if g.present {
                g.phase.as_str()
            } else {
                "offline"
            };
            let label = format!("{}\n{} · {} · {}", g.title, g.id, g.kind, status_tag);
            let (fill, stroke, dashed, font_color) = if !g.present {
                ("#111827", "#475569", "1", "#94A3B8")
            } else if g.phase == "active" {
                ("#1E293B", "#22C55E", "0", "#F8FAFC")
            } else if g.phase == "waiting" {
                ("#1E293B", "#F59E0B", "0", "#F8FAFC")
            } else if g.phase == "releasing" {
                ("#1E293B", "#F97316", "0", "#F8FAFC")
            } else {
                ("#1E293B", "#64748B", "0", "#E2E8F0")
            };
            let style = format!(
                "rounded=1;whiteSpace=wrap;html=0;arcSize=16;fillColor={fill};strokeColor={stroke};strokeWidth=2;dashed={dashed};fontFamily=Helvetica;fontSize=11;fontColor={font_color};align=left;spacingLeft=10;"
            );
            let _ = writeln!(
                out,
                r#"        <mxCell id="{cell_id}" value="{}" style="{style}" vertex="1" parent="1">"#,
                xml_escape(&label)
            );
            let _ = writeln!(
                out,
                r#"          <mxGeometry x="{LEFT_X}" y="{y}" width="{GEAR_W}" height="{NODE_H}" as="geometry"/>"#
            );
            let _ = writeln!(out, "        </mxCell>");
        }

        // Right column: App nodes
        let mut app_cell_ids: BTreeMap<&str, String> = BTreeMap::new();
        for (idx, a) in self.apps.iter().enumerate() {
            let cell_id = format!("app_{idx}");
            app_cell_ids.insert(a.id.as_str(), cell_id.clone());
            let y = START_Y + (idx as i32) * (NODE_H + ROW_GAP);
            let conn_tag = if a.connected { "connected" } else { "offline" };
            let label = format!("{}\n{} · {}", a.name, a.id, conn_tag);
            let (fill, stroke, dashed, font_color) = if a.connected {
                ("#052E16", "#22C55E", "0", "#F0FDF4")
            } else {
                ("#111827", "#475569", "1", "#94A3B8")
            };
            let style = format!(
                "rounded=1;whiteSpace=wrap;html=0;arcSize=16;fillColor={fill};strokeColor={stroke};strokeWidth=2;dashed={dashed};fontFamily=Helvetica;fontSize=11;fontColor={font_color};align=left;spacingLeft=10;"
            );
            let _ = writeln!(
                out,
                r#"        <mxCell id="{cell_id}" value="{}" style="{style}" vertex="1" parent="1">"#,
                xml_escape(&label)
            );
            let _ = writeln!(
                out,
                r#"          <mxGeometry x="{RIGHT_X}" y="{y}" width="{APP_W}" height="{NODE_H}" as="geometry"/>"#
            );
            let _ = writeln!(out, "        </mxCell>");
        }

        // Orthogonal edges
        for (idx, e) in self.edges.iter().enumerate() {
            let (Some(src), Some(dst)) = (
                gear_cell_ids.get(e.from.as_str()),
                app_cell_ids.get(e.to.as_str()),
            ) else {
                continue;
            };
            let (stroke, width, dash_style, label) = match e.state {
                PatchbayEdgeState::Active => ("#22C55E", 2, "", "active"),
                PatchbayEdgeState::Waiting => {
                    ("#F59E0B", 2, "dashed=1;dashPattern=6 4;", "waiting")
                }
                PatchbayEdgeState::Releasing => {
                    ("#F97316", 2, "dashed=1;dashPattern=2 3;", "releasing")
                }
            };
            let style = format!(
                "edgeStyle=orthogonalEdgeStyle;rounded=1;orthogonalLoop=1;jettySize=auto;html=0;exitX=1;exitY=0.5;exitDx=0;exitDy=0;entryX=0;entryY=0.5;entryDx=0;entryDy=0;strokeColor={stroke};strokeWidth={width};{dash_style}fontFamily=Helvetica;fontSize=10;fontColor={stroke};labelBackgroundColor=#0F172A;"
            );
            let _ = writeln!(
                out,
                r#"        <mxCell id="edge_{idx}" value="{label}" style="{style}" edge="1" parent="1" source="{src}" target="{dst}">"#
            );
            let _ = writeln!(out, r#"          <mxGeometry relative="1" as="geometry"/>"#);
            let _ = writeln!(out, "        </mxCell>");
        }

        let _ = writeln!(out, "      </root>");
        let _ = writeln!(out, "    </mxGraphModel>");
        let _ = writeln!(out, "  </diagram>");
        let _ = writeln!(out, "</mxfile>");
        out
    }
}

fn kdl_bool(value: bool) -> &'static str {
    if value { "#true" } else { "#false" }
}

fn kdl_quote(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len() + 2);
    out.push('"');
    for ch in raw.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if is_kdl_disallowed_literal(c) => {
                let _ = write!(out, "\\u{{{:x}}}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// KDL v2 仕様で文字列リテラルへの生出力が禁止または改行扱いされる文字
fn is_kdl_disallowed_literal(c: char) -> bool {
    let code = c as u32;
    c.is_control()
        || matches!(
            code,
            0x0085 // NEL
            | 0x200E // LRM
            | 0x200F // RLM
            | 0x2028 // Line Separator
            | 0x2029 // Paragraph Separator
            | 0x202A..=0x202E // Bidi embedding/override
            | 0x2066..=0x2069 // Bidi isolate
            | 0xFEFF // BOM
        )
}

/// XML 1.0 第5版 2.2 Characters で許容される文字判定
fn is_xml10_char(c: char) -> bool {
    let code = c as u32;
    matches!(
        code,
        0x09 | 0x0A | 0x0D | 0x20..=0xD7FF | 0xE000..=0xFFFD | 0x10000..=0x10FFFF
    )
}

fn xml_escape(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for ch in raw.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            '\n' => out.push_str("&#10;"),
            '\r' => out.push_str("&#13;"),
            '\t' => out.push_str("&#9;"),
            c if !is_xml10_char(c) || c.is_control() => {}
            c => out.push(c),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use lnx_protocol::wire::{NativePorts, RackView};
    use lnx_protocol::{Assignment, GearState, Lease};

    fn sample_snapshot() -> Snapshot {
        Snapshot {
            protocol_version: 1,
            server_epoch: "epoch-test".into(),
            sequence: 7,
            session_id: "sess-cli".into(),
            service: Default::default(),
            gears: vec![
                GearView {
                    state: GearState {
                        gear_id: "fgdp".into(),
                        profile_id: "fgdp".into(),
                        name: "Yamaha FGDP-50".into(),
                        present: true,
                        assignment: Assignment {
                            client_id: Some("ladyland".into()),
                            revision: 3,
                            expected: true,
                        },
                        phase: Phase::Active,
                        lease: Some(Lease {
                            session_id: "sess-lady".into(),
                            token: "tok-1".into(),
                        }),
                        releasing_to: None,
                    },
                    controls: vec![],
                    native_ports: NativePorts::default(),
                    error: None,
                    configuring: false,
                    current_setup: None,
                    setup_owners: Default::default(),
                    config_error: None,
                    maker: "Yamaha".into(),
                    model: "FGDP-50".into(),
                    kind: "pad_controller".into(),
                    capabilities: vec![],
                    usb_id: None,
                    serial: None,
                    firmware: None,
                    asset_id: None,
                    midi_ci_pe: false,
                    last_midi_summary: None,
                },
                GearView {
                    state: GearState {
                        gear_id: "lpd8".into(),
                        profile_id: "lpd8".into(),
                        name: "AKAI LPD8 & <mk2>".into(),
                        present: false,
                        assignment: Assignment {
                            client_id: Some("mf-studio".into()),
                            revision: 1,
                            expected: true,
                        },
                        phase: Phase::Waiting,
                        lease: None,
                        releasing_to: None,
                    },
                    controls: vec![],
                    native_ports: NativePorts::default(),
                    error: None,
                    configuring: false,
                    current_setup: None,
                    setup_owners: Default::default(),
                    config_error: None,
                    maker: "AKAI".into(),
                    model: "LPD8 & <mk2>".into(),
                    kind: "pad_controller".into(),
                    capabilities: vec![],
                    usb_id: None,
                    serial: None,
                    firmware: None,
                    asset_id: None,
                    midi_ci_pe: false,
                    last_midi_summary: None,
                },
            ],
            clients: vec![
                ClientEntry {
                    client_id: "ladyland".into(),
                    display_name: "Ladyland".into(),
                    connected: true,
                },
                ClientEntry {
                    client_id: "vp".into(),
                    display_name: "Vantage Point".into(),
                    connected: true,
                },
            ],
            rack: RackView {
                active_profile: "Studio".into(),
                profiles: vec!["default".into(), "Studio".into()],
                order: vec!["fgdp".into(), "lpd8".into()],
            },
        }
    }

    #[test]
    fn kdl_output_parses_cleanly_with_club_kdl_and_captures_all_nodes_and_edges() {
        let graph = PatchbayGraph::from_snapshot(&sample_snapshot(), false);
        assert_eq!(graph.gears.len(), 2);
        // `mf-studio` is synthesized from lpd8 assignment even though absent from clients[]
        assert_eq!(graph.apps.len(), 3);
        assert_eq!(graph.edges.len(), 2);
        assert_eq!(graph.edges[0].state, PatchbayEdgeState::Active);
        assert_eq!(graph.edges[1].state, PatchbayEdgeState::Waiting);

        let kdl_text = graph.render_kdl();
        let doc = club_kdl::Document::parse(&kdl_text)
            .unwrap_or_else(|e| panic!("invalid KDL output:\n{kdl_text}\nerr: {e}"));
        let root = doc
            .nodes()
            .iter()
            .find(|n| n.name() == "patchbay")
            .expect("patchbay root node");
        assert_eq!(
            root.prop("profile").and_then(|v| v.as_string()),
            Some("Studio")
        );
    }

    #[test]
    fn drawio_output_escapes_xml_and_emits_orthogonal_edges() {
        let graph = PatchbayGraph::from_snapshot(&sample_snapshot(), false);
        let xml = graph.render_drawio();
        assert!(xml.contains("<mxfile"));
        assert!(xml.contains("</mxfile>"));
        assert!(xml.contains("AKAI LPD8 &amp; &lt;mk2&gt;"));
        assert!(xml.contains(r#"source="gear_0" target="app_0""#));
        assert!(xml.contains("edgeStyle=orthogonalEdgeStyle"));
    }

    #[test]
    fn connected_only_filters_unplugged_gears_and_unreferenced_offline_apps() {
        let graph = PatchbayGraph::from_snapshot(&sample_snapshot(), true);
        assert_eq!(graph.gears.len(), 1);
        assert_eq!(graph.gears[0].id, "fgdp");
        assert_eq!(graph.edges.len(), 1);
        assert!(graph.apps.iter().all(|a| a.connected));
    }

    #[test]
    fn kdl_and_drawio_sanitize_unicode_newlines_bidi_and_xml_disallowed_chars() {
        let mut snap = sample_snapshot();
        snap.gears[0].state.name =
            "Pad\u{2028}Line\u{2029}Bidi\u{200E}\u{FEFF}BadXml\u{FFFE}\u{FFFF}\u{000B}End".into();
        snap.clients[0].display_name = "App\u{2028}\u{200F}\u{FFFF}Name".into();

        let graph = PatchbayGraph::from_snapshot(&snap, false);

        // KDL v2 must parse cleanly with club_kdl without raw forbidden characters
        let kdl_text = graph.render_kdl();
        assert!(!kdl_text.contains('\u{2028}'));
        assert!(!kdl_text.contains('\u{2029}'));
        assert!(!kdl_text.contains('\u{200E}'));
        assert!(!kdl_text.contains('\u{FEFF}'));
        let doc = club_kdl::Document::parse(&kdl_text)
            .unwrap_or_else(|e| panic!("KDL failed with special Unicode:\n{kdl_text}\nerr: {e}"));
        assert!(doc.nodes().iter().any(|n| n.name() == "patchbay"));

        // Draw.io XML must contain only XML 1.0 legal characters
        let xml = graph.render_drawio();
        assert!(
            xml.chars().all(is_xml10_char),
            "Draw.io XML contained XML 1.0 disallowed characters"
        );
        assert!(!xml.contains('\u{FFFE}'));
        assert!(!xml.contains('\u{FFFF}'));
        assert!(!xml.contains('\u{000B}'));
    }
}
