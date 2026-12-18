//! アプリ（Vantage Point 等）が `lnx-server` の `gear` / `vp-rpeek` channel に接続するための Rust SDK。
pub use lnx_protocol::{self as protocol, wire::*};
pub use lnx_vp_plugin as rpeek;
use unison::network::{ProtocolClient, QuicClient, TrustAnchors, channel::UnisonChannel};

#[derive(Debug, thiserror::Error)]
#[error("{code}: {message}")]
pub struct RemoteError {
    pub code: String,
    pub message: String,
}

pub struct Client {
    transport: ProtocolClient,
    channel: UnisonChannel,
}

impl Client {
    /// macOS / Unix の既定 endpoint.json パス。
    /// `LNX_ENDPOINT_PATH` 環境変数があれば最優先し、無ければ標準パス
    /// （`~/Library/Application Support/tech.anycreative.lnx-server/endpoint.json`）と
    /// macOS App Group パス（`~/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx/endpoint.json`）
    /// のうち、実在して更新時刻が新しい方を返す。
    pub fn default_endpoint_path() -> Option<std::path::PathBuf> {
        if let Some(explicit) = std::env::var_os("LNX_ENDPOINT_PATH")
            && !explicit.is_empty()
        {
            return Some(std::path::PathBuf::from(explicit));
        }
        let home = std::path::PathBuf::from(std::env::var_os("HOME")?);
        let sandboxed = std::env::var_os("APP_SANDBOX_CONTAINER_ID").is_some();
        Some(Self::resolve_endpoint_for_home(&home, sandboxed))
    }

    pub fn resolve_endpoint_for_home(
        home: &std::path::Path,
        sandboxed: bool,
    ) -> std::path::PathBuf {
        let std_ep = home.join(protocol::ENDPOINT_REL_PATH);
        let real_home = protocol::real_user_home(home);
        let group_dir = real_home
            .join("Library/Group Containers")
            .join(protocol::MACOS_APP_GROUP);
        let group_ep = group_dir.join("endpoint.json");
        let group_server_ep = group_dir.join("server/endpoint.json");
        let mut candidates = vec![std_ep.clone(), group_ep.clone(), group_server_ep];
        if real_home != home {
            candidates.push(real_home.join(protocol::ENDPOINT_REL_PATH));
        }
        let mut best: Option<(std::time::SystemTime, std::path::PathBuf)> = None;
        for candidate in candidates {
            if let Ok(meta) = std::fs::metadata(&candidate) {
                let mtime = meta.modified().unwrap_or(std::time::UNIX_EPOCH);
                if best.as_ref().is_none_or(|(prev, _)| mtime > *prev) {
                    best = Some((mtime, candidate));
                }
            }
        }
        if let Some((_, chosen)) = best {
            return chosen;
        }
        if sandboxed { group_ep } else { std_ep }
    }

    /// 既定の endpoint.json を読み込む。
    pub fn load_default_endpoint() -> anyhow::Result<Endpoint> {
        let path = Self::default_endpoint_path()
            .ok_or_else(|| anyhow::anyhow!("HOME environment variable is not set"))?;
        Self::load_endpoint(&path)
    }

    /// 指定パスの endpoint.json を読み込む。
    pub fn load_endpoint(path: &std::path::Path) -> anyhow::Result<Endpoint> {
        let bytes = std::fs::read(path)?;
        Ok(serde_json::from_slice(&bytes)?)
    }

    /// 既定の endpoint.json から接続する。
    pub async fn connect_default(hello: Hello) -> anyhow::Result<(Self, Snapshot)> {
        let endpoint = Self::load_default_endpoint()?;
        Self::connect(&endpoint, hello).await
    }

