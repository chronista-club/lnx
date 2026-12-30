//! サーバの身元 — 自己署名の証明書を一度だけ作って保存し、以後はそれを使う。
//!
//! アプリは証明書を pin する（QR ペアリング）。起動のたびに作り直すと pin が外れるので、
//! `<dir>/cert.pem` と `<dir>/key.pem` に置いて使い続ける。消せば次の起動で作り直し、
//! アプリはペアリングし直しになる。
//!
//! アプリの側の身元はペアリングトークン（`<dir>/pairing-token`）。証明書は TLS で誰にでも見えるので秘密にならない。
//! トークンはペアリング URL だけで渡し、LAN の待ち受けはこれを提示した接続だけに応える（`serve`）。
use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use subtle::ConstantTimeEq;
use tracing::warn;
use unison::network::CertSource;

use crate::gear::settings::atomic_write;

const PAIRING_TOKEN_FILE: &str = "pairing-token";
const PAIRING_TOKEN_BYTES: usize = 32;

/// ペアリング済みのアプリが `unison.auth` で提示する共有の秘密（256 bit、base64url で padding なし）。
/// ログに紛れ込まないよう、Debug は中身を出さない
#[derive(Clone)]
pub struct PairingToken(String);

impl PairingToken {
    pub fn generate() -> Result<Self> {
        let mut bytes = [0u8; PAIRING_TOKEN_BYTES];
        getrandom::fill(&mut bytes)
            .map_err(|e| anyhow::anyhow!("ペアリングトークンの乱数を取れない: {e}"))?;
        Ok(Self(URL_SAFE_NO_PAD.encode(bytes)))
    }

    fn parse(text: &str) -> Option<Self> {
        let text = text.trim();
        let bytes = URL_SAFE_NO_PAD.decode(text).ok()?;
        (bytes.len() == PAIRING_TOKEN_BYTES).then(|| Self(text.to_string()))
    }

    /// `dir` にトークンがあれば読み、無ければ作って 0600 で保存する。
    /// 中身が壊れていたら作り直す（アプリはペアリングし直しになる）
    fn load_or_create(dir: &Path) -> Result<Self> {
        let path = dir.join(PAIRING_TOKEN_FILE);
        match std::fs::read(&path) {
            Ok(bytes) => {
                if let Some(token) = std::str::from_utf8(&bytes).ok().and_then(Self::parse) {
                    return Ok(token);
                }
                warn!(
                    path = %path.display(),
                    "auth: corrupt pairing token file; regenerating (clients must re-pair)"
                );
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => {
                return Err(e).with_context(|| format!("{} を読めない", path.display()));
            }
        }
        let token = Self::generate()?;
        atomic_write(dir, PAIRING_TOKEN_FILE, token.0.as_bytes())
            .with_context(|| format!("{} に書けない", path.display()))?;
        Ok(token)
    }

    /// 提示された credential と同じか（定数時間で比べる）
    pub fn matches(&self, credential: &[u8]) -> bool {
        self.0.as_bytes().ct_eq(credential).into()
    }

    /// 秘密そのもの。ペアリング URL と `authenticate` に渡すときだけ使う
    pub fn expose(&self) -> &str {
        &self.0
    }
}

impl std::fmt::Debug for PairingToken {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("PairingToken(***)")
    }
}

pub struct ServerIdentity {
    cert_path: PathBuf,
    key_path: PathBuf,
    cert_der: Vec<u8>,
    pairing_token: PairingToken,
}

impl ServerIdentity {
    /// `dir` に証明書とペアリングトークンがあれば読み、無ければ作って保存する
    pub fn load_or_create(dir: &Path) -> Result<Self> {
        let cert_path = dir.join("cert.pem");
        let key_path = dir.join("key.pem");
        if !(cert_path.exists() && key_path.exists()) {
            create(dir, &cert_path, &key_path)?;
        }
        let pem = std::fs::read(&cert_path)
            .with_context(|| format!("証明書 {} を読めない", cert_path.display()))?;
        let cert = rustls_pemfile::certs(&mut pem.as_slice())
            .next()
            .context("証明書が空")?
            .context("証明書の PEM を読めない")?;
        Ok(Self {
            cert_path,
            key_path,
            cert_der: cert.as_ref().to_vec(),
            pairing_token: PairingToken::load_or_create(dir)?,
        })
    }

    /// leaf 証明書の DER（アプリが pin する値）
    pub fn cert_der(&self) -> &[u8] {
        &self.cert_der
    }

