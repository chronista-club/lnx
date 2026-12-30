//! Chronista 共通 1 行 KDL v2 ログフォーマッタと単一ライター・ローテーション出力。
//! Spec: `vantage-point/docs/spec/04-chronista-common-log.md` (REQ-CLOG-001〜005)
//!
//! 出力形式:
//! ```kdl
//! info ts="2026-12-30T06:14:00.123Z" service="lnx-server" target="lnx_server::gear" "roto: lease granted to creo-inspector"
//! ```

use std::fmt::{self, Write as FmtWrite};
use std::fs::{File, OpenOptions};
use std::io::{self, Write as IoWrite};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use tracing::{Event, Subscriber};
use tracing_subscriber::fmt::format::Writer;
use tracing_subscriber::fmt::{FmtContext, FormatEvent, FormatFields, MakeWriter};
use tracing_subscriber::registry::LookupSpan;

pub const SERVICE_NAME: &str = "lnx-server";
pub const DEFAULT_MAX_BYTES: u64 = 10 * 1024 * 1024;
pub const DEFAULT_MAX_FILES: usize = 5;

/// `tracing_subscriber::fmt` 用の 1 行 KDL v2 フォーマッタ（`service="lnx-server"` 固定）。
pub struct KdlFormatter;

impl<S, N> FormatEvent<S, N> for KdlFormatter
where
    S: Subscriber + for<'a> LookupSpan<'a>,
    N: for<'a> FormatFields<'a> + 'static,
{
    fn format_event(
        &self,
        _ctx: &FmtContext<'_, S, N>,
        mut writer: Writer<'_>,
        event: &Event<'_>,
    ) -> fmt::Result {
        let meta = event.metadata();
        let level = match *meta.level() {
            tracing::Level::ERROR => "error",
            tracing::Level::WARN => "warn",
            tracing::Level::INFO => "info",
            tracing::Level::DEBUG => "debug",
            tracing::Level::TRACE => "trace",
        };
        let ts = format_utc_rfc3339_millis(SystemTime::now());
        write!(writer, "{level} ts=")?;
        write_kdl_string(&mut writer, &ts)?;
        write!(writer, " service=\"{SERVICE_NAME}\" target=")?;
        write_kdl_string(&mut writer, meta.target())?;

        let mut visitor = KdlVisitor {
            writer: &mut writer,
            message: None,
            error: None,
        };
        event.record(&mut visitor);
        if let Some(err) = visitor.error {
            return Err(err);
        }
        if let Some(msg) = visitor.message {
            write!(writer, " ")?;
            write_kdl_string(&mut writer, &msg)?;
        }
        writeln!(writer)
    }
}

struct KdlVisitor<'a, 'w> {
    writer: &'a mut Writer<'w>,
    message: Option<String>,
    error: Option<fmt::Error>,
}

fn is_reserved_header_key(key: &str) -> bool {
    matches!(key, "ts" | "service" | "target")
}

impl tracing::field::Visit for KdlVisitor<'_, '_> {
    fn record_str(&mut self, field: &tracing::field::Field, value: &str) {
        if self.error.is_some() {
            return;
        }
        if field.name() == "message" {
            self.message = Some(value.to_string());
            return;
        }
        if is_reserved_header_key(field.name()) {
            return;
        }
        if let Err(err) = write_kdl_str_prop(self.writer, field.name(), value) {
            self.error = Some(err);
        }
    }

    fn record_debug(&mut self, field: &tracing::field::Field, value: &dyn fmt::Debug) {
        if self.error.is_some() {
            return;
        }
        let s = format!("{value:?}");
        if field.name() == "message" {
            self.message = Some(s);
            return;
        }
        if is_reserved_header_key(field.name()) {
            return;
        }
        if let Err(err) = write_kdl_str_prop(self.writer, field.name(), &s) {
            self.error = Some(err);
        }
    }

    fn record_i64(&mut self, field: &tracing::field::Field, value: i64) {
        if self.error.is_some() || is_reserved_header_key(field.name()) {
            return;
        }
        if let Err(err) = write_kdl_raw_prop(self.writer, field.name(), &value.to_string()) {
            self.error = Some(err);
        }
    }

    fn record_u64(&mut self, field: &tracing::field::Field, value: u64) {
        if self.error.is_some() || is_reserved_header_key(field.name()) {
            return;
        }
        if let Err(err) = write_kdl_raw_prop(self.writer, field.name(), &value.to_string()) {
            self.error = Some(err);
        }
    }

    fn record_f64(&mut self, field: &tracing::field::Field, value: f64) {
        if self.error.is_some() || is_reserved_header_key(field.name()) {
            return;
        }
        let encoded = format_kdl_f64(value);
        if let Err(err) = write_kdl_raw_prop(self.writer, field.name(), &encoded) {
            self.error = Some(err);
        }
    }

    fn record_bool(&mut self, field: &tracing::field::Field, value: bool) {
        if self.error.is_some() || is_reserved_header_key(field.name()) {
            return;
        }
        let encoded = if value { "#true" } else { "#false" };
        if let Err(err) = write_kdl_raw_prop(self.writer, field.name(), encoded) {
            self.error = Some(err);
        }
    }

