//! `lnx-server` との接続とパッチベイ操作（CLI / MCP 共通層）

use std::fmt;
use std::path::PathBuf;

use anyhow::Context;
use lnx_client::Client;
use lnx_protocol::PROTOCOL_VERSION;
use lnx_protocol::wire::{AssignGear, Endpoint, Hello, Snapshot};

use crate::patchbay::{GraphFormat, PatchbayGraph};

/// CLI / MCP 共通の操作エラー（入力起因 vs 通信・サーバ内部障害を明確に分離）
#[derive(Debug)]
pub enum OpError {
    InvalidInput(String),
    Internal(anyhow::Error),
}

impl OpError {
    pub fn invalid(msg: impl Into<String>) -> Self {
        Self::InvalidInput(msg.into())
    }
}

impl fmt::Display for OpError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidInput(msg) => f.write_str(msg),
            Self::Internal(err) => write!(f, "{err:#}"),
        }
    }
}

impl std::error::Error for OpError {}

impl From<anyhow::Error> for OpError {
    fn from(err: anyhow::Error) -> Self {
        Self::Internal(err)
    }
}

pub type OpResult<T> = Result<T, OpError>;

#[derive(Clone, Debug, Default)]
pub struct ClientOptions {
    pub endpoint_path: Option<PathBuf>,
    pub caller_prefix: String,
}

impl ClientOptions {
    pub fn cli(endpoint_path: Option<PathBuf>) -> Self {
        Self {
            endpoint_path,
            caller_prefix: "lnx-cli".into(),
        }
    }

    pub fn mcp(endpoint_path: Option<PathBuf>) -> Self {
        Self {
            endpoint_path,
            caller_prefix: "lnx-mcp".into(),
        }
    }

    fn load_endpoint(&self) -> anyhow::Result<Endpoint> {
        match &self.endpoint_path {
            Some(path) => Client::load_endpoint(path)
                .with_context(|| format!("failed to load endpoint.json at {}", path.display())),
            None => Client::load_default_endpoint().context(
                "failed to locate lnx-server endpoint.json (is Lnx Create / lnx-server running?)",
            ),
        }
    }

    async fn connect(&self) -> anyhow::Result<(Client, Snapshot)> {
        let endpoint = self.load_endpoint()?;
        let unique_id = format!("{}:{}", self.caller_prefix, uuid::Uuid::new_v4().simple());
        let hello = Hello {
            protocol_version: PROTOCOL_VERSION,
            client_id: unique_id,
            display_name: "LNX CLI".into(),
            auth_token: endpoint.auth_token.clone(),
            native_midi: false,
            initial_enabled_profiles: Vec::new(),
        };
        Client::connect(&endpoint, hello).await
    }
}

pub async fn fetch_graph(
    opts: &ClientOptions,
    format: GraphFormat,
    connected_only: bool,
) -> OpResult<String> {
    let (client, snapshot) = opts.connect().await?;
    let _ = client.close().await;
    Ok(PatchbayGraph::from_snapshot(&snapshot, connected_only).render(format)?)
}

pub async fn connect_gear(
    opts: &ClientOptions,
    gear_id: &str,
    client_id: &str,
    takeover: bool,
    format: GraphFormat,
) -> OpResult<String> {
    let gear_id = gear_id.trim();
    let client_id = client_id.trim();
    if gear_id.is_empty() {
        return Err(OpError::invalid("gear_id cannot be empty"));
    }
    if client_id.is_empty() {
        return Err(OpError::invalid("client_id cannot be empty"));
    }
    if client_id.len() > 128 || client_id.chars().any(char::is_control) {
        return Err(OpError::invalid(
            "client_id must be <= 128 bytes and contain no control characters",
        ));
    }

    let (client, snapshot) = opts.connect().await?;
    let result: OpResult<String> = async {
        let gear = snapshot
            .gears
            .iter()
            .find(|g| g.state.gear_id == gear_id)
            .ok_or_else(|| OpError::invalid(format!("unknown gear_id {gear_id:?}")))?;

        if let Some(ref current_owner) = gear.state.assignment.client_id
            && current_owner != client_id
            && !takeover
        {
            return Err(OpError::invalid(format!(
                "gear {gear_id:?} is currently assigned to {current_owner:?}; re-run with --takeover (or takeover=true) to hand off to {client_id:?}"
            )));
        }

        let updated = client
            .assign_gear(&AssignGear {
                gear_id: gear_id.to_string(),
                client_id: Some(client_id.to_string()),
                expected_revision: gear.state.assignment.revision,
                takeover,
            })
            .await?;
        Ok(PatchbayGraph::from_snapshot(&updated, false).render(format)?)
    }
    .await;
    let _ = client.close().await;
    result
}

