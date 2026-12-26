//! `lnx mcp` — `rmcp` (stdio transport) による LNX パッチベイ MCP サーバ

use std::path::PathBuf;

use rmcp::{
    ErrorData as McpError, ServiceExt,
    handler::server::{tool::ToolRouter, wrapper::Parameters},
    model::{CallToolResult, ContentBlock, ServerCapabilities, ServerConfig},
    schemars::JsonSchema,
    tool, tool_handler, tool_router,
    transport::stdio,
};
use serde::Deserialize;

use crate::ops::{
    ClientOptions, OpError, ProfileAction, connect_gear, disconnect_gear, fetch_graph,
    manage_profile,
};
use crate::patchbay::GraphFormat;

#[derive(Debug, Deserialize, JsonSchema)]
pub struct PatchbayGraphParams {
    /// 出力形式: "kdl"（既定・情報のみ）/ "drawio"（Draw.io XML 図）/ "json"
    #[serde(default)]
    pub format: Option<String>,
    /// true のとき接続中の物理機材・アプリのみに絞る（既定: false）
    #[serde(default)]
    pub connected_only: Option<bool>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct PatchbayConnectParams {
    /// 結線する物理機材の gear_id（例: "fgdp", "roto", "lpd8", "xtouch"）
    pub gear_id: String,
    /// 結線先のアプリ client_id（例: "ladyland", "vp", "creo-inspector", "dark-night", "mf-studio"）
    pub client_id: String,
    /// 別アプリに割当済みの場合に強制引き継ぎ（Quiesce → Lease 切替）するか（既定: false）
    #[serde(default)]
    pub takeover: Option<bool>,
    /// 応答グラフ形式: "kdl"（既定）/ "drawio" / "json"
    #[serde(default)]
    pub format: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct PatchbayDisconnectParams {
    /// 結線解除する物理機材の gear_id
    pub gear_id: String,
    /// 応答グラフ形式: "kdl"（既定）/ "drawio" / "json"
    #[serde(default)]
    pub format: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
pub struct PatchbayProfileParams {
    /// 操作種別: "list" | "use" | "save" | "delete"
    pub action: String,
    /// 対象プロファイル名（use / save / delete 時は必須）
    #[serde(default)]
    pub name: Option<String>,
    /// 応答グラフ形式: "kdl"（既定）/ "drawio" / "json"
    #[serde(default)]
    pub format: Option<String>,
}

#[derive(Clone)]
pub struct LnxMcpServer {
    opts: ClientOptions,
    tool_router: ToolRouter<Self>,
}

#[tool_router]
impl LnxMcpServer {
    pub fn new(endpoint_path: Option<PathBuf>) -> Self {
        Self {
            opts: ClientOptions::mcp(endpoint_path),
            tool_router: Self::tool_router(),
        }
    }

    #[tool(
        name = "patchbay_graph",
        description = "Fetch the complete LNX Gear <-> App patchbay graph in one call. Supports format='kdl' (default, structured info), format='drawio' (Draw.io mxfile XML diagram), or format='json'."
    )]
    pub async fn patchbay_graph(
        &self,
        Parameters(params): Parameters<PatchbayGraphParams>,
    ) -> Result<CallToolResult, McpError> {
        let format = parse_format(params.format.as_deref())?;
        let connected_only = params.connected_only.unwrap_or(false);
        let text = fetch_graph(&self.opts, format, connected_only)
            .await
            .map_err(map_op_err)?;
        Ok(CallToolResult::success(vec![ContentBlock::text(text)]))
    }

    #[tool(
        name = "patchbay_connect",
        description = "Assign (patch) a physical Gear to a target App client_id from LNX (e.g. gear_id='fgdp', client_id='ladyland'). Set takeover=true to hand off from another assigned app. Returns the updated patchbay graph."
    )]
    pub async fn patchbay_connect(
        &self,
        Parameters(params): Parameters<PatchbayConnectParams>,
    ) -> Result<CallToolResult, McpError> {
        let format = parse_format(params.format.as_deref())?;
        let text = connect_gear(
            &self.opts,
            &params.gear_id,
            &params.client_id,
            params.takeover.unwrap_or(false),
            format,
        )
        .await
        .map_err(map_op_err)?;
        Ok(CallToolResult::success(vec![ContentBlock::text(text)]))
    }

    #[tool(
        name = "patchbay_disconnect",
        description = "Disconnect (unassign) a physical Gear from its current App in LNX. Returns the updated patchbay graph."
    )]
    pub async fn patchbay_disconnect(
        &self,
        Parameters(params): Parameters<PatchbayDisconnectParams>,
    ) -> Result<CallToolResult, McpError> {
        let format = parse_format(params.format.as_deref())?;
        let text = disconnect_gear(&self.opts, &params.gear_id, format)
            .await
            .map_err(map_op_err)?;
        Ok(CallToolResult::success(vec![ContentBlock::text(text)]))
    }

    #[tool(
        name = "patchbay_profile",
        description = "Manage LNX Rack patchbay profiles (action: 'list' | 'use' | 'save' | 'delete'). Note: 'use' forcefully takes over existing gear assignments without confirmation. Returns the updated patchbay graph."
    )]
    pub async fn patchbay_profile(
        &self,
        Parameters(params): Parameters<PatchbayProfileParams>,
    ) -> Result<CallToolResult, McpError> {
        let action = ProfileAction::parse(&params.action).map_err(map_op_err)?;
        let format = parse_format(params.format.as_deref())?;
        let text = manage_profile(&self.opts, action, params.name.as_deref(), format)
            .await
            .map_err(map_op_err)?;
        Ok(CallToolResult::success(vec![ContentBlock::text(text)]))
    }
}

#[tool_handler(router = self.tool_router)]
impl rmcp::ServerHandler for LnxMcpServer {
    fn get_info(&self) -> ServerConfig {
        let mut info = ServerConfig::default();
        info.instructions = Some(
            "LNX Patchbay MCP Server — inspect and route physical MIDI/USB Gears to Apps (Ladyland, Vantage Point, Creo Inspector, DarkNight, Modeling Factory). Use patchbay_graph (format='kdl' for concise info, format='drawio' for a visual Draw.io XML diagram) to get the full patchbay graph in one shot."
                .into(),
        );
        info.capabilities = ServerCapabilities::builder().enable_tools().build();
        info
    }
}

fn parse_format(raw: Option<&str>) -> Result<GraphFormat, McpError> {
    match raw {
        None => Ok(GraphFormat::Kdl),
        Some(s) => GraphFormat::parse(s).map_err(|e| McpError::invalid_params(e.to_string(), None)),
    }
}

fn map_op_err(err: OpError) -> McpError {
    match err {
        OpError::InvalidInput(msg) => McpError::invalid_params(msg, None),
        OpError::Internal(err) => McpError::internal_error(format!("{err:#}"), None),
    }
}

pub async fn serve_stdio(endpoint_path: Option<PathBuf>) -> anyhow::Result<()> {
    let server = LnxMcpServer::new(endpoint_path);
    let running = server.serve(stdio()).await?;
    running.waiting().await?;
    Ok(())
}
