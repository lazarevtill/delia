// Spec: docs/specs/models.md
//! The one HTTP client and the model download helper (R1 to R5): pinned https URLs, redirects only to the file's
//! allowed hosts, the body capped at the manifest size, and a sha256 check before the file is put in place.

use crate::manifest::{ModelFile, set_files};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::fmt;
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::Path;
use std::sync::LazyLock;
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
        }
    }
}

/// The one HTTP client. It follows no redirect by itself: `download_file` checks each hop (R2).
pub struct Http {
    agent: ureq::Agent,
}

impl Http {
    /// The product's client: https only (R1), with the timeouts and the User-Agent of `shared/config/net.json`, through
    /// a proxy set in `ALL_PROXY`, `HTTPS_PROXY` or `HTTP_PROXY`, else the static proxy of the Windows settings.
    pub fn new() -> Http {
        Http::with(true, ureq::Proxy::try_from_env())
    }

    /// For the in-crate tests: also allows `http://127.0.0.1`, and never goes through a proxy.
    #[cfg(test)]
    fn loopback() -> Http {
        Http::with(false, None)
    }

    fn with(https_only: bool, proxy: Option<ureq::Proxy>) -> Http {
        let config = ureq::Agent::config_builder()
            .https_only(https_only)
            .proxy(proxy)
            .max_redirects(0)
            .http_status_as_error(false)
            // The host lookup is a phase of its own in ureq, before connecting; it gets the same bound.
            .timeout_resolve(Some(Duration::from_secs(CONFIG.connect_timeout_seconds)))
            .timeout_connect(Some(Duration::from_secs(CONFIG.connect_timeout_seconds)))
            .timeout_per_read(Some(Duration::from_secs(CONFIG.read_timeout_seconds)))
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
            .build();
        Http {
            agent: config.into(),
        }
    }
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
/// step again replaces a file whose bytes went wrong. `progress` gets the bytes received so far.
pub fn download_file(
    http: &Http,
    file: &ModelFile,
    dir: &Path,
    progress: &mut dyn FnMut(u64),
) -> Result<(), NetError> {
    let target = dir.join(file.file());
    if fs::metadata(&target).is_ok_and(|m| m.is_file() && m.len() == file.size)
        && sha256_of(&target).is_ok_and(|sha256| sha256.eq_ignore_ascii_case(&file.sha256))
    {
        return Ok(());
    }
    let part = dir.join(format!("{}.part", file.file()));
    let result = fetch(http, file, &part, progress)
        .and_then(|()| fs::rename(&part, &target).map_err(io_error));
    if result.is_err() {
        let _ = fs::remove_file(&part);
    }
    result
}

/// Writes the checked body to `part`. The caller removes `part` on an error.
fn fetch(
    http: &Http,
    file: &ModelFile,
    part: &Path,
    progress: &mut dyn FnMut(u64),
) -> Result<(), NetError> {
    let body = get(http, file)?.into_body();
    if body.content_length().is_some_and(|n| n > file.size) {
        return Err(NetError::TooLong {
            file: file.file().to_string(),
        });
    }
    if let Some(dir) = part.parent() {
        fs::create_dir_all(dir).map_err(io_error)?;
    }
    // Creating truncates a .part left by an earlier attempt (R5).
    let mut out = File::create(part).map_err(io_error)?;
    // One byte past the manifest size tells a body without Content-Length that is too long from a wrong one.
    let mut body = body.into_reader().take(file.size + 1);
    let mut hasher = Sha256::new();
    let mut buf = vec![0; 64 * 1024];
    let mut received = 0;
    loop {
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
    let sha256 = hex(&hasher.finalize());
    if received != file.size || !sha256.eq_ignore_ascii_case(&file.sha256) {
        return Err(NetError::Checksum {
            file: file.file().to_string(),
        });
    }
    Ok(())
}

/// The sha256 of the file at `path`, read in pieces, in lowercase hex.
fn sha256_of(path: &Path) -> io::Result<String> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0; 64 * 1024];
    loop {
        match file.read(&mut buf)? {
            0 => return Ok(hex(&hasher.finalize())),
            n => hasher.update(&buf[..n]),
        }
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// The `200` answer for the file's URL, following at most `maxRedirects` redirects that `next_hop` allows.
fn get(http: &Http, file: &ModelFile) -> Result<Response<ureq::Body>, NetError> {
    let mut url = file.url.clone();
    let mut redirects = 0;
    loop {
        let response = http
            .agent
            .get(url.as_str())
            .call()
            .map_err(|e| NetError::Network(e.to_string()))?;
        let status = response.status();
        if !status.is_redirection() {
            return match status.as_u16() {
                200 => Ok(response),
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
    let files = set_files(set);
    let total = files.iter().map(|f| f.size).sum();
    let dir = models_dir.join(set);
    let mut done = 0;
    for file in files {
        download_file(http, file, &dir, &mut |n| progress(done + n, total))?;
        done += file.size;
        progress(done, total);
    }
    Ok(())
}

#[cfg(test)]
// spec: models R1 R2 R3 R4 R5 R6
mod tests {
    use super::{CONFIG, Http, NetError, download_file, host_allowed, next_hop};
    use crate::manifest::{ModelFile, manifest, set_files, set_installed};
    use std::fs;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::path::{Path, PathBuf};
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};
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
                loop {
                    let mut header = String::new();
                    if reader.read_line(&mut header).unwrap_or(0) == 0 || header == "\r\n" {
                        break;
                    }
                }
                count.fetch_add(1, Ordering::SeqCst);
                let _ = stream.write_all(&answer(&path));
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
        let (target, part) = (
            tmp.path().join("model.bin"),
            tmp.path().join("model.bin.part"),
        );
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
        assert!(!tmp.path().join("model.bin.part").exists());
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
        assert!(!tmp.path().join("model.bin.part").exists());
    }

    #[test]
    fn leftover_part_is_discarded() {
        let server = serve(|_| ok(b"abc"));
        let tmp = TempDir::new("leftover");
        fs::write(
            tmp.path().join("model.bin.part"),
            b"left by an earlier attempt",
        )
        .unwrap();
        let file = row(&format!("{}/model.bin", server.url), 3, ABC);
        download_file(&Http::loopback(), &file, tmp.path(), &mut |_| {}).unwrap();
        assert_eq!(fs::read(tmp.path().join("model.bin")).unwrap(), b"abc");
        assert!(!tmp.path().join("model.bin.part").exists());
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
        let response = super::get(&Http::new(), file).expect("the model host answers");
        assert_eq!(response.status().as_u16(), 200);
        println!("{} answered 200", file.url);
    }
}
