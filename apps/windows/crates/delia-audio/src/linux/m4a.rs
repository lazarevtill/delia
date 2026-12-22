// Spec: docs/specs/recording.md R47.
use crate::{SAMPLE_RATE, linux::media, mix::Tracks};
use std::io::{self, Write};
use std::path::Path;
use std::process::Stdio;

#[derive(Clone, Copy, Debug)]
pub struct Aac {
    pub sample_rate: u32,
    pub bytes_per_second: u32,
}

pub fn write_m4a(tracks: &Tracks, part: usize, out: &Path, aac: Aac) -> io::Result<u64> {
    // The child gets an already-created output handle, so it cannot follow or replace another file.
    let file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(out)?;
    let total = tracks.samples()?;
    let mut child = media::Process(
        media::command(&media::config().decoder)
            .args([
                "-nostdin",
                "-protocol_whitelist",
                "file,pipe",
                "-f",
                "s16le",
                "-ar",
                &SAMPLE_RATE.to_string(),
                "-ac",
                "1",
                "-i",
                "pipe:0",
                "-map",
                "0:a:0",
                "-c:a",
                "aac",
                "-ar",
                &aac.sample_rate.to_string(),
                "-b:a",
                &(u64::from(aac.bytes_per_second) * 8).to_string(),
                "-movflags",
                "frag_keyframe+empty_moov",
                "-f",
                "mp4",
                "pipe:1",
            ])
            .stdin(Stdio::piped())
            .stdout(Stdio::from(file.try_clone()?))
            .spawn()?,
    );
    let mut input = io::BufWriter::new(
        child
            .0
            .stdin
            .take()
            .ok_or_else(|| io::Error::other("encoder has no input"))?,
    );
    let part = part.max(1).min(media::config().buffer_frames);
    for offset in (0..total).step_by(part) {
        for sample in tracks.mixed(offset, part.min(total - offset))? {
            input.write_all(&sample.to_le_bytes())?;
        }
    }
    input.flush()?;
    drop(input);
    if !child.0.wait()?.success() {
        return Err(io::Error::other("audio encoder failed"));
    }
    file.sync_all()?;
    Ok(total as u64 * 1000 / u64::from(SAMPLE_RATE))
}

pub fn m4a_duration_ms(path: &Path) -> io::Result<u64> {
    media::probe(path)?
        .seconds
        .map(|s| (s * 1000.0).round() as u64)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "audio duration unavailable"))
}
