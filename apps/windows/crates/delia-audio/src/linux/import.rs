// Spec: docs/specs/import.md R3 R4.
//! The first audio stream, decoded locally and written in bounded chunks.
use crate::{SAMPLE_RATE, WavWriter, linux::media};
use std::io::{self, Read};
use std::path::Path;
use std::process::Stdio;

#[derive(Debug)]
pub enum ImportError {
    Unavailable,
    NoAudio,
    Protected,
    Unreadable(String),
    Disk,
    Write(io::Error),
}
impl From<io::Error> for ImportError {
    fn from(e: io::Error) -> Self {
        Self::Write(e)
    }
}

pub fn import_file(
    file: &Path,
    out: &Path,
    free_bytes: u64,
    max_rate: u32,
) -> Result<u64, ImportError> {
    let file = std::fs::canonicalize(file).map_err(|_| ImportError::Unreadable("file".into()))?;
    let audio = media::probe(&file).map_err(|e| match e.kind() {
        io::ErrorKind::NotFound if e.to_string() == "no audio stream" => ImportError::NoAudio,
        io::ErrorKind::NotFound => ImportError::Unavailable,
        _ => ImportError::Unreadable("probe".into()),
    })?;
    if audio.rate > max_rate {
        return Err(ImportError::Unreadable("sample-rate".into()));
    }
    if free_bytes < 44
        || audio
            .seconds
            .is_some_and(|s| s * f64::from(SAMPLE_RATE) * 2.0 + 44.0 > free_bytes as f64)
    {
        return Err(ImportError::Disk);
    }
    // Equal channel weights preserve the existing mono rule. async fills timestamp gaps locally.
    let mix = (0..audio.channels)
        .map(|n| format!("{}*c{n}", 1.0 / audio.channels as f64))
        .collect::<Vec<_>>()
        .join("+");
    let filter = format!("pan=mono|c0={mix},aresample={SAMPLE_RATE}:async=1:first_pts=0");
    let mut child = media::Process(
        media::command(&media::config().decoder)
            .args(["-nostdin", "-protocol_whitelist", "file,pipe", "-i"])
            .arg(file)
            .args([
                "-map",
                "0:a:0",
                "-vn",
                "-af",
                &filter,
                "-f",
                "f32le",
                "-acodec",
                "pcm_f32le",
                "pipe:1",
            ])
            .stdout(Stdio::piped())
            .spawn()
            .map_err(|e| {
                if e.kind() == io::ErrorKind::NotFound {
                    ImportError::Unavailable
                } else {
                    ImportError::Unreadable("decoder".into())
                }
            })?,
    );
    let mut stdout = child
        .0
        .stdout
        .take()
        .ok_or_else(|| ImportError::Unreadable("pipe".into()))?;
    let mut writer = WavWriter::create(out)?;
    let mut bytes = vec![0u8; media::config().buffer_frames * 4];
    let mut pending = 0;
    loop {
        let n = stdout
            .read(&mut bytes[pending..])
            .map_err(|_| ImportError::Unreadable("decoder-read".into()))?;
        if n == 0 {
            break;
        }
        let end = pending + n;
        let whole = end / 4 * 4;
        if 44 + (writer.written() as u64 + (whole / 4) as u64) * 2 > free_bytes {
            return Err(ImportError::Disk);
        }
        let samples: Vec<f32> = bytes[..whole]
            .as_chunks::<4>()
            .0
            .iter()
            .map(|v| f32::from_le_bytes(*v))
            .collect();
        if samples.iter().any(|s| !s.is_finite()) {
            return Err(ImportError::Unreadable("non-finite-sample".into()));
        }
        writer.write(&samples)?;
        bytes.copy_within(whole..end, 0);
        pending = end - whole;
    }
    if pending != 0 || !child.0.wait()?.success() {
        return Err(ImportError::Unreadable("decoder-exit".into()));
    }
    let ms = writer.written() as u64 * 1000 / u64::from(SAMPLE_RATE);
    writer.finish()?;
    Ok(ms)
}