    fn record_error(
        &mut self,
        field: &tracing::field::Field,
        value: &(dyn std::error::Error + 'static),
    ) {
        self.record_str(field, &value.to_string());
    }
}

fn format_kdl_f64(v: f64) -> String {
    if v.is_nan() {
        "#nan".to_string()
    } else if v.is_infinite() {
        if v.is_sign_negative() {
            "#-inf".to_string()
        } else {
            "#inf".to_string()
        }
    } else {
        let s = v.to_string();
        if s.contains('.') || s.contains('e') || s.contains('E') {
            s
        } else {
            format!("{s}.0")
        }
    }
}

fn is_bare_kdl_ident(s: &str) -> bool {
    !s.is_empty()
        && !s.starts_with(|c: char| c.is_ascii_digit() || c == '-' || c == '+' || c == '.')
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
}

fn write_kdl_key(w: &mut impl FmtWrite, key: &str) -> fmt::Result {
    if is_bare_kdl_ident(key) {
        w.write_str(key)
    } else {
        write_kdl_string(w, key)
    }
}

fn write_kdl_str_prop(w: &mut impl FmtWrite, key: &str, value: &str) -> fmt::Result {
    w.write_char(' ')?;
    write_kdl_key(w, key)?;
    w.write_char('=')?;
    write_kdl_string(w, value)
}

fn write_kdl_raw_prop(w: &mut impl FmtWrite, key: &str, value: &str) -> fmt::Result {
    w.write_char(' ')?;
    write_kdl_key(w, key)?;
    w.write_char('=')?;
    w.write_str(value)
}

fn is_kdl_disallowed_literal(c: char) -> bool {
    let code = c as u32;
    c.is_control()
        || matches!(
            code,
            0x0085
                | 0x200E
                | 0x200F
                | 0x2028
                | 0x2029
                | 0x202A..=0x202E
                | 0x2066..=0x2069
                | 0xFEFF
        )
}

pub fn write_kdl_string(w: &mut impl FmtWrite, raw: &str) -> fmt::Result {
    w.write_char('"')?;
    for ch in raw.chars() {
        match ch {
            '\\' => w.write_str("\\\\")?,
            '"' => w.write_str("\\\"")?,
            '\n' => w.write_str("\\n")?,
            '\r' => w.write_str("\\r")?,
            '\t' => w.write_str("\\t")?,
            c if is_kdl_disallowed_literal(c) => write!(w, "\\u{{{:x}}}", c as u32)?,
            c => w.write_char(c)?,
        }
    }
    w.write_char('"')
}

/// 依存追加なしで `SystemTime` を UTC RFC 3339 ミリ秒（`YYYY-MM-DDTHH:MM:SS.mmmZ`）へ整形する。
pub fn format_utc_rfc3339_millis(now: SystemTime) -> String {
    let dur = now.duration_since(UNIX_EPOCH).unwrap_or_default();
    let total_secs = dur.as_secs() as i64;
    let millis = dur.subsec_millis();
    let days = total_secs.div_euclid(86_400);
    let secs_of_day = total_secs.rem_euclid(86_400);
    let (year, month, day) = civil_from_days(days);
    let hour = secs_of_day / 3600;
    let min = (secs_of_day % 3600) / 60;
    let sec = secs_of_day % 60;
    format!("{year:04}-{month:02}-{day:02}T{hour:02}:{min:02}:{sec:02}.{millis:03}Z")
}

/// Howard Hinnant の civil_from_days アルゴリズム（1970-01-01 = 0）。
fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719_468;
    let era = z.div_euclid(146_097);
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = y + i64::from(m <= 2);
    (year, m as u32, d as u32)
}

/// 単一ライター・サイズ上限ローテーション付きのファイルライター（既定 10 MB × 5 世代）。
#[derive(Clone)]
pub struct RotatingLogWriter {
    inner: Arc<Mutex<RotatingInner>>,
}

struct RotatingInner {
    path: PathBuf,
    max_bytes: u64,
    max_files: usize,
    file: Option<File>,
    current_size: u64,
}

impl RotatingLogWriter {
    pub fn open(path: impl Into<PathBuf>, max_bytes: u64, max_files: usize) -> io::Result<Self> {
        let path = path.into();
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let file = OpenOptions::new().create(true).append(true).open(&path)?;
        let current_size = file.metadata().map(|m| m.len()).unwrap_or(0);
        Ok(Self {
            inner: Arc::new(Mutex::new(RotatingInner {
                path,
                max_bytes: max_bytes.max(1024),
                max_files: max_files.max(1),
                file: Some(file),
                current_size,
            })),
        })
    }

    pub fn open_default(path: impl Into<PathBuf>) -> io::Result<Self> {
        Self::open(path, DEFAULT_MAX_BYTES, DEFAULT_MAX_FILES)
    }
}

