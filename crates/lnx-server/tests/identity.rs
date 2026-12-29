//! サーバの身元 — 一度作った証明書を保存して使い続け、ペアリング用の URL を出す
use lnx_server::identity::{PairingToken, ServerIdentity, pairing_url};

fn tmpdir(tag: &str) -> std::path::PathBuf {
    let dir = std::env::temp_dir().join(format!("lnx-identity-{tag}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    dir
}

#[test]
fn 無ければ作って保存し_次は同じ証明書を読む() {
    let dir = tmpdir("persist");
    let first = ServerIdentity::load_or_create(&dir).unwrap();
    assert!(dir.join("cert.pem").exists());
    assert!(dir.join("key.pem").exists());
    assert!(!first.cert_der().is_empty());

    let second = ServerIdentity::load_or_create(&dir).unwrap();
    assert_eq!(
        first.cert_der(),
        second.cert_der(),
        "起動し直しても同じ証明書"
    );
    std::fs::remove_dir_all(&dir).unwrap();
}

#[cfg(unix)]
#[test]
fn 鍵は本人だけが読める() {
    use std::os::unix::fs::PermissionsExt;
    let dir = tmpdir("perm");
    ServerIdentity::load_or_create(&dir).unwrap();
    let mode = std::fs::metadata(dir.join("key.pem"))
        .unwrap()
        .permissions()
        .mode();
    assert_eq!(mode & 0o777, 0o600);
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn 保存した証明書で_tls_の_cert_source_が組める() {
    let dir = tmpdir("source");
    let id = ServerIdentity::load_or_create(&dir).unwrap();
    let key = id.cert_source().resolve().unwrap();
    assert_eq!(key.cert[0].as_ref(), id.cert_der());
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn ペアリング_url_は_lnx_pair_v1_の形() {
    let token = PairingToken::generate().unwrap();
    let url = pairing_url("lnx-mac", &[0xfb, 0xff, 0x01], &token);
    // base64url（+ / の代わりに - _）、padding なし
    let secret = token.expose();
    assert_eq!(
        url,
        format!("lnx://pair?v=1&name=lnx-mac&token={secret}&cert=-_8B")
    );
}

#[test]
fn 名前の空白や記号は_percent_エンコードする() {
    let token = PairingToken::generate().unwrap();
    let url = pairing_url("studio mac&1", &[0], &token);
    assert!(url.starts_with("lnx://pair?v=1&name=studio%20mac%261&token="));
}

#[test]
fn ペアリングトークンは_256_bit_で_保存して使い続ける() {
    use base64::Engine;
    use base64::engine::general_purpose::URL_SAFE_NO_PAD;
    let dir = tmpdir("token");
    let first = ServerIdentity::load_or_create(&dir).unwrap();
    let secret = first.pairing_token().expose().to_string();
    assert_eq!(URL_SAFE_NO_PAD.decode(&secret).unwrap().len(), 32);
    let second = ServerIdentity::load_or_create(&dir).unwrap();
    assert_eq!(second.pairing_token().expose(), secret);
    assert_ne!(PairingToken::generate().unwrap().expose(), secret);
    assert!(!format!("{:?}", first.pairing_token()).contains(&secret));
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(dir.join("pairing-token"))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(mode & 0o777, 0o600);
    }
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn 証明書だけの古い置き場にはトークンを足し_証明書は変えない() {
    let dir = tmpdir("upgrade");
    let old = ServerIdentity::load_or_create(&dir).unwrap();
    std::fs::remove_file(dir.join("pairing-token")).unwrap();
    let upgraded = ServerIdentity::load_or_create(&dir).unwrap();
    assert_eq!(old.cert_der(), upgraded.cert_der(), "pin は外れない");
    assert!(dir.join("pairing-token").exists());
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn 空や壊れたトークンは使わずに作り直す() {
    let dir = tmpdir("broken");
    ServerIdentity::load_or_create(&dir).unwrap();
    for broken in [&b""[..], b"short", &[0xff, 0xfe]] {
        std::fs::write(dir.join("pairing-token"), broken).unwrap();
        let id = ServerIdentity::load_or_create(&dir).unwrap();
        assert_eq!(id.pairing_token().expose().len(), 43);
        assert!(!id.pairing_token().matches(broken));
    }
    std::fs::remove_dir_all(&dir).unwrap();
}