    /// 版違いの常駐サービスを停止・上書きしない。再接続と UI はアプリの責務。
    pub async fn connect(
        endpoint: &Endpoint,
        mut hello: Hello,
    ) -> anyhow::Result<(Self, Snapshot)> {
        anyhow::ensure!(
            endpoint.protocol_version == protocol::PROTOCOL_VERSION,
            "incompatible lnx gear protocol"
        );
        let quic = QuicClient::builder()
            .trust_anchors(TrustAnchors::Custom(vec![
                endpoint.certificate_der.clone().into(),
            ]))
            .build()?;
        let transport = ProtocolClient::new(quic);
        tokio::time::timeout(
            std::time::Duration::from_secs(5),
            transport.connect(&format!("https://localhost:{}", endpoint.port)),
        )
        .await??;
        let channel = match tokio::time::timeout(
            std::time::Duration::from_secs(3),
            transport.open_channel(CHANNEL),
        )
        .await
        {
            Ok(Ok(channel)) => channel.with_request_timeout(std::time::Duration::from_secs(10)),
            Ok(Err(error)) => {
                let _ = transport.disconnect().await;
                return Err(error.into());
            }
            Err(error) => {
                let _ = transport.disconnect().await;
                return Err(error.into());
            }
        };
        let client = Self { transport, channel };
        hello.auth_token = endpoint.auth_token.clone();
        let result = client.request("Hello", &hello).await;
        match result {
            Ok(snapshot) if snapshot.server_epoch == endpoint.server_epoch => {
                Ok((client, snapshot))
            }
            result => {
                let _ = client.close().await;
                match result {
                    Err(error) => Err(error),
                    Ok(_) => anyhow::bail!("lnx server epoch changed"),
                }
            }
        }
    }

    pub async fn set_enabled(&self, request: &SetEnabled) -> anyhow::Result<Snapshot> {
        self.request("SetEnabled", request).await
    }

    /// SysEx は物理ドライバの completion まで待つ（最大 128 KiB を考慮して 10 秒）。
    pub async fn send_midi(&self, request: &SendMidi) -> anyhow::Result<Snapshot> {
        self.request_with_timeout("SendMidi", request, std::time::Duration::from_secs(10))
            .await
    }

    pub async fn present(&self, request: &Present) -> anyhow::Result<Snapshot> {
        self.request("Present", request).await
    }

    pub async fn snapshot(&self) -> anyhow::Result<Snapshot> {
        self.request("Snapshot", &serde_json::json!({})).await
    }

    /// 自分の setup（Roto 本体の保存枠 0–63 等）を登録する。空で取り消し
    pub async fn set_gear_setups(&self, request: &SetGearSetups) -> anyhow::Result<Snapshot> {
        self.request("SetGearSetups", request).await
    }

    /// lease を持つ間、自分の setup の中で切り替える。受け付けた時点から snapshot の `configuring` が true、
    /// false に戻って `config_error` が無ければ完了
    pub async fn select_setup(&self, request: &SelectSetup) -> anyhow::Result<Snapshot> {
        self.request("SelectSetup", request).await
    }

    /// lease を持つ間、表に出すページ（Roto MIDI モードの Page 1–4 = `0..=3`）を切り替える。
    /// 完了の見方は `select_setup` と同じ
    pub async fn select_gear_page(&self, request: &SelectGearPage) -> anyhow::Result<Snapshot> {
        self.request("SelectGearPage", request).await
    }

    /// setup の中身をまるごと書く。完了の見方は `select_setup` と同じ
    pub async fn apply_gear_setup(&self, request: &ApplyGearSetup) -> anyhow::Result<Snapshot> {
        self.request("ApplyGearSetup", request).await
    }

    /// アプリが入力停止・発音整理・出力キュー停止を終えてから明示的に呼ぶ。
    pub async fn quiesced(&self, request: &Quiesced) -> anyhow::Result<Snapshot> {
        self.request("Quiesced", request).await
    }

    pub async fn assign_gear(&self, request: &AssignGear) -> anyhow::Result<Snapshot> {
        self.request("AssignGear", request).await
    }

    pub async fn forget_gear(&self, gear_id: impl Into<String>) -> anyhow::Result<Snapshot> {
        self.request(
            "ForgetGear",
            &ForgetGear {
                gear_id: gear_id.into(),
            },
        )
        .await
    }

    pub async fn forget_client(&self, client_id: impl Into<String>) -> anyhow::Result<Snapshot> {
        self.request(
            "ForgetClient",
            &ForgetClient {
                client_id: client_id.into(),
            },
        )
        .await
    }