impl RotatingInner {
    fn rotate_if_needed(&mut self, incoming: u64) {
        if self.current_size + incoming <= self.max_bytes {
            return;
        }
        self.file = None;
        for idx in (1..self.max_files).rev() {
            let src = rotated_path(&self.path, idx);
            let dst = rotated_path(&self.path, idx + 1);
            if src.exists() {
                let _ = std::fs::rename(&src, &dst);
            }
        }
        if self.path.exists() {
            let _ = std::fs::rename(&self.path, rotated_path(&self.path, 1));
        }
        if let Ok(new_file) = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&self.path)
        {
            self.file = Some(new_file);
            self.current_size = 0;
        }
    }

    fn write_all_safe(&mut self, buf: &[u8]) {
        self.rotate_if_needed(buf.len() as u64);
        if self.file.is_none() {
            self.file = OpenOptions::new()
                .create(true)
                .append(true)
                .open(&self.path)
                .ok();
            self.current_size = self
                .file
                .as_ref()
                .and_then(|f| f.metadata().ok())
                .map(|m| m.len())
                .unwrap_or(0);
        }
        if let Some(ref mut file) = self.file
            && file.write_all(buf).is_ok()
        {
            self.current_size += buf.len() as u64;
        }
    }
}

fn rotated_path(base: &Path, generation: usize) -> PathBuf {
    let mut os = base.as_os_str().to_os_string();
    os.push(format!(".{generation}"));
    PathBuf::from(os)
}

pub struct RotatingGuard {
    inner: Arc<Mutex<RotatingInner>>,
    buf: Vec<u8>,
}

impl IoWrite for RotatingGuard {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.buf.extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        if !self.buf.is_empty()
            && let Ok(mut inner) = self.inner.lock()
        {
            inner.write_all_safe(&self.buf);
            self.buf.clear();
        }
        Ok(())
    }
}

impl Drop for RotatingGuard {
    fn drop(&mut self) {
        let _ = self.flush();
    }
}

impl<'a> MakeWriter<'a> for RotatingLogWriter {
    type Writer = RotatingGuard;

    fn make_writer(&'a self) -> Self::Writer {
        RotatingGuard {
            inner: Arc::clone(&self.inner),
            buf: Vec::with_capacity(256),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn kdl_formatter_emits_club_kdl_valid_single_line_records() {
        let buf = Arc::new(Mutex::new(Vec::<u8>::new()));
        #[derive(Clone)]
        struct BufWriter(Arc<Mutex<Vec<u8>>>);
        impl IoWrite for BufWriter {
            fn write(&mut self, data: &[u8]) -> io::Result<usize> {
                self.0.lock().unwrap().extend_from_slice(data);
                Ok(data.len())
            }
            fn flush(&mut self) -> io::Result<()> {
                Ok(())
            }
        }
        impl<'a> MakeWriter<'a> for BufWriter {
            type Writer = Self;
            fn make_writer(&'a self) -> Self::Writer {
                self.clone()
            }
        }

        let subscriber = tracing_subscriber::fmt()
            .event_format(KdlFormatter)
            .with_writer(BufWriter(Arc::clone(&buf)))
            .finish();

        tracing::subscriber::with_default(subscriber, || {
            tracing::info!(gear = "roto", app = "creo-inspector", "lease granted");
            tracing::warn!(
                target: "lnx_trace",
                dir = "dev→app",
                device = "lpd8",
                app = "vp",
                kind = "cc",
                ok = true,
                latency = f64::NAN,
                "FWD | B7 4F 1F"
            );
            tracing::error!("line1\nline2\u{2028}\"quoted\"\\slash");
        });

        let text = String::from_utf8(buf.lock().unwrap().clone()).unwrap();
        let lines: Vec<&str> = text.lines().collect();
        assert_eq!(lines.len(), 3, "expected 3 KDL lines:\n{text}");
        for line in &lines {
            let doc = club_kdl::Document::parse(line)
                .unwrap_or_else(|e| panic!("invalid KDL v2 line:\n{line}\nerr: {e}"));
            let node = doc.nodes().first().expect("one node per line");
            assert_eq!(
                node.prop("service").and_then(|v| v.as_string()),
                Some(SERVICE_NAME)
            );
            assert!(node.prop("ts").and_then(|v| v.as_string()).is_some());
            assert!(node.prop("target").and_then(|v| v.as_string()).is_some());
        }
        assert!(lines[1].contains("ok=#true"));
        assert!(lines[1].contains("latency=#nan"));
    }

    #[test]
    fn utc_rfc3339_millis_formats_known_epoch_accurately() {
        let t = UNIX_EPOCH + Duration::from_millis(1_798_600_000_123);
        let formatted = format_utc_rfc3339_millis(t);
        assert!(formatted.ends_with(".123Z"));
        assert_eq!(formatted.len(), 24);
    }

    #[test]
    fn rotating_writer_rotates_when_exceeding_max_bytes() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("lnx-server.kdl.log");
        let writer = RotatingLogWriter::open(&path, 1024, 3).unwrap();
        for i in 0..30 {
            let mut w = writer.make_writer();
            writeln!(
                w,
                "info ts=\"2026-12-30T00:00:00.000Z\" service=\"lnx-server\" \"msg {i:040}\""
            )
            .unwrap();
        }
        assert!(path.exists());
        assert!(rotated_path(&path, 1).exists());
    }
}
