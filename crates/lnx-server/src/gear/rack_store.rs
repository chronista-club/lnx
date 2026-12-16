//! `rack.kdl` — 統一 Rack の並び順とプロファイル別アプリ割り当ての永続化（KDL v2）。
//! Action: mem_1Ci5zR44QVXb8J6hKFCdhD (docs/spec/05-plug-identify-and-rack.md, docs/design/07-plug-identify-and-rack.md)

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use club_kdl::Document;

use crate::gear::settings::atomic_write;

pub const DEFAULT_RACK_PROFILE: &str = "default";
pub const RACK_FILE: &str = "rack.kdl";

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RackProfileData {
    pub order: Vec<String>,
    pub assignments: BTreeMap<String, Option<String>>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RackDocument {
    pub active_profile: String,
    pub profiles: BTreeMap<String, RackProfileData>,
}

impl Default for RackDocument {
    fn default() -> Self {
        let mut profiles = BTreeMap::new();
        profiles.insert(DEFAULT_RACK_PROFILE.to_string(), RackProfileData::default());
        Self {
            active_profile: DEFAULT_RACK_PROFILE.to_string(),
            profiles,
        }
    }
}

impl RackDocument {
    pub fn profile_names(&self) -> Vec<String> {
        let mut names: Vec<String> = self.profiles.keys().cloned().collect();
        names.sort_by(|a, b| {
            (a != DEFAULT_RACK_PROFILE)
                .cmp(&(b != DEFAULT_RACK_PROFILE))
                .then_with(|| a.cmp(b))
        });
        names
    }

    pub fn active_order(&self) -> Vec<String> {
        self.profiles
            .get(&self.active_profile)
            .map(|p| p.order.clone())
            .unwrap_or_default()
    }

    pub fn ensure_gear_in_active(&mut self, gear_id: &str, client_id: Option<&str>) -> bool {
        let slot = self
            .profiles
            .entry(self.active_profile.clone())
            .or_default();
        let mut changed = false;
        if !slot.order.iter().any(|id| id == gear_id) {
            slot.order.push(gear_id.to_string());
            changed = true;
        }
        let target = client_id.map(str::to_string);
        if slot.assignments.get(gear_id) != Some(&target) {
            slot.assignments.insert(gear_id.to_string(), target);
            changed = true;
        }
        changed
    }

    pub fn sync_active_assignment(&mut self, gear_id: &str, client_id: Option<&str>) {
        let _ = self.ensure_gear_in_active(gear_id, client_id);
    }

    pub fn reorder_active(&mut self, gear_ids: &[String]) {
        let slot = self
            .profiles
            .entry(self.active_profile.clone())
            .or_default();
        let mut next_order = Vec::new();
        for id in gear_ids {
            let trimmed = id.trim();
            if !trimmed.is_empty() && !next_order.iter().any(|x| x == trimmed) {
                next_order.push(trimmed.to_string());
            }
        }
        for existing in &slot.order {
            if !next_order.iter().any(|x| x == existing) {
                next_order.push(existing.clone());
            }
        }
        slot.order = next_order;
    }

    pub fn remove_gear_everywhere(&mut self, gear_id: &str) {
        for prof in self.profiles.values_mut() {
            prof.order.retain(|id| id != gear_id);
            prof.assignments.remove(gear_id);
        }
    }

    pub fn clear_client_everywhere(&mut self, client_id: &str) {
        for prof in self.profiles.values_mut() {
            for assign in prof.assignments.values_mut() {
                if assign.as_deref() == Some(client_id) {
                    *assign = None;
                }
            }
        }
    }

    pub fn save_profile(
        &mut self,
        name: &str,
        order: &[String],
        assignments: &BTreeMap<String, Option<String>>,
    ) -> anyhow::Result<()> {
        let clean = validate_profile_name(name)?;
        let mut dedup_order = Vec::new();
        for id in order {
            if !id.is_empty() && !dedup_order.contains(id) {
                dedup_order.push(id.clone());
            }
        }
        self.profiles.insert(
            clean.clone(),
            RackProfileData {
                order: dedup_order,
                assignments: assignments.clone(),
            },
        );
        self.active_profile = clean;
        Ok(())
    }

    pub fn select_profile(&mut self, name: &str) -> anyhow::Result<RackProfileData> {
        let clean = name.trim();
        let data = self
            .profiles
            .get(clean)
            .cloned()
            .ok_or_else(|| anyhow::anyhow!("unknown rack profile: {clean}"))?;
        self.active_profile = clean.to_string();
        Ok(data)
    }

    pub fn delete_profile(&mut self, name: &str) -> anyhow::Result<()> {
        let clean = name.trim();
        anyhow::ensure!(
            clean != DEFAULT_RACK_PROFILE,
            "cannot delete default rack profile"
        );
        anyhow::ensure!(
            self.profiles.remove(clean).is_some(),
            "unknown rack profile: {clean}"
        );
        if self.active_profile == clean {
            self.active_profile = DEFAULT_RACK_PROFILE.to_string();
        }
        Ok(())
    }

    pub fn to_kdl(&self) -> String {
        let mut out =
            String::from("// lnx Rack — スロット並び順とプロファイル別アプリ割り当て（KDL v2）\n");
        out.push_str(&format!(
            "active-profile {}\n",
            kdl_quote(&self.active_profile)
        ));
        for name in self.profile_names() {
            let Some(prof) = self.profiles.get(&name) else {
                continue;
            };
            out.push_str(&format!("\nprofile {} {{\n", kdl_quote(&name)));
            let mut written = std::collections::BTreeSet::new();
            for gid in &prof.order {
                written.insert(gid.as_str());
                match prof.assignments.get(gid).and_then(|a| a.as_deref()) {
                    Some(app) if !app.is_empty() => {
                        out.push_str(&format!(
                            "    unit {} assign={}\n",
                            kdl_quote(gid),
                            kdl_quote(app)
                        ));
                    }
                    _ => {
                        out.push_str(&format!("    unit {}\n", kdl_quote(gid)));
                    }
                }
            }
            for (gid, app) in &prof.assignments {
                if written.contains(gid.as_str()) {
                    continue;
                }
                match app.as_deref() {
                    Some(a) if !a.is_empty() => {
                        out.push_str(&format!(
                            "    unit {} assign={}\n",
                            kdl_quote(gid),
                            kdl_quote(a)
                        ));
                    }
                    _ => {
                        out.push_str(&format!("    unit {}\n", kdl_quote(gid)));
                    }
                }
            }
            out.push_str("}\n");
        }
        out
    }

    pub fn from_kdl(text: &str) -> anyhow::Result<Self> {
        let doc =
            Document::parse(text).map_err(|e| anyhow::anyhow!("rack.kdl parse error: {e}"))?;
        let mut active_profile = DEFAULT_RACK_PROFILE.to_string();
        let mut profiles: BTreeMap<String, RackProfileData> = BTreeMap::new();

        for node in doc.nodes() {
            match node.name() {
                "active-profile" => {
                    if let Some(name) = node.args().next().and_then(|v| v.as_string())
                        && !name.trim().is_empty()
                    {
                        active_profile = name.trim().to_string();
                    }
                }
                "profile" => {
                    let Some(name) = node
                        .args()
                        .next()
                        .and_then(|v| v.as_string())
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                    else {
                        continue;
                    };
                    let mut order = Vec::new();
                    let mut assignments = BTreeMap::new();
                    for child in node.children() {
                        if child.name() == "unit"
                            && let Some(gid) = child
                                .args()
                                .next()
                                .and_then(|v| v.as_string())
                                .map(str::trim)
                                .filter(|s| !s.is_empty())
                        {
                            if !order.iter().any(|x| x == gid) {
                                order.push(gid.to_string());
                            }
                            let assign = child
                                .entries()
                                .iter()
                                .find(|e| e.name() == Some("assign"))
                                .and_then(|e| e.value().as_string())
                                .map(str::trim)
                                .filter(|s| !s.is_empty())
                                .map(str::to_string);
                            assignments.insert(gid.to_string(), assign);
                        }
                    }
                    profiles.insert(name.to_string(), RackProfileData { order, assignments });
                }
                _ => {}
            }
        }
        profiles
            .entry(DEFAULT_RACK_PROFILE.to_string())
            .or_default();
        if !profiles.contains_key(&active_profile) {
            active_profile = DEFAULT_RACK_PROFILE.to_string();
        }
        Ok(Self {
            active_profile,
            profiles,
        })
    }
}

fn validate_profile_name(name: &str) -> anyhow::Result<String> {
    let trimmed = name.trim();
    anyhow::ensure!(
        !trimmed.is_empty() && trimmed.len() <= 48 && !trimmed.chars().any(char::is_control),
        "invalid rack profile name"
    );
    Ok(trimmed.to_string())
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

pub struct RackStore {
    pub directory: PathBuf,
}

impl RackStore {
    pub fn new(directory: &Path) -> Self {
        Self {
            directory: directory.to_path_buf(),
        }
    }

    pub fn exists(&self) -> bool {
        self.directory.join(RACK_FILE).exists()
    }

    pub fn load(&self) -> anyhow::Result<RackDocument> {
        let path = self.directory.join(RACK_FILE);
        match std::fs::read_to_string(path) {
            Ok(text) => RackDocument::from_kdl(&text),
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(RackDocument::default()),
            Err(err) => Err(err.into()),
        }
    }

    /// 起動時用: `rack.kdl` が構文破損していた場合、黙って上書き消失させず `.corrupt-<epoch>` へ退避してから既定値で復旧する。
    pub fn load_or_recover(&self) -> RackDocument {
        let path = self.directory.join(RACK_FILE);
        let text = match std::fs::read_to_string(&path) {
            Ok(t) => t,
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
                return RackDocument::default();
            }
            Err(err) => {
                tracing::warn!("could not read rack.kdl ({}): {err}", path.display());
                return RackDocument::default();
            }
        };
        match RackDocument::from_kdl(&text) {
            Ok(doc) => doc,
            Err(err) => {
                let ts = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| d.as_secs())
                    .unwrap_or(0);
                let backup = self.directory.join(format!("{RACK_FILE}.corrupt-{ts}"));
                match std::fs::rename(&path, &backup) {
                    Ok(()) => {
                        tracing::warn!("corrupt rack.kdl backed up to {}: {err}", backup.display())
                    }
                    Err(ren_err) => {
                        tracing::warn!("corrupt rack.kdl could not be backed up ({ren_err}): {err}")
                    }
                }
                RackDocument::default()
            }
        }
    }

    pub fn save(&self, doc: &RackDocument) -> anyhow::Result<()> {
        atomic_write(&self.directory, RACK_FILE, doc.to_kdl().as_bytes())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rack_kdl_roundtrips_profiles_order_and_assignments() {
        let mut doc = RackDocument::default();
        doc.ensure_gear_in_active("fgdp", Some("ladyland"));
        doc.ensure_gear_in_active("roto", Some("creo-inspector"));
        doc.ensure_gear_in_active("l6max", None);
        doc.reorder_active(&["l6max".into(), "fgdp".into(), "roto".into()]);

        let mut live_assign = BTreeMap::new();
        live_assign.insert("fgdp".into(), Some("ladyland".into()));
        live_assign.insert("l6max".into(), None);
        doc.save_profile("Live", &["fgdp".into(), "l6max".into()], &live_assign)
            .unwrap();

        let kdl = doc.to_kdl();
        let parsed = RackDocument::from_kdl(&kdl).unwrap();
        assert_eq!(parsed, doc);
        assert_eq!(parsed.active_profile, "Live");
        assert_eq!(parsed.profile_names(), vec!["default", "Live"]);

        let back_default = parsed.clone().select_profile("default").unwrap();
        assert_eq!(back_default.order, vec!["l6max", "fgdp", "roto"]);
    }

    #[test]
    fn corrupt_rack_kdl_is_backed_up_before_recovering_default() {
        let dir = tempfile::tempdir().unwrap();
        let store = RackStore::new(dir.path());
        let broken = "profile \"Studio\" {\n  unit \"unclosed\n";
        std::fs::write(dir.path().join(RACK_FILE), broken).unwrap();

        let recovered = store.load_or_recover();
        assert_eq!(recovered.active_profile, "default");
        assert!(!dir.path().join(RACK_FILE).exists());

        let backups: Vec<_> = std::fs::read_dir(dir.path())
            .unwrap()
            .filter_map(Result::ok)
            .filter(|e| {
                e.file_name()
                    .to_string_lossy()
                    .starts_with("rack.kdl.corrupt-")
            })
            .collect();
        assert_eq!(backups.len(), 1);
        assert_eq!(std::fs::read_to_string(backups[0].path()).unwrap(), broken);
    }
}