    pub async fn update_gear_meta(&self, request: &UpdateGearMeta) -> anyhow::Result<Snapshot> {
        self.request("UpdateGearMeta", request).await
    }

    pub async fn reorder_rack(&self, gear_ids: Vec<String>) -> anyhow::Result<Snapshot> {
        self.request("ReorderRack", &ReorderRack { gear_ids }).await
    }

    pub async fn save_rack_profile(&self, name: impl Into<String>) -> anyhow::Result<Snapshot> {
        self.request("SaveRackProfile", &SaveRackProfile { name: name.into() })
            .await
    }

    pub async fn select_rack_profile(&self, name: impl Into<String>) -> anyhow::Result<Snapshot> {
        self.request(
            "SelectRackProfile",
            &SelectRackProfile { name: name.into() },
        )
        .await
    }

    pub async fn delete_rack_profile(&self, name: impl Into<String>) -> anyhow::Result<Snapshot> {
        self.request(
            "DeleteRackProfile",
            &DeleteRackProfile { name: name.into() },
        )
        .await
    }

    pub async fn recv_event(&self) -> anyhow::Result<Event> {
        let message = self.channel.recv().await?;
        Ok(serde_json::from_value(message.payload_as_value()?)?)
    }

    pub async fn close(&self) -> anyhow::Result<()> {
        let _ = self.channel.close().await;
        self.transport.disconnect().await?;
        Ok(())
    }

    async fn request<T: serde::Serialize>(
        &self,
        method: &str,
        request: &T,
    ) -> anyhow::Result<Snapshot> {
        self.request_with_timeout(method, request, std::time::Duration::from_secs(3))
            .await
    }

    async fn request_with_timeout<T: serde::Serialize>(
        &self,
        method: &str,
        request: &T,
        timeout: std::time::Duration,
    ) -> anyhow::Result<Snapshot> {
        let reply: Reply =
            tokio::time::timeout(timeout, self.channel.request(method, request)).await??;
        if let Some(error) = reply.error {
            return Err(RemoteError {
                code: error.code,
                message: error.message,
            }
            .into());
        }
        reply
            .snapshot
            .ok_or_else(|| anyhow::anyhow!("lnx reply missing snapshot"))
    }
}

/// Vantage Point R-Peek Plugin Host 用の汎用 `vp-rpeek` チャネルクライアント。
pub struct RpeekClient {
    transport: ProtocolClient,
    channel: UnisonChannel,
}

impl RpeekClient {
    pub async fn connect_manifest(
        manifest: &rpeek::PluginManifest,
        client_id: impl Into<String>,
        display_name: impl Into<String>,
    ) -> anyhow::Result<(Self, rpeek::PaneSnapshot)> {
        manifest.validate()?;
        let endpoint = Client::load_endpoint(&manifest.endpoint_file)?;
        Self::connect_channel(
            &endpoint,
            &manifest.channel,
            rpeek::RpeekHello {
                protocol_version: rpeek::RPEEK_PROTOCOL_VERSION,
                client_id: client_id.into(),
                display_name: display_name.into(),
                auth_token: endpoint.auth_token.clone(),
            },
        )
        .await
    }

    pub async fn connect(
        endpoint: &Endpoint,
        mut hello: rpeek::RpeekHello,
    ) -> anyhow::Result<(Self, rpeek::PaneSnapshot)> {
        if hello.auth_token.is_empty() {
            hello.auth_token = endpoint.auth_token.clone();
        }
        Self::connect_channel(endpoint, rpeek::RPEEK_CHANNEL, hello).await
    }

