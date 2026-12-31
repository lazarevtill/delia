// Spec: docs/specs/models.md
//! The one HTTP client and the model download helper (R1 to R5): pinned https URLs, redirects only to the file's
//! allowed hosts, the body capped at the manifest size, a cut-off download resumed with `Range`, and a sha256 check
//! before the file is put in place.

use crate::manifest::{ModelFile, set_files};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::Path;
use std::sync::LazyLock;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;
use ureq::http::{Response, Uri};
use ureq::tls::{RootCerts, TlsConfig};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    connect_timeout_seconds: u64,
    read_timeout_seconds: u64,
    max_redirects: u32,
    user_agent: String,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/config/net.json"
    )))
    .expect("shared/config/net.json is valid; a test parses it")
});

#[derive(Debug)]
pub enum NetError {
    Status(u16),
    /// The origins (scheme and host) of the URL that redirected and of where it pointed.
    Redirect {
        from: String,
        to: String,
    },
    TooManyRedirects {
        max: u32,
    },
    Checksum {
        file: String,
    },
    TooLong {
        file: String,
    },
    Io(String),
    Network(String),
    /// R5: the caller stopped the download; the bytes so far stay in the `.part` to go on from.
    Stopped,
}

impl fmt::Display for NetError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            NetError::Status(code) => write!(f, "HTTP {code}"),
            NetError::Redirect { from, to } => {
                write!(f, "{from} redirected to {to}, which is not an allowed host")
            }
            NetError::TooManyRedirects { max } => write!(f, "more than {max} redirects"),
            NetError::Checksum { file } => write!(f, "{file} did not match its checksum"),
            NetError::TooLong { file } => write!(f, "{file} is larger than the manifest says"),
            NetError::Io(e) | NetError::Network(e) => f.write_str(e),
            NetError::Stopped => f.write_str("the download was stopped"),
        }
    }
}

/// The one HTTP client. It follows no redirect by itself: `download_file` checks each hop (R2), and so does a calendar
/// link's read (calendar R14).
pub struct Http {
    pub(crate) agent: ureq::Agent,
}

impl Http {
    /// The product's client: https only (R1), with the timeouts and the User-Agent of `shared/config/net.json`, through
    /// a proxy set in `ALL_PROXY`, `HTTPS_PROXY` or `HTTP_PROXY`, else the static proxy of the Windows settings.
    pub fn new() -> Http {
        Http::with(true, ureq::Proxy::try_from_env(), None)
    }

    /// For the in-crate tests: also allows `http://127.0.0.1`, and never goes through a proxy.
    #[cfg(test)]
    pub(crate) fn loopback() -> Http {
        Http::with(false, None, None)
    }

    /// Calendar R8, R14: a calendar's client, Google's or a link's, https only and through the proxy the model downloads
    /// use, each request bounded as a whole by `request_seconds`.
    pub fn calendar(request_seconds: u64) -> Http {
        Http::with(true, ureq::Proxy::try_from_env(), Some(request_seconds))
    }

    /// Summary R8: a summary engine's client. The whole request is bounded by `request_seconds` and no single read is,
    /// since an engine writes nothing until its answer is done. `http` and no proxy only for a `local` host, one on this
    /// computer or the user's own network, which summary R7 lets through; any other goes as a model download does.
    pub(crate) fn engine(local: bool, request_seconds: u64) -> Http {
        let proxy = if local {
            None
        } else {
            ureq::Proxy::try_from_env()
        };
        let config = Self::config(!local, proxy, Some(request_seconds));
        #[cfg(any(windows, test))]
        let agent = crate::engine_socket::agent(config);
        #[cfg(not(any(windows, test)))]
        let agent = config.into();
        Http { agent }
    }

    /// The client; with `request_seconds`, the whole request is bounded by it instead of each read.
    fn with(https_only: bool, proxy: Option<ureq::Proxy>, request_seconds: Option<u64>) -> Http {
        Http {
            agent: Self::config(https_only, proxy, request_seconds).into(),
        }
    }

    fn config(
        https_only: bool,
        proxy: Option<ureq::Proxy>,
        request_seconds: Option<u64>,
    ) -> ureq::config::Config {
        let per_read = match request_seconds {
            Some(_) => None,
            None => Some(Duration::from_secs(CONFIG.read_timeout_seconds)),
        };
        ureq::Agent::config_builder()
            .https_only(https_only)
            .proxy(proxy)
            .max_redirects(0)
            .http_status_as_error(false)
            // The host lookup is a phase of its own in ureq, before connecting; it gets the same bound.
            .timeout_resolve(Some(Duration::from_secs(CONFIG.connect_timeout_seconds)))
            .timeout_connect(Some(Duration::from_secs(CONFIG.connect_timeout_seconds)))
            .timeout_per_read(per_read)
            .timeout_global(request_seconds.map(Duration::from_secs))
            .user_agent(format!(
                "{}/{}",
                CONFIG.user_agent,
                env!("CARGO_PKG_VERSION")
            ))
            // The Windows certificate store, so a network that inspects TLS with its own root still downloads.
            .tls_config(
                TlsConfig::builder()
                    .root_certs(RootCerts::PlatformVerifier)
                    .build(),
            )
            .build()
    }
}

