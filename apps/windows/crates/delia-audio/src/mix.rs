// Spec: docs/specs/playback.md
//! A call's two kept tracks heard as one (R1, R4): a WAV that is never written, whose bytes are made on demand from
//! the microphone's and the computer's sound, sample by sample on their one timeline, and a clip of it.

use crate::SAMPLE_RATE;
use crate::wav::{read_wav_range, wav_len, write_header};
use std::fs::File;
use std::io::{self, BufWriter, Write};
use std::path::Path;

const HEADER: u64 = 44;

/// The samples of a track; a track that is not there, as a source that never opened, is silence.
fn track_len(path: &Path) -> io::Result<usize> {
    match wav_len(path) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(0),
        other => other,
    }
}

/// The track's samples as they are stored: the reader's `i16 / 32768` taken back exactly.
fn track(path: &Path, offset: usize, len: usize) -> io::Result<Vec<i16>> {
    match read_wav_range(path, offset, len) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(Vec::new()),
        other => other.map(|s| {
            s.into_iter()
                .map(|x| (x * 32768.0).round() as i16)
                .collect()
        }),
    }
}

/// R1: how many samples the mixed call holds: the longer track's.
pub fn mixed_samples(mic: &Path, system: &Path) -> io::Result<usize> {
    Ok(track_len(mic)?.max(track_len(system)?))
}

/// R1: the mixed call's size as a WAV, its header and its samples.
pub fn mixed_len(mic: &Path, system: &Path) -> io::Result<u64> {
    Ok(HEADER + 2 * mixed_samples(mic, system)? as u64)
}

/// R1: `len` mixed samples from `offset`: each the sum of the two tracks' samples at that place, held within full
/// scale, a track that has ended adding silence.
pub fn mixed(mic: &Path, system: &Path, offset: usize, len: usize) -> io::Result<Vec<i16>> {
    let (a, b) = (track(mic, offset, len)?, track(system, offset, len)?);
    let n = a.len().max(b.len());
    Ok((0..n)
        .map(|i| {
            a.get(i)
                .unwrap_or(&0)
                .saturating_add(*b.get(i).unwrap_or(&0))
        })
        .collect())
}

/// R1: the bytes `[start, end]` of the mixed call as a WAV, its header first.
pub fn mixed_bytes(mic: &Path, system: &Path, start: u64, end: u64) -> io::Result<Vec<u8>> {
    let samples = mixed_samples(mic, system)?;
    let mut whole_header = Vec::with_capacity(HEADER as usize);
    write_header(
        &mut whole_header,
        u32::try_from(samples).unwrap_or(u32::MAX),
    )?;
    let mut out = Vec::with_capacity((end.saturating_sub(start) + 1) as usize);
    if start < HEADER {
        out.extend_from_slice(&whole_header[start as usize..(end + 1).min(HEADER) as usize]);
    }
    if end >= HEADER {
        // The samples the byte range touches, whole, then cut to its bytes.
        let from = start.max(HEADER) - HEADER;
        let to = end - HEADER;
        let (first, last) = (from / 2, to / 2);
        let pcm: Vec<u8> = mixed(mic, system, first as usize, (last - first + 1) as usize)?
            .into_iter()
            .flat_map(i16::to_le_bytes)
            .collect();
        let skip = (from - first * 2) as usize;
        let take = (to - from + 1) as usize;
        out.extend(pcm.iter().skip(skip).take(take));
    }
    Ok(out)
}

/// R4: writes the mixed call from `start_ms` to `end_ms` to `out` as a WAV of its own: to a file beside it first,
/// which then takes its place, so a write that fails leaves an earlier file at `out` as it was.
pub fn write_clip(
    mic: &Path,
    system: &Path,
    start_ms: u64,
    end_ms: u64,
    out: &Path,
) -> io::Result<()> {
    let at = |ms: u64| (ms * u64::from(SAMPLE_RATE) / 1000) as usize;
    let (first, last) = (at(start_ms), at(end_ms));
    let samples = mixed(mic, system, first, last.saturating_sub(first))?;
    let mut temp = out.as_os_str().to_os_string();
    temp.push(format!(".{}.tmp", std::process::id()));
    let temp = std::path::PathBuf::from(temp);
    let written = (|| {
        let file = File::create(&temp)?;
        let mut writer = BufWriter::new(&file);
        write_header(
            &mut writer,
            u32::try_from(samples.len()).unwrap_or(u32::MAX),
        )?;
        for s in &samples {
            writer.write_all(&s.to_le_bytes())?;
        }
        writer.flush()?;
        drop(writer);
        file.sync_all()?;
        drop(file);
        std::fs::rename(&temp, out)
    })();
    if written.is_err() {
        let _ = std::fs::remove_file(&temp);
    }
    written
}

#[cfg(test)]
mod tests {
    use super::{mixed_bytes, mixed_len, write_clip};
    use crate::wav::{WavWriter, read_wav};
    use std::path::PathBuf;

    fn wav(dir: &std::path::Path, name: &str, samples: &[f32]) -> PathBuf {
        let path = dir.join(name);
        let mut w = WavWriter::create(&path).unwrap();
        w.write(samples).unwrap();
        w.finish().unwrap();
        path
    }

    // spec: playback R1 R4
    #[test]
    fn the_two_tracks_are_heard_as_one_wav_made_on_demand_and_a_clip_of_it() {
        let dir = std::env::temp_dir().join(format!("delia-mix-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let mic = wav(&dir, "mic.wav", &[0.25, 0.25, 0.75, 0.0]);
        let system = wav(&dir, "system.wav", &[0.25, -0.25, 0.75]);
        // The longer track sets the length; the sum is held within full scale.
        assert_eq!(mixed_len(&mic, &system).unwrap(), 44 + 8);
        let whole = mixed_bytes(&mic, &system, 0, 51).unwrap();
        assert_eq!(&whole[..4], b"RIFF");
        assert_eq!(u32::from_le_bytes(whole[40..44].try_into().unwrap()), 8);
        let samples: Vec<i16> = whole[44..]
            .chunks(2)
            .map(|c| i16::from_le_bytes([c[0], c[1]]))
            .collect();
        // Each track stores 0.25 as 8191 and 0.75 as 24575.
        assert_eq!(samples, vec![16382, 0, 32767, 0]);
        // A range that starts and ends inside samples, and one across the header's end, give the same bytes.
        assert_eq!(mixed_bytes(&mic, &system, 45, 48).unwrap(), whole[45..=48]);
        assert_eq!(mixed_bytes(&mic, &system, 40, 47).unwrap(), whole[40..=47]);
        // A missing track is silence.
        let gone = dir.join("gone.wav");
        assert_eq!(mixed_len(&mic, &gone).unwrap(), 44 + 8);
        // A clip is a WAV of its own; an empty one reads back empty.
        let clip = dir.join("clip.wav");
        write_clip(&mic, &gone, 0, 0, &clip).unwrap();
        assert!(read_wav(&clip).unwrap().is_empty());
        let long = wav(&dir, "long.wav", &vec![0.5; 16_000]);
        write_clip(&long, &gone, 250, 500, &clip).unwrap();
        let cut = read_wav(&clip).unwrap();
        assert_eq!(cut.len(), 4000, "a quarter of a second");
        assert_eq!((cut[0] * 32768.0).round() as i16, 16383);
        let _ = std::fs::remove_dir_all(dir);
    }
}
