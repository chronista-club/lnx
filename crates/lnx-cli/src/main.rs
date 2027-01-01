//! `lnx` CLI — パッチベイグラフ一発取得（KDL / Draw.io）＆ LNX 主導結線・MCP サーバ

use std::path::PathBuf;

use anyhow::Context;
use clap::{Parser, Subcommand, ValueEnum};
use lnx_cli::mcp;
use lnx_cli::ops::{
    ClientOptions, ProfileAction, connect_gear, disconnect_gear, fetch_graph, manage_profile,
};
use lnx_cli::patchbay::GraphFormat;

#[derive(Copy, Clone, Debug, PartialEq, Eq, ValueEnum)]
enum FormatArg {
    Kdl,
    Drawio,
    Json,
}

impl From<FormatArg> for GraphFormat {
    fn from(value: FormatArg) -> Self {
        match value {
            FormatArg::Kdl => GraphFormat::Kdl,
            FormatArg::Drawio => GraphFormat::Drawio,
            FormatArg::Json => GraphFormat::Json,
        }
    }
}

#[derive(Parser, Debug)]
#[command(
    name = "lnx",
    version,
    about = "LNX パッチベイ CLI / MCP — Gear ⇄ App グラフ一発取得（KDL / Draw.io）と指名結線"
)]
struct Cli {
    /// endpoint.json のパスを上書き（省略時は自動解決）
    #[arg(long, env = "LNX_ENDPOINT_PATH", global = true)]
    endpoint: Option<PathBuf>,

    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand, Debug)]
enum Command {
    /// 現在のパッチベイ・グラフを一発取得する（既定: KDL）
    Graph {
        /// 出力形式: kdl（情報のみ・既定）/ drawio（図）/ json
        #[arg(short, long, value_enum, default_value_t = FormatArg::Kdl)]
        format: FormatArg,
        /// 接続中の物理機材・アプリだけに絞る
        #[arg(long)]
        connected_only: bool,
        /// 出力先ファイル（省略時は標準出力）
        #[arg(short, long)]
        output: Option<PathBuf>,
    },
    /// LNX 主導で物理機材（Gear）を指定アプリへ結線する
    Connect {
        /// 物理機材の gear_id（例: fgdp, roto, lpd8, xtouch）
        gear_id: String,
        /// 接続先アプリの client_id（例: ladyland, vp, creo-inspector, mf-studio）
        client_id: String,
        /// 別アプリに割当済みでも強制引き継ぎ（Quiesce → Lease 切替）する
        #[arg(long)]
        takeover: bool,
        /// 結果グラフの出力形式
        #[arg(short, long, value_enum, default_value_t = FormatArg::Kdl)]
        format: FormatArg,
    },
    /// 物理機材（Gear）の結線を解除する（Off）
    Disconnect {
        /// 物理機材の gear_id
        gear_id: String,
        /// 結果グラフの出力形式
        #[arg(short, long, value_enum, default_value_t = FormatArg::Kdl)]
        format: FormatArg,
    },
    /// Rack Profile（結線プリセット）の一覧・切替・保存・削除
    Profile {
        #[command(subcommand)]
        action: ProfileSubcommand,
        /// 結果グラフの出力形式
        #[arg(short, long, value_enum, default_value_t = FormatArg::Kdl, global = true)]
        format: FormatArg,
    },
    /// stdio MCP サーバを起動する（Claude / Antigravity / VP 向け）
    Mcp,
}

#[derive(Subcommand, Debug)]
enum ProfileSubcommand {
    /// プロファイル一覧と現在状態を表示
    List,
    /// 指定プロファイルへ一括切替
    Use { name: String },
    /// 現在の結線を指定名で保存
    Save { name: String },
    /// 指定プロファイルを削除
    Delete { name: String },
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let cli = Cli::parse();
    let opts = ClientOptions::cli(cli.endpoint.clone());

    match cli.command {
        Command::Graph {
            format,
            connected_only,
            output,
        } => {
            let rendered = fetch_graph(&opts, format.into(), connected_only).await?;
            if let Some(path) = output {
                std::fs::write(&path, rendered).with_context(|| {
                    if std::env::var_os("APP_SANDBOX_CONTAINER_ID").is_some() {
                        format!(
                            "failed to write {} (in App Store sandboxed CLI, use shell redirection: lnx graph > file)",
                            path.display()
                        )
                    } else {
                        format!("failed to write {}", path.display())
                    }
                })?;
                eprintln!("wrote patchbay graph to {}", path.display());
            } else {
                print!("{rendered}");
            }
        }
        Command::Connect {
            gear_id,
            client_id,
            takeover,
            format,
        } => {
            let rendered =
                connect_gear(&opts, &gear_id, &client_id, takeover, format.into()).await?;
            print!("{rendered}");
        }
        Command::Disconnect { gear_id, format } => {
            let rendered = disconnect_gear(&opts, &gear_id, format.into()).await?;
            print!("{rendered}");
        }
        Command::Profile { action, format } => {
            let (act, name) = match action {
                ProfileSubcommand::List => (ProfileAction::List, None),
                ProfileSubcommand::Use { name } => (ProfileAction::Use, Some(name)),
                ProfileSubcommand::Save { name } => (ProfileAction::Save, Some(name)),
                ProfileSubcommand::Delete { name } => (ProfileAction::Delete, Some(name)),
            };
            let rendered = manage_profile(&opts, act, name.as_deref(), format.into()).await?;
            print!("{rendered}");
        }
        Command::Mcp => {
            mcp::serve_stdio(cli.endpoint).await?;
        }
    }
    Ok(())
}