impl Http {
    /// Summary R8: a POST of `body` with `headers`; the answer's status and body, at most `max_bytes` of it.
    pub(crate) fn post(
        &self,
        url: &str,
        headers: &[(&'static str, String)],
        body: &[u8],
        max_bytes: u64,
    ) -> Result<(u16, Vec<u8>), ureq::Error> {
        let mut request = self.agent.post(url);
        for (name, value) in headers {
            request = request.header(*name, value);
        }
        capped(request.send(body)?, max_bytes)
    }

    /// Calendar R8: a GET with `headers`; the answer's status and body, at most `max_bytes` of it.
    pub(crate) fn get(
        &self,
        url: &str,
        headers: &[(&'static str, String)],
        max_bytes: u64,
    ) -> Result<(u16, Vec<u8>), ureq::Error> {
        let mut request = self.agent.get(url);
        for (name, value) in headers {
            request = request.header(*name, value);
        }
        capped(request.call()?, max_bytes)
    }
}

/// Calendar R14: how many redirects a request follows (`shared/config/net.json`).
pub(crate) fn max_redirects() -> u32 {
    CONFIG.max_redirects
}

/// An answer's status and body, at most `max_bytes` of it.
pub(crate) fn capped(
    mut response: Response<ureq::Body>,
    max_bytes: u64,
) -> Result<(u16, Vec<u8>), ureq::Error> {
    let status = response.status().as_u16();
    // ureq's limit fails a body of exactly the limit, so the read may take one byte more and the length decides.
    let bytes = response
        .body_mut()
        .with_config()
        .limit(max_bytes.saturating_add(1))
        .read_to_vec()?;
    if bytes.len() as u64 > max_bytes {
        return Err(ureq::Error::BodyExceedsLimit(max_bytes));
    }
    Ok((status, bytes))
}

impl Default for Http {
    fn default() -> Http {
        Http::new()
    }
}

/// R2: `host` is listed, or matches a `*.example.com` entry: `example.com` or a host ending in `.example.com`.
pub fn host_allowed(host: &str, allowed: &[String]) -> bool {
    let host = host.to_ascii_lowercase();
    allowed.iter().any(|entry| {
        let entry = entry.to_ascii_lowercase();
        match entry.strip_prefix("*.") {
            Some(base) => {
                host == base
                    || host
                        .strip_suffix(base)
                        .is_some_and(|rest| rest.ends_with('.'))
            }
            None => host == entry,
        }
    })
}

/// R2: the URL a redirect from `current` to `location` leads to, if Delia may follow it. Only an `https` URL on an
/// allowed host, or a path starting with one `/`, which keeps the current host.
pub fn next_hop(current: &str, location: &str, allowed: &[String]) -> Result<String, NetError> {
    let refused = || NetError::Redirect {
        from: origin(current),
        to: origin(location),
    };
    let target: Uri = location.parse().map_err(|_| refused())?;
    match (target.scheme_str(), target.host()) {
        (None, None) if location.starts_with('/') && !location.starts_with("//") => {
            let base: Uri = current.parse().map_err(|_| refused())?;
            match (base.scheme_str(), base.authority()) {
                (Some(scheme), Some(authority)) => Ok(format!("{scheme}://{authority}{location}")),
                _ => Err(refused()),
            }
        }
        (Some(scheme), Some(host))
            if scheme.eq_ignore_ascii_case("https") && host_allowed(host, allowed) =>
        {
            Ok(location.to_string())
        }
        _ => Err(refused()),
    }
}

/// A URL without its path and query, so an error names the host and not a signed CDN link.
fn origin(url: &str) -> String {
    match url.parse::<Uri>() {
        Ok(uri) => match (uri.scheme_str(), uri.authority()) {
            (Some(scheme), Some(authority)) => format!("{scheme}://{authority}"),
            _ => uri.path().to_string(),
        },
        Err(_) => url.split(['?', '#']).next().unwrap_or_default().to_string(),
    }
}

/// R3 to R5: puts `file` in `dir/<file>` unless it is already there with its manifest size and sha256, so running the
/// step again replaces a file whose bytes went wrong. `progress` gets the bytes received so far, those of a resumed
/// `.part` included.
pub fn download_file(
    http: &Http,
    file: &ModelFile,
    dir: &Path,
    progress: &mut dyn FnMut(u64),
) -> Result<(), NetError> {
    download_file_until(http, file, dir, progress, &AtomicBool::new(false))
}

/// `download_file`, which ends with `Stopped` once `stop` is set, keeping the bytes so far (R5).
pub fn download_file_until(
    http: &Http,
    file: &ModelFile,
    dir: &Path,
    progress: &mut dyn FnMut(u64),
    stop: &AtomicBool,
) -> Result<(), NetError> {
    let target = dir.join(file.file());
    if fs::metadata(&target).is_ok_and(|m| m.is_file() && m.len() == file.size)
        && sha256_of(&target).is_ok_and(|sha256| sha256.eq_ignore_ascii_case(&file.sha256))
    {
        return Ok(());
    }
    let part_name = part_name(file);
    remove_other_parts(dir, file, &part_name);
    let part = dir.join(part_name);
    let result = fetch(http, file, &part, progress, stop)
        .and_then(|()| fs::rename(&part, &target).map_err(io_error));
    // R3, R5: wrong bytes never stay; a download cut off, or a checked file whose rename failed, stays to go on from.
    if matches!(
        result,
        Err(NetError::Checksum { .. } | NetError::TooLong { .. } | NetError::Status(416))
    ) {
        let _ = fs::remove_file(&part);
    }
    result
}

/// R5: where `file` is staged, `<file>.<the first 16 hex digits of its sha256>.part`, so a `.part` of another version
/// of the file is never resumed.
fn part_name(file: &ModelFile) -> String {
    let sha256 = file.sha256.get(..16).unwrap_or(&file.sha256);
    format!("{}.{}.part", file.file(), sha256.to_ascii_lowercase())
}

/// R5: deletes the `.part` files that other versions of `file` left in `dir`: one named after another sha256, or one
/// named `<file>.part`, without a sha256. A file that can't be deleted is left; it is never resumed.
fn remove_other_parts(dir: &Path, file: &ModelFile, keep: &str) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name) = name.to_str().filter(|name| *name != keep) else {
            continue;
        };
        let other = match name
            .strip_prefix(file.file())
            .and_then(|rest| rest.strip_suffix(".part"))
        {
            Some("") => true,
            Some(rest) => {
                rest.len() == 17
                    && rest.starts_with('.')
                    && rest[1..].bytes().all(|b| b.is_ascii_hexdigit())
            }
            None => false,
        };
        if other {
            let _ = fs::remove_file(entry.path());
        }
    }
}

/// Puts the checked file in `part`, going on from the bytes an earlier attempt left there (R5): all of them with the
/// file's sha256 need no request, and the rest of a shorter one is asked for with `Range`.
fn fetch(
    http: &Http,
    file: &ModelFile,
    part: &Path,
    progress: &mut dyn FnMut(u64),
    stop: &AtomicBool,
) -> Result<(), NetError> {
    let mut hasher = Sha256::new();
    let mut have = fs::metadata(part)
        .ok()
        .filter(|m| m.is_file() && m.len() <= file.size)
        .map_or(0, |m| m.len());
    if have > 0 && hash_into(part, &mut hasher, stop).is_err() {
        // R5: a stop while the bytes so far are checked keeps them, and asks for nothing.
        if stop.load(Ordering::SeqCst) {
            return Err(NetError::Stopped);
        }
        (hasher, have) = (Sha256::new(), 0);
    }
    if have == file.size {
        if hex(&hasher.clone().finalize()).eq_ignore_ascii_case(&file.sha256) {
            return Ok(());
        }
        (hasher, have) = (Sha256::new(), 0);
    }
    let response = get(http, file, have)?;
    if response.status().as_u16() == 200 {
        // The whole file, also when the server ignored the range.
        (hasher, have) = (Sha256::new(), 0);
    } else if content_range_start(&response) != Some(have) {
        return Err(NetError::Checksum {
            file: file.file().to_string(),
        });
    }
    let body = response.into_body();
    if body.content_length().is_some_and(|n| n > file.size - have) {
        return Err(NetError::TooLong {
            file: file.file().to_string(),
        });
    }
    if let Some(dir) = part.parent() {
        fs::create_dir_all(dir).map_err(io_error)?;
    }
    let mut out = match have {
        0 => File::create(part),
        _ => OpenOptions::new().append(true).open(part),
    }
    .map_err(io_error)?;
    // One byte past the manifest size tells a body without Content-Length that is too long from a wrong one.
    let mut body = body.into_reader().take(file.size - have + 1);
    let mut buf = vec![0; 64 * 1024];
    let mut received = have;
    loop {
        if stop.load(Ordering::SeqCst) {
            out.sync_all().map_err(io_error)?;
            return Err(NetError::Stopped);
        }
        let n = match body.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(NetError::Network(e.to_string())),
        };
        received += n as u64;
        if received > file.size {
            return Err(NetError::TooLong {
                file: file.file().to_string(),
            });
        }
        hasher.update(&buf[..n]);
        out.write_all(&buf[..n]).map_err(io_error)?;
        progress(received);
    }
    // On disk before the rename: an installed file is judged by its size alone (R6).
    out.sync_all().map_err(io_error)?;
    if received < file.size {
        // The body ended early: the bytes so far stay, and the next attempt goes on from them.
        return Err(NetError::Network(format!(
            "the download stopped after {received} of {} bytes",
            file.size
        )));
    }
    if !hex(&hasher.finalize()).eq_ignore_ascii_case(&file.sha256) {
        return Err(NetError::Checksum {
            file: file.file().to_string(),
        });
    }
    Ok(())
}