pub async fn disconnect_gear(
    opts: &ClientOptions,
    gear_id: &str,
    format: GraphFormat,
) -> OpResult<String> {
    let gear_id = gear_id.trim();
    if gear_id.is_empty() {
        return Err(OpError::invalid("gear_id cannot be empty"));
    }

    let (client, snapshot) = opts.connect().await?;
    let result: OpResult<String> = async {
        let gear = snapshot
            .gears
            .iter()
            .find(|g| g.state.gear_id == gear_id)
            .ok_or_else(|| OpError::invalid(format!("unknown gear_id {gear_id:?}")))?;

        let updated = client
            .assign_gear(&AssignGear {
                gear_id: gear_id.to_string(),
                client_id: None,
                expected_revision: gear.state.assignment.revision,
                takeover: true,
            })
            .await?;
        Ok(PatchbayGraph::from_snapshot(&updated, false).render(format)?)
    }
    .await;
    let _ = client.close().await;
    result
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ProfileAction {
    List,
    Use,
    Save,
    Delete,
}

impl ProfileAction {
    pub fn parse(raw: &str) -> OpResult<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "list" => Ok(Self::List),
            "use" | "select" => Ok(Self::Use),
            "save" => Ok(Self::Save),
            "delete" | "rm" => Ok(Self::Delete),
            other => Err(OpError::invalid(format!(
                "unsupported profile action {other:?} (expected: list, use, save, delete)"
            ))),
        }
    }
}

pub async fn manage_profile(
    opts: &ClientOptions,
    action: ProfileAction,
    name: Option<&str>,
    format: GraphFormat,
) -> OpResult<String> {
    // 入力欠落はサーバ接続前に即座に拒否する
    let required_name = match action {
        ProfileAction::List => None,
        ProfileAction::Use | ProfileAction::Save | ProfileAction::Delete => {
            Some(require_profile_name(name)?)
        }
    };

    let (client, snapshot) = opts.connect().await?;
    let result: OpResult<String> = async {
        let updated = match action {
            ProfileAction::List => snapshot,
            ProfileAction::Use => {
                let target = required_name.expect("validated");
                if target != "default" && !snapshot.rack.profiles.iter().any(|p| p == target) {
                    return Err(OpError::invalid(format!("unknown profile {target:?}")));
                }
                client.select_rack_profile(target).await?
            }
            ProfileAction::Save => {
                client
                    .save_rack_profile(required_name.expect("validated"))
                    .await?
            }
            ProfileAction::Delete => {
                let target = required_name.expect("validated");
                if target == "default" {
                    return Err(OpError::invalid("cannot delete built-in 'default' profile"));
                }
                if !snapshot.rack.profiles.iter().any(|p| p == target) {
                    return Err(OpError::invalid(format!("unknown profile {target:?}")));
                }
                client.delete_rack_profile(target).await?
            }
        };
        Ok(PatchbayGraph::from_snapshot(&updated, false).render(format)?)
    }
    .await;
    let _ = client.close().await;
    result
}

fn require_profile_name(name: Option<&str>) -> OpResult<&str> {
    let n = name.map(str::trim).filter(|s| !s.is_empty());
    n.ok_or_else(|| OpError::invalid("profile name is required"))
}