    /// TLS の cert source（保存したファイルを読む）
    pub fn cert_source(&self) -> CertSource {
        CertSource::FromFile {
            cert_path: self.cert_path.clone(),
            key_path: self.key_path.clone(),
        }
    }

    /// アプリが LAN の待ち受けに提示する秘密
    pub fn pairing_token(&self) -> &PairingToken {
        &self.pairing_token
    }

    pub fn cert_path(&self) -> &Path {
        &self.cert_path
    }
}

fn create(dir: &Path, cert_path: &Path, key_path: &Path) -> Result<()> {
    std::fs::create_dir_all(dir).with_context(|| format!("{} を作れない", dir.display()))?;
    // pin は DER のバイト一致だけを見る（SAN は見ない）。SAN は loopback だけで足りる。
    // 新規作成時は club-unison v2.5 と揃えて ECDSA P-384 で署名する（既存の P-256 証明書は作り直さずそのまま読む）
    let sans = vec![
        "localhost".to_string(),
        "::1".to_string(),
        "127.0.0.1".to_string(),
    ];
    let signing_key = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P384_SHA384)
        .context("ECDSA P-384 秘密鍵を作れない")?;
    let cert = rcgen::CertificateParams::new(sans)
        .context("証明書パラメータを作れない")?
        .self_signed(&signing_key)
        .context("自己署名証明書を作れない")?;
    write_private(key_path, signing_key.serialize_pem().as_bytes())?;
    std::fs::write(cert_path, cert.pem())
        .with_context(|| format!("{} に書けない", cert_path.display()))?;
    Ok(())
}

/// 鍵は本人だけが読めるように作る
fn write_private(path: &Path, bytes: &[u8]) -> Result<()> {
    use std::io::Write;
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(path)
        .with_context(|| format!("{} に書けない", path.display()))?;
    file.write_all(bytes)?;
    Ok(())
}

/// macOS App Group コンテナ（`<real_home>/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx`）
pub fn app_group_dir_for_home(home: &Path) -> PathBuf {
    lnx_protocol::real_user_home(home)
        .join("Library/Group Containers")
        .join(lnx_protocol::MACOS_APP_GROUP)
}

/// App Sandbox 内ではメインアプリと `lnx-server` が別コンテナになるため、共有 App Group 配下の `server/` を使う
pub fn resolve_default_state_dir(
    home: Option<&Path>,
    fallback: Option<PathBuf>,
    sandboxed: bool,
) -> Option<PathBuf> {
    if sandboxed && let Some(home) = home {
        return Some(app_group_dir_for_home(home).join("server"));
    }
    fallback
}

/// 既定の置き場（非 Sandbox の macOS なら ~/Library/Application Support/tech.anycreative.lnx-server、
/// App Sandbox 内なら ~/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx/server）
pub fn default_dir() -> Option<PathBuf> {
    let home = std::env::var_os("HOME").map(PathBuf::from);
    let fallback = directories::ProjectDirs::from("tech", "anycreative", "lnx-server")
        .map(|d| d.data_dir().to_path_buf());
    let sandboxed = std::env::var_os("APP_SANDBOX_CONTAINER_ID").is_some();
    resolve_default_state_dir(home.as_deref(), fallback, sandboxed)
}

/// ペアリング用の URL。ios lane と合意した契約:
/// `lnx://pair?v=1&name=<Bonjour のインスタンス名>&token=<ペアリングトークン>&cert=<leaf DER の base64url、padding なし>`。
/// 秘密を含むので、ログには出さない
pub fn pairing_url(name: &str, cert_der: &[u8], token: &PairingToken) -> String {
    format!(
        "lnx://pair?v=1&name={}&token={}&cert={}",
        percent_encode(name),
        token.expose(),
        URL_SAFE_NO_PAD.encode(cert_der)
    )
}

/// RFC 3986 の unreserved 以外を %XX に
fn percent_encode(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// ターミナルに出す QR（白黒反転しても読めるよう、半角ブロックで縦 2 段を 1 行に）
pub fn render_qr(text: &str) -> Result<String> {
    let code = qrcode::QrCode::new(text.as_bytes()).context("QR を作れない")?;
    Ok(code
        .render::<qrcode::render::unicode::Dense1x2>()
        .dark_color(qrcode::render::unicode::Dense1x2::Light)
        .light_color(qrcode::render::unicode::Dense1x2::Dark)
        .quiet_zone(true)
        .build())
}