/// Where the body of a `206` answer starts in the file, from its `Content-Range: bytes <start>-<end>/<total>`.
fn content_range_start(response: &Response<ureq::Body>) -> Option<u64> {
    let value = response.headers().get("content-range")?.to_str().ok()?;
    let (start, _) = value.strip_prefix("bytes ")?.split_once('-')?;
    start.parse().ok()
}

/// Feeds the file at `path` to `hasher`, read in pieces, until `stop` is set, which ends it as `Interrupted`.
fn hash_into(path: &Path, hasher: &mut Sha256, stop: &AtomicBool) -> io::Result<()> {
    let mut file = File::open(path)?;
    let mut buf = vec![0; 64 * 1024];
    loop {
        if stop.load(Ordering::SeqCst) {
            return Err(io::ErrorKind::Interrupted.into());
        }
        match file.read(&mut buf)? {
            0 => return Ok(()),
            n => hasher.update(&buf[..n]),
        }
    }
}

/// The sha256 of the file at `path`, read in pieces, in lowercase hex.
pub fn sha256_of(path: &Path) -> io::Result<String> {
    let mut hasher = Sha256::new();
    hash_into(path, &mut hasher, &AtomicBool::new(false))?;
    Ok(hex(&hasher.finalize()))
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// The answer for the file's URL, following at most `maxRedirects` redirects that `next_hop` allows: `200`, or with
/// `from` past 0, the `206` of a request for the bytes from `from` on (R5), which every hop asks for again.
fn get(http: &Http, file: &ModelFile, from: u64) -> Result<Response<ureq::Body>, NetError> {
    let mut url = file.url.clone();
    let mut redirects = 0;
    loop {
        let mut request = http.agent.get(url.as_str());
        if from > 0 {
            request = request.header("Range", format!("bytes={from}-"));
        }
        let response = request
            .call()
            .map_err(|e| NetError::Network(e.to_string()))?;
        let status = response.status();
        if !status.is_redirection() {
            return match status.as_u16() {
                200 => Ok(response),
                206 if from > 0 => Ok(response),
                code => Err(NetError::Status(code)),
            };
        }
        if redirects == CONFIG.max_redirects {
            return Err(NetError::TooManyRedirects {
                max: CONFIG.max_redirects,
            });
        }
        redirects += 1;
        let location = response
            .headers()
            .get("location")
            .and_then(|v| v.to_str().ok())
            .ok_or(NetError::Status(status.as_u16()))?;
        url = next_hop(&url, location, &file.allowed_redirect_hosts)?;
    }
}

fn io_error(e: io::Error) -> NetError {
    NetError::Io(e.to_string())
}

/// Downloads every file of the set into `models_dir/<set>/` (R6). `progress` gets the bytes in place so far and the
/// set's total.
pub fn install_set(
    http: &Http,
    models_dir: &Path,
    set: &str,
    progress: &mut dyn FnMut(u64, u64),
) -> Result<(), NetError> {
    install_set_until(http, models_dir, set, progress, &AtomicBool::new(false))
}

/// `install_set`, which ends with `Stopped` once `stop` is set, keeping the bytes so far (R5).
pub fn install_set_until(
    http: &Http,
    models_dir: &Path,
    set: &str,
    progress: &mut dyn FnMut(u64, u64),
    stop: &AtomicBool,
) -> Result<(), NetError> {
    let files = set_files(set);
    let total = files.iter().map(|f| f.size).sum();
    let dir = models_dir.join(set);
    let mut done = 0;
    for file in files {
        download_file_until(http, file, &dir, &mut |n| progress(done + n, total), stop)?;
        done += file.size;
        progress(done, total);
    }
    Ok(())
}

#[cfg(test)]
// spec: models R1 R2 R3 R4 R5 R6
mod tests {
    use super::{
        CONFIG, Http, NetError, download_file, download_file_until, host_allowed, next_hop,
    };
    use crate::manifest::{ModelFile, manifest, set_files, set_installed};
    use std::fs;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex};
    use std::time::Duration;

    /// A fresh folder under the system temp dir, removed on drop.
    struct TempDir(PathBuf);

    impl TempDir {
        fn new(name: &str) -> TempDir {
            let path =
                std::env::temp_dir().join(format!("delia-net-{}-{name}", std::process::id()));
            let _ = fs::remove_dir_all(&path);
            fs::create_dir_all(&path).unwrap();
            TempDir(path)
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    /// A loopback HTTP/1.1 server that answers each request with `answer(path)` and counts the requests.
    struct Server {
        url: String,
        requests: Arc<AtomicUsize>,
    }

    fn serve(answer: impl Fn(&str) -> Vec<u8> + Send + 'static) -> Server {
        serve_ranged(move |path, _| answer(path))
    }

    /// `serve`, with the request's `Range` header, if any, given to `answer` too.
    fn serve_ranged(answer: impl Fn(&str, Option<&str>) -> Vec<u8> + Send + 'static) -> Server {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let requests = Arc::new(AtomicUsize::new(0));
        let count = requests.clone();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut line = String::new();
                let _ = reader.read_line(&mut line);
                let path = line.split(' ').nth(1).unwrap_or_default().to_string();
                let mut range = None;
                loop {
                    let mut header = String::new();
                    if reader.read_line(&mut header).unwrap_or(0) == 0 || header == "\r\n" {
                        break;
                    }
                    if let Some((name, value)) = header.split_once(':')
                        && name.eq_ignore_ascii_case("range")
                    {
                        range = Some(value.trim().to_string());
                    }
                }
                count.fetch_add(1, Ordering::SeqCst);
                let _ = stream.write_all(&answer(&path, range.as_deref()));
            }
        });
        Server { url, requests }
    }

    fn ok(body: &[u8]) -> Vec<u8> {
        let head = format!(
            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            body.len()
        );
        [head.as_bytes(), body].concat()
    }

    fn redirect(location: &str) -> Vec<u8> {
        format!("HTTP/1.1 302 Found\r\nLocation: {location}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            .into_bytes()
    }

    /// The sha256 of `b"abc"`, from FIPS 180-2.
    const ABC: &str = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";

    /// Where `row`'s file is staged (R5): named after the first 16 hex digits of its sha256.
    fn part(dir: &Path) -> PathBuf {
        dir.join(format!("model.bin.{}.part", &ABC[..16]))
    }

    fn row(url: &str, size: u64, sha256: &str) -> ModelFile {
        ModelFile {
            name: "test-set/model.bin".to_string(),
            url: url.to_string(),
            sha256: sha256.to_string(),
            size,
            license: "MIT".to_string(),
            origin: "a test model".to_string(),
            allowed_redirect_hosts: vec!["127.0.0.1".to_string()],
        }
    }

    fn refused(result: Result<String, NetError>) -> (String, String) {
        match result {
            Err(NetError::Redirect { from, to }) => (from, to),
            other => panic!("expected a refused redirect, got {other:?}"),
        }
    }

    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Redirects {
        #[serde(rename = "rules")]
        _rules: serde::de::IgnoredAny,
        allowed_redirect_hosts: Vec<String>,
        hops: Vec<Hop>,
        hosts: Vec<HostCase>,
    }

    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Hop {
        from: String,
        location: String,
        to: Option<String>,
    }

    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    struct HostCase {
        host: String,
        allowed: bool,
    }

    // spec: models R5
    #[test]
    fn a_stopped_download_keeps_its_part_to_go_on_from() {
        let tmp = TempDir::new("stopped");
        let server = serve(|_| ok(b"abc"));
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        let stop = AtomicBool::new(true);
        let result = download_file_until(&Http::loopback(), &file, tmp.path(), &mut |_| {}, &stop);
        assert!(matches!(result, Err(NetError::Stopped)), "{result:?}");
        assert!(!tmp.path().join("model.bin").exists());
        assert!(part(tmp.path()).exists(), "the bytes so far stay");
        stop.store(false, Ordering::SeqCst);
        download_file_until(&Http::loopback(), &file, tmp.path(), &mut |_| {}, &stop).unwrap();
        assert_eq!(fs::read(tmp.path().join("model.bin")).unwrap(), b"abc");
    }

    // spec: models R5
    #[test]
    fn a_stop_ends_the_check_of_a_part_before_anything_is_asked_for() {
        let tmp = TempDir::new("stopped-part");
        let server = serve(|_| ok(b"abc"));
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        fs::write(part(tmp.path()), b"ab").unwrap();
        let stop = AtomicBool::new(true);
        let result = download_file_until(&Http::loopback(), &file, tmp.path(), &mut |_| {}, &stop);
        assert!(matches!(result, Err(NetError::Stopped)), "{result:?}");
        assert_eq!(
            server.requests.load(Ordering::SeqCst),
            0,
            "nothing asked for"
        );
        assert_eq!(fs::read(part(tmp.path())).unwrap(), b"ab", "the part stays");
    }

    // The redirect rules both apps replay: shared/fixtures/models/redirects.json.
    #[test]
    fn redirect_rules() {
        let fixture: Redirects = serde_json::from_str(include_str!(
            "../../../../../shared/fixtures/models/redirects.json"
        ))
        .unwrap();
        assert!(!fixture.hops.is_empty() && !fixture.hosts.is_empty());
        let allowed = &fixture.allowed_redirect_hosts;
        for hop in &fixture.hops {
            match (&hop.to, next_hop(&hop.from, &hop.location, allowed)) {
                (Some(to), Ok(found)) => assert_eq!(&found, to, "{}", hop.location),
                (None, result) => {
                    refused(result);
                }
                (Some(_), Err(e)) => panic!("{}: refused: {e}", hop.location),
            }
        }
        for case in &fixture.hosts {
            assert_eq!(
                host_allowed(&case.host, allowed),
                case.allowed,
                "{}",
                case.host
            );
        }
        // A refused redirect names only the hosts, never a signed link.
        assert_eq!(
            refused(next_hop(
                "https://huggingface.co/a",
                "https://evil.example/b?sig=1",
                allowed
            )),
            (
                "https://huggingface.co".to_string(),
                "https://evil.example".to_string()
            )
        );
    }

    #[test]
    fn the_product_client_bounds_the_lookup_the_connection_and_each_read() {
        let timeouts = Http::new().agent.config().timeouts();
        let connect = Some(Duration::from_secs(CONFIG.connect_timeout_seconds));
        assert_eq!(
            timeouts.resolve, connect,
            "a hanging DNS lookup must not stall a download"
        );
        assert_eq!(timeouts.connect, connect);
        let read = Duration::from_secs(CONFIG.read_timeout_seconds);
        assert_eq!(Http::new().agent.config().timeout_per_read(), Some(read));
    }

    #[test]
    fn the_product_client_is_https_only() {
        let server = serve(|_| ok(b"abc"));
        let tmp = TempDir::new("https-only");
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        let result = download_file(&Http::new(), &file, tmp.path(), &mut |_| {});
        assert!(matches!(result, Err(NetError::Network(_))), "{result:?}");
        assert_eq!(server.requests.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn download_checks_size_and_sha256_and_renames() {
        let server = serve(|path| ok(if path == "/right" { b"abc" } else { b"abd" }));
        let tmp = TempDir::new("checks");
        let (target, part) = (tmp.path().join("model.bin"), part(tmp.path()));
        let mut seen = 0;
        let right = row(&format!("{}/right", server.url), 3, ABC);
        download_file(&Http::loopback(), &right, tmp.path(), &mut |n| seen = n).unwrap();
        assert_eq!(fs::read(&target).unwrap(), b"abc");
        assert!(!part.exists());
        assert_eq!(seen, 3);

        fs::remove_file(&target).unwrap();
        let wrong = row(&format!("{}/wrong", server.url), 3, ABC);
        let result = download_file(&Http::loopback(), &wrong, tmp.path(), &mut |_| {});
        assert!(
            matches!(&result, Err(NetError::Checksum { file }) if file == "model.bin"),
            "{result:?}"
        );
        assert!(!target.exists());
        assert!(!part.exists());
    }

    #[test]
    fn body_past_manifest_size_is_refused() {
        let server = serve(|_| ok(&[7; 2000]));
        let tmp = TempDir::new("too-long");
        let file = row(&format!("{}/model.bin", server.url), 1000, ABC);
        let result = download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {});
        assert!(
            matches!(&result, Err(NetError::TooLong { file }) if file == "model.bin"),
            "{result:?}"
        );
        assert!(!tmp.path().join("model.bin").exists());
        assert!(!part(tmp.path()).exists());
    }

    #[test]
    fn a_body_without_its_length_past_the_manifest_size_is_too_long() {
        let server = serve(|_| {
            let mut answer =
                b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
                    .to_vec();
            answer.extend_from_slice(b"7d0\r\n");
            answer.extend_from_slice(&[7; 2000]);
            answer.extend_from_slice(b"\r\n0\r\n\r\n");
            answer
        });
        let tmp = TempDir::new("too-long-chunked");
        let file = row(&format!("{}/model.bin", server.url), 1000, ABC);
        let result = download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {});
        assert!(
            matches!(&result, Err(NetError::TooLong { file }) if file == "model.bin"),
            "{result:?}"
        );
        assert!(!part(tmp.path()).exists());
    }

    #[test]
    fn a_part_longer_than_the_file_or_whole_with_other_bytes_is_discarded() {
        let ranges = Arc::new(Mutex::new(Vec::new()));
        let seen = ranges.clone();
        let server = serve_ranged(move |_, range| {
            seen.lock().unwrap().push(range.map(str::to_string));
            ok(b"abc")
        });
        let tmp = TempDir::new("leftover");
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        for left in [&b"left by an earlier attempt"[..], b"abd"] {
            let _ = fs::remove_file(tmp.path().join("model.bin"));
            fs::write(part(tmp.path()), left).unwrap();
            download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {}).unwrap();
            assert_eq!(fs::read(tmp.path().join("model.bin")).unwrap(), b"abc");
            assert!(!part(tmp.path()).exists());
        }
        assert_eq!(*ranges.lock().unwrap(), [None, None], "both from the start");
    }

    #[test]
    fn a_part_of_another_version_of_the_file_is_never_resumed_and_is_removed() {
        let ranges = Arc::new(Mutex::new(Vec::new()));
        let seen = ranges.clone();
        let server = serve_ranged(move |_, range| {
            seen.lock().unwrap().push(range.map(str::to_string));
            ok(b"abc")
        });
        let tmp = TempDir::new("other-version");
        // Left by other versions of the file: one of an earlier sha256, and one named without a sha256. Each begins as
        // the current file does, so resuming either would look right until the end.
        let older = tmp.path().join("model.bin.0123456789abcdef.part");
        let unnamed = tmp.path().join("model.bin.part");
        fs::write(&older, b"a").unwrap();
        fs::write(&unnamed, b"ab").unwrap();
        // Another file's part is not this file's.
        let other_file = tmp.path().join("model.bin.extra.part");
        fs::write(&other_file, b"x").unwrap();
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {}).unwrap();
        assert_eq!(fs::read(tmp.path().join("model.bin")).unwrap(), b"abc");
        assert_eq!(*ranges.lock().unwrap(), [None], "downloaded from the start");
        assert!(!older.exists(), "the earlier version's part is removed");
        assert!(!unnamed.exists(), "so is the part named without a sha256");
        assert!(!part(tmp.path()).exists());
        assert!(other_file.exists());
    }

    /// The head of a `206` answer with `body`, the bytes of a `total`-byte file from `from`.
    fn partial(body: &[u8], from: usize, total: usize) -> Vec<u8> {
        let head = format!(
            "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {from}-{}/{total}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            total - 1,
            body.len()
        );
        [head.as_bytes(), body].concat()
    }

    #[test]
    fn a_download_cut_off_resumes_where_it_stopped() {
        let ranges = Arc::new(Mutex::new(Vec::new()));
        let seen = ranges.clone();
        let server = serve_ranged(move |_, range| {
            seen.lock().unwrap().push(range.map(str::to_string));
            match range {
                // The first answer stops after one of its three bytes.
                None => {
                    b"HTTP/1.1 200 OK\r\nContent-Length: 3\r\nConnection: close\r\n\r\na".to_vec()
                }
                Some(_) => partial(b"bc", 1, 3),
            }
        });
        let tmp = TempDir::new("resume");
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        let cut = download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {});
        assert!(matches!(cut, Err(NetError::Network(_))), "{cut:?}");
        assert_eq!(fs::read(part(tmp.path())).unwrap(), b"a");

        let mut seen = Vec::new();
        download_file(&Http::loopback(), &file, tmp.path(), &mut |n| seen.push(n)).unwrap();
        assert_eq!(fs::read(tmp.path().join("model.bin")).unwrap(), b"abc");
        assert!(!part(tmp.path()).exists());
        assert_eq!(seen, [3], "progress counts the byte already there");
        assert_eq!(
            *ranges.lock().unwrap(),
            [None, Some("bytes=1-".to_string())]
        );
    }

    #[test]
    fn a_server_that_ignores_the_range_sends_the_file_again_from_the_start() {
        let server = serve_ranged(|_, _| ok(b"abc"));
        let tmp = TempDir::new("range-ignored");
        fs::write(part(tmp.path()), b"a").unwrap();
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {}).unwrap();
        assert_eq!(fs::read(tmp.path().join("model.bin")).unwrap(), b"abc");
        assert_eq!(server.requests.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn a_resumed_file_that_fails_its_check_starts_over_next_time() {
        let server = serve_ranged(|_, range| match range {
            Some(_) => partial(b"bc", 1, 3),
            None => ok(b"abc"),
        });
        let tmp = TempDir::new("resume-wrong");
        // Not the file's first byte.
        fs::write(part(tmp.path()), b"x").unwrap();
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        let wrong = download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {});
        assert!(matches!(wrong, Err(NetError::Checksum { .. })), "{wrong:?}");
        assert!(!part(tmp.path()).exists());
        download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {}).unwrap();
        assert_eq!(fs::read(tmp.path().join("model.bin")).unwrap(), b"abc");
    }

    #[test]
    fn a_verified_file_whose_rename_failed_is_not_downloaded_again() {
        let server = serve(|_| ok(b"abc"));
        let tmp = TempDir::new("rename-failed");
        // The rename can't replace a folder.
        let target = tmp.path().join("model.bin");
        fs::create_dir_all(target.join("held")).unwrap();
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        let failed = download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {});
        assert!(matches!(failed, Err(NetError::Io(_))), "{failed:?}");
        assert_eq!(fs::read(part(tmp.path())).unwrap(), b"abc");

        fs::remove_dir_all(&target).unwrap();
        download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {}).unwrap();
        assert_eq!(fs::read(&target).unwrap(), b"abc");
        assert!(!part(tmp.path()).exists());
        assert_eq!(
            server.requests.load(Ordering::SeqCst),
            1,
            "checked, not fetched"
        );
    }

    #[test]
    fn installed_file_is_not_fetched_again() {
        let server = serve(|_| ok(b"abc"));
        let tmp = TempDir::new("installed");
        let target = tmp.path().join("model.bin");
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        fs::write(&target, b"abc").unwrap();
        download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {}).unwrap();
        assert_eq!(server.requests.load(Ordering::SeqCst), 0);

        // Its size and its sha256 both count: a file of the right size with other bytes is fetched and replaced,
        // and so is a file of another size.
        for (n, wrong) in [&b"xyz"[..], b"abcd"].iter().enumerate() {
            fs::write(&target, wrong).unwrap();
            download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {}).unwrap();
            assert_eq!(server.requests.load(Ordering::SeqCst), n + 1);
            assert_eq!(fs::read(&target).unwrap(), b"abc");
        }
    }

    #[test]
    fn too_many_redirects_fail() {
        assert_eq!(CONFIG.max_redirects, 2);
        let server = serve(|path| match path {
            "/r1" => redirect("/r2"),
            "/r2" => redirect("/model.bin"),
            "/model.bin" => ok(b"abc"),
            _ => redirect("/again"),
        });
        let tmp = TempDir::new("redirects");
        let two = row(&format!("{}/r1", server.url), 3, ABC);
        download_file(&Http::loopback(), &two, tmp.path(), &mut |_| {}).unwrap();
        assert_eq!(fs::read(tmp.path().join("model.bin")).unwrap(), b"abc");

        let before = server.requests.load(Ordering::SeqCst);
        let three = ModelFile {
            name: "test-set/other.bin".to_string(),
            ..row(&format!("{}/loop", server.url), 3, ABC)
        };
        let result = download_file(&Http::loopback(), &three, tmp.path(), &mut |_| {});
        assert!(
            matches!(result, Err(NetError::TooManyRedirects { .. })),
            "{result:?}"
        );
        assert_eq!(server.requests.load(Ordering::SeqCst) - before, 3);
        assert!(!tmp.path().join("other.bin").exists());
    }

    #[test]
    fn manifest_rows_are_complete() {
        assert_eq!(set_files("parakeet-tdt-0.6b-v3-int8").len(), 4);
        for f in manifest() {
            assert!(f.url.starts_with("https://"), "{}: {}", f.name, f.url);
            assert!(
                f.sha256.len() == 64
                    && f.sha256
                        .bytes()
                        .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)),
                "{}: {}",
                f.name,
                f.sha256
            );
            assert!(f.size > 0, "{}", f.name);
            assert!(!f.license.is_empty(), "{}", f.name);
            assert!(!f.allowed_redirect_hosts.is_empty(), "{}", f.name);
            let parts: Vec<&str> = f.name.split('/').collect();
            assert!(
                parts.len() == 2
                    && parts
                        .iter()
                        .all(|p| !p.is_empty() && *p != ".." && !p.contains('\\')),
                "{} is not <set>/<file>",
                f.name
            );
            assert_eq!((f.set(), f.file()), (parts[0], parts[1]));
        }
    }

    #[test]
    fn a_set_is_installed_when_every_file_has_its_size() {
        let set = "parakeet-tdt-0.6b-v3-int8";
        let tmp = TempDir::new("installed-set");
        assert!(!set_installed(tmp.path(), set));
        fs::create_dir_all(tmp.path().join(set)).unwrap();
        for f in set_files(set) {
            // set_len only reserves the size, so the 650 MB encoder costs no write.
            fs::File::create(tmp.path().join(set).join(f.file()))
                .unwrap()
                .set_len(f.size)
                .unwrap();
        }
        assert!(set_installed(tmp.path(), set));
        let last = set_files(set)[3];
        fs::File::create(tmp.path().join(set).join(last.file()))
            .unwrap()
            .set_len(last.size - 1)
            .unwrap();
        assert!(!set_installed(tmp.path(), set));
        assert!(!set_installed(tmp.path(), "no-such-set"));
    }

    // spec: models R1
    #[test]
    #[ignore = "network: asks the model host for the first Parakeet file over https, through Windows' certificate store and proxy, and reads no body; DELIA_HW_TESTS=1"]
    fn the_model_host_answers_over_https() {
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "the_model_host_answers_over_https goes on the network: set DELIA_HW_TESTS=1 to run it"
        );
        let file = &manifest()[0];
        let response = super::get(&Http::new(), file, 0).expect("the model host answers");
        assert_eq!(response.status().as_u16(), 200);
        println!("{} answered 200", file.url);
    }
}
