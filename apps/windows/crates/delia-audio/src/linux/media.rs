//! Local media processes. Arguments never pass through a shell and network protocols are refused.
use serde::Deserialize;
use std::io::{self, Read};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::{LazyLock, mpsc};
use std::time::Duration;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Media {
    pub decoder: String,
    pub probe: String,
    pub buffer_frames: usize,
    pub probe_bytes: u64,
    pub probe_seconds: u64,
    pub max_channels: usize,
}
#[derive(Deserialize)]
struct Config {
    media: Media,
}
pub(crate) fn config() -> &'static Media {
    static CONFIG: LazyLock<Config> = LazyLock::new(|| {
        serde_json::from_str(include_str!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../../shared/config/linux.json"
        )))
        .expect("checked Linux configuration")
    });
    &CONFIG.media
}

pub(crate) fn command(program: &str) -> Command {
    let mut command = Command::new(program);
    command.stdin(Stdio::null()).stderr(Stdio::null());
    command.args(["-hide_banner", "-loglevel", "error"]);
    command
}

/// Always reap the process, including failures while reading/writing a pipe.
pub(crate) struct Process(pub Child);
impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[derive(Debug)]
pub(crate) struct Audio {
    pub rate: u32,
    pub channels: usize,
    pub seconds: Option<f64>,
}

pub(crate) fn probe(file: &Path) -> io::Result<Audio> {
    let file = std::fs::canonicalize(file)?;
    let mut child = Process(
        command(&config().probe)
            .args([
                "-protocol_whitelist",
                "file,pipe",
                "-select_streams",
                "a:0",
                "-show_entries",
                "stream=sample_rate,channels,duration:format=duration",
                "-of",
                "json",
            ])
            .arg(file)
            .stdout(Stdio::piped())
            .spawn()?,
    );
    let stdout = child
        .0
        .stdout
        .take()
        .ok_or_else(|| io::Error::other("media probe has no output"))?;
    let (send, receive) = mpsc::channel();
    let reader = std::thread::spawn(move || {
        let mut bytes = Vec::new();
        let result = stdout
            .take(config().probe_bytes + 1)
            .read_to_end(&mut bytes)
            .map(|_| bytes);
        let _ = send.send(result);
    });
    let result = receive.recv_timeout(Duration::from_secs(config().probe_seconds));
    if result.is_err() {
        let _ = child.0.kill();
    }
    let _ = reader.join();
    let bytes =
        result.map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "media probe timed out"))??;
    if bytes.len() as u64 > config().probe_bytes || !child.0.wait()?.success() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "media probe failed",
        ));
    }
    parse_probe(&bytes)
}

fn parse_probe(bytes: &[u8]) -> io::Result<Audio> {
    let value: serde_json::Value = serde_json::from_slice(bytes)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "invalid media description"))?;
    let stream = value["streams"]
        .as_array()
        .and_then(|s| s.first())
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "no audio stream"))?;
    let rate = stream["sample_rate"]
        .as_str()
        .and_then(|v| v.parse::<u32>().ok())
        .filter(|&v| v > 0)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "invalid sample rate"))?;
    let channels = stream["channels"]
        .as_u64()
        .and_then(|n| usize::try_from(n).ok())
        .filter(|&n| n > 0 && n <= config().max_channels)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "invalid channel count"))?;
    let seconds = stream["duration"]
        .as_str()
        .or_else(|| value["format"]["duration"].as_str())
        .and_then(|s| s.parse::<f64>().ok())
        .filter(|s| s.is_finite() && *s >= 0.0);
    Ok(Audio {
        rate,
        channels,
        seconds,
    })
}

#[cfg(test)]
mod tests {
    use super::parse_probe;
    // spec: import R3 R4
    #[test]
    fn metadata_requires_an_audio_stream_and_bounded_channels() {
        assert!(parse_probe(br#"{"streams":[]}"#).is_err());
        assert!(parse_probe(br#"{"streams":[{"sample_rate":"0","channels":2}]}"#).is_err());
        assert!(parse_probe(br#"{"streams":[{"sample_rate":"48000","channels":999}]}"#).is_err());
        let audio =
            parse_probe(br#"{"streams":[{"sample_rate":"48000","channels":2,"duration":"NaN"}]}"#)
                .unwrap();
        assert_eq!(audio.rate, 48000);
        assert_eq!(audio.channels, 2);
        assert_eq!(audio.seconds, None);
    }
}