    pub async fn connect_channel(
        endpoint: &Endpoint,
        channel_name: &str,
        hello: rpeek::RpeekHello,
    ) -> anyhow::Result<(Self, rpeek::PaneSnapshot)> {
        let quic = QuicClient::builder()
            .trust_anchors(TrustAnchors::Custom(vec![
                endpoint.certificate_der.clone().into(),
            ]))
            .build()?;
        let transport = ProtocolClient::new(quic);
        tokio::time::timeout(
            std::time::Duration::from_secs(5),
            transport.connect(&format!("https://localhost:{}", endpoint.port)),
        )
        .await??;
        let channel = match tokio::time::timeout(
            std::time::Duration::from_secs(3),
            transport.open_channel(channel_name),
        )
        .await
        {
            Ok(Ok(ch)) => ch.with_request_timeout(std::time::Duration::from_secs(18)),
            Ok(Err(err)) => {
                let _ = transport.disconnect().await;
                return Err(err.into());
            }
            Err(err) => {
                let _ = transport.disconnect().await;
                return Err(err.into());
            }
        };
        let client = Self { transport, channel };
        let reply: rpeek::RpeekReply = tokio::time::timeout(
            std::time::Duration::from_secs(5),
            client.channel.request("Hello", &hello),
        )
        .await??;
        if let Some(error) = reply.error {
            let _ = client.close().await;
            return Err(RemoteError {
                code: error.code,
                message: error.message,
            }
            .into());
        }
        match reply.pane {
            Some(pane) => Ok((client, pane)),
            None => {
                let _ = client.close().await;
                anyhow::bail!("vp-rpeek reply missing pane snapshot")
            }
        }
    }

    pub async fn get_pane(&self) -> anyhow::Result<rpeek::PaneSnapshot> {
        let reply: rpeek::RpeekReply = tokio::time::timeout(
            std::time::Duration::from_secs(5),
            self.channel.request("GetPane", &serde_json::json!({})),
        )
        .await??;
        if let Some(error) = reply.error {
            return Err(RemoteError {
                code: error.code,
                message: error.message,
            }
            .into());
        }
        reply
            .pane
            .ok_or_else(|| anyhow::anyhow!("vp-rpeek reply missing pane snapshot"))
    }

    pub async fn dispatch_action(
        &self,
        request: &rpeek::DispatchActionRequest,
    ) -> anyhow::Result<rpeek::DispatchActionReply> {
        Ok(tokio::time::timeout(
            std::time::Duration::from_secs(18),
            self.channel.request("DispatchAction", request),
        )
        .await??)
    }

    pub async fn recv_event(&self) -> anyhow::Result<rpeek::PaneChangedEvent> {
        let message = self.channel.recv().await?;
        Ok(serde_json::from_value(message.payload_as_value()?)?)
    }

    pub async fn close(&self) -> anyhow::Result<()> {
        let _ = self.channel.close().await;
        self.transport.disconnect().await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn endpoint_resolution_finds_app_group_from_sandboxed_home_and_prefers_newest_mtime() {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root =
            std::env::temp_dir().join(format!("lnx-client-ep-{}-{nanos}", std::process::id()));
        let real_home = root.join("Users/makomac");
        let sandbox_home = real_home.join("Library/Containers/tech.anycreative.ladyland/Data");
        let group_ep = real_home
            .join("Library/Group Containers")
            .join(protocol::MACOS_APP_GROUP)
            .join("endpoint.json");
        let std_ep = real_home.join(protocol::ENDPOINT_REL_PATH);

        std::fs::create_dir_all(&sandbox_home).unwrap();
        std::fs::create_dir_all(group_ep.parent().unwrap()).unwrap();
        std::fs::create_dir_all(std_ep.parent().unwrap()).unwrap();

        // 1. Only App Group endpoint exists -> sandboxed client resolves it
        std::fs::write(&group_ep, b"{}").unwrap();
        assert_eq!(
            Client::resolve_endpoint_for_home(&sandbox_home, true),
            group_ep
        );

        // 2. Both standard and App Group exist -> newer mtime wins
        std::thread::sleep(std::time::Duration::from_millis(20));
        std::fs::write(&std_ep, b"{}").unwrap();
        assert_eq!(Client::resolve_endpoint_for_home(&real_home, false), std_ep);

        std::thread::sleep(std::time::Duration::from_millis(20));
        std::fs::write(&group_ep, b"{}").unwrap();
        assert_eq!(
            Client::resolve_endpoint_for_home(&real_home, false),
            group_ep
        );

        let _ = std::fs::remove_dir_all(&root);
    }
}
