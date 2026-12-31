// Spec: docs/specs/playback.md
//! A call's two kept tracks heard as one (R1, R4): a WAV that is never written, whose bytes are made on demand from
//! the microphone's and the computer's sound, sample by sample on their one timeline, and a clip of it. The tracks
//! are opened once and read through their handles, so a sweep that deletes the files meanwhile takes nothing from a
//! read under way.

use crate::SAMPLE_RATE;
use crate::wav::write_header;
use std::fs::File;
use std::io::{self, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::Path;

const HEADER: u64 = 44;

/// R1: a call's two tracks, each open or not there, as a source that never opened.
pub struct Tracks {
    tracks: [Option<File>; 2],
}

impl Tracks {
    /// Opens the microphone's and the computer's track; one that is not there is silence.
    pub fn open(mic: &Path, system: &Path) -> io::Result<Tracks> {
        let open = |path: &Path| {
            // Only a regular file can be one of the call's tracks. In particular a
            // link at an unused source name must not add sound to a recording or clip.
            match path.symlink_metadata() {
                Ok(meta) if meta.is_file() => {}
                Ok(_) => return Ok(None),
                Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
                Err(e) => return Err(e),
            }
            match File::open(path) {
                Ok(file) => Ok(Some(file)),
                Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
                Err(e) => Err(e),
            }
        };
        Ok(Tracks {
            tracks: [open(mic)?, open(system)?],
        })
    }

    /// The samples of one track: to the end of its data, whatever its header says.
    fn len(file: &File) -> io::Result<usize> {
        Ok((file.metadata()?.len().saturating_sub(HEADER) / 2) as usize)
    }

    /// `len` samples of one track from `offset`, fewer where it ends sooner.
    fn read(mut file: &File, offset: usize, len: usize) -> io::Result<Vec<i16>> {
        let available = Tracks::len(file)?;
        let start = offset.min(available);
        let count = len.min(available - start);
        file.seek(SeekFrom::Start(HEADER + 2 * start as u64))?;
        let mut bytes = vec![0u8; count * 2];
        file.read_exact(&mut bytes)?;
        Ok(bytes
            .as_chunks::<2>()
            .0
            .iter()
            .map(|pair| i16::from_le_bytes(*pair))
            .collect())
    }

    /// R1: how many samples the mixed call holds: the longer track's.
    pub fn samples(&self) -> io::Result<usize> {
        let mut most = 0;
        for file in self.tracks.iter().flatten() {
            most = most.max(Tracks::len(file)?);
        }
        Ok(most)
    }

    /// R1: the mixed call's size as a WAV, its header and its samples.
    pub fn wav_len(&self) -> io::Result<u64> {
        Ok(HEADER + 2 * self.samples()? as u64)
    }

    /// R1: `len` mixed samples from `offset`: each the sum of the two tracks' samples at that place, held within full
    /// scale, a track that has ended adding silence.
    pub fn mixed(&self, offset: usize, len: usize) -> io::Result<Vec<i16>> {
        let mut out: Vec<i16> = Vec::new();
        for file in self.tracks.iter().flatten() {
            let samples = Tracks::read(file, offset, len)?;
            if out.len() < samples.len() {
                out.resize(samples.len(), 0);
            }
            for (o, s) in out.iter_mut().zip(samples) {
                *o = o.saturating_add(s);
            }
        }
        Ok(out)
    }

    /// R1: the bytes `[start, end]` of the mixed call as a WAV, its header first.
    pub fn wav_bytes(&self, start: u64, end: u64) -> io::Result<Vec<u8>> {
        let samples = self.samples()?;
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
            let pcm: Vec<u8> = self
                .mixed(first as usize, (last - first + 1) as usize)?
                .into_iter()
                .flat_map(i16::to_le_bytes)
                .collect();
            let skip = (from - first * 2) as usize;
            let take = (to - from + 1) as usize;
            out.extend(pcm.iter().skip(skip).take(take));
        }
        Ok(out)
    }

    /// R4: writes the mixed call from `start_ms` to `end_ms`, or to its end when that comes sooner, to `out` as a WAV
    /// of its own, mixed `part` samples at a time so a long clip is never held whole: to a file beside it first, which
    /// then takes its place, so a write that fails leaves an earlier file at `out` as it was.
    pub fn write_clip(
        &self,
        start_ms: u64,
        end_ms: u64,
        part: usize,
        out: &Path,
    ) -> io::Result<()> {
        let at = |ms: u64| (ms * u64::from(SAMPLE_RATE) / 1000) as usize;
        let last = at(end_ms).min(self.samples()?);
        let first = at(start_ms).min(last);
        // Each export its own beside-file, as two saves to one place can overlap.
        static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        let n = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let mut temp = out.as_os_str().to_os_string();
        temp.push(format!(".{}.{n}.tmp", std::process::id()));
        let temp = std::path::PathBuf::from(temp);
        let written = (|| {
            let file = File::create(&temp)?;
            let mut writer = BufWriter::new(&file);
            write_header(&mut writer, u32::try_from(last - first).unwrap_or(u32::MAX))?;
            let mut offset = first;
            while offset < last {
                let len = part.max(1).min(last - offset);
                for s in self.mixed(offset, len)? {
                    writer.write_all(&s.to_le_bytes())?;
                }
                offset += len;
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
}

#[cfg(test)]
mod tests {
    use super::{HEADER, Tracks};
    use crate::wav::write_header;
    use serde_json::Value;
    use std::path::{Path, PathBuf};

    /// A track of exactly these samples, or none.
    fn track(dir: &Path, name: &str, samples: &Value) -> PathBuf {
        let path = dir.join(name);
        if let Some(samples) = samples.as_array() {
            let mut bytes = Vec::new();
            write_header(&mut bytes, samples.len() as u32).unwrap();
            for s in samples {
                bytes.extend((s.as_i64().unwrap() as i16).to_le_bytes());
            }
            std::fs::write(&path, bytes).unwrap();
        }
        path
    }

    fn samples(bytes: &[u8]) -> Vec<i64> {
        bytes
            .chunks(2)
            .map(|c| i64::from(i16::from_le_bytes([c[0], c[1]])))
            .collect()
    }

    fn expected(case: &Value, key: &str) -> Vec<i64> {
        case[key]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_i64().unwrap())
            .collect()
    }

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("delia-mix-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    const FIXTURE: &str = include_str!("../../../../../shared/fixtures/playback/mix.json");

    // spec: playback R1
    #[test]
    fn the_two_tracks_are_heard_as_one_wav_made_on_demand() {
        let fixture: Value = serde_json::from_str(FIXTURE).unwrap();
        for (n, case) in fixture["mixes"].as_array().unwrap().iter().enumerate() {
            let dir = folder(&format!("mix-{n}"));
            let tracks = Tracks::open(
                &track(&dir, "mic.wav", &case["mic"]),
                &track(&dir, "system.wav", &case["system"]),
            )
            .unwrap();
            let mixed = expected(case, "mixed");
            let len = tracks.wav_len().unwrap();
            assert_eq!(len, HEADER + 2 * mixed.len() as u64, "{}", case["name"]);
            let whole = tracks.wav_bytes(0, len - 1).unwrap();
            assert_eq!(&whole[..4], b"RIFF");
            assert_eq!(samples(&whole[44..]), mixed, "{}", case["name"]);
            // A range that starts or ends inside a sample, or across the header's end, gives the same bytes.
            for (start, end) in [(45, len - 2), (40, len - 1)] {
                if start <= end {
                    assert_eq!(
                        tracks.wav_bytes(start, end).unwrap(),
                        whole[start as usize..=end as usize],
                        "{}",
                        case["name"]
                    );
                }
            }
            drop(tracks);
            let _ = std::fs::remove_dir_all(dir);
        }
    }

    // spec: playback R4
    #[test]
    fn a_clip_is_a_wav_of_its_own_written_part_by_part() {
        let fixture: Value = serde_json::from_str(FIXTURE).unwrap();
        for (n, case) in fixture["clips"].as_array().unwrap().iter().enumerate() {
            let dir = folder(&format!("clip-{n}"));
            let tracks = Tracks::open(
                &track(&dir, "mic.wav", &case["mic"]),
                &track(&dir, "system.wav", &case["system"]),
            )
            .unwrap();
            let (start, end) = (
                case["startMs"].as_u64().unwrap(),
                case["endMs"].as_u64().unwrap(),
            );
            // Parts of one sample, of a few, and of more than the clip give the same file.
            for part in [1, 3, 1000] {
                let clip = dir.join(format!("clip-{part}.wav"));
                tracks.write_clip(start, end, part, &clip).unwrap();
                let bytes = std::fs::read(&clip).unwrap();
                let data_bytes = u32::from_le_bytes(bytes[40..44].try_into().unwrap());
                let got = samples(&bytes[44..]);
                assert_eq!(
                    got,
                    expected(case, "samples"),
                    "{} in parts of {part}",
                    case["name"]
                );
                assert_eq!(data_bytes as usize, 2 * got.len(), "{}", case["name"]);
            }
            drop(tracks);
            let _ = std::fs::remove_dir_all(dir);
        }
    }

    // spec: playback R1
    #[cfg(unix)]
    #[test]
    fn a_link_named_like_a_second_track_adds_no_audio() {
        let dir = folder("track-link");
        let mic = track(&dir, "mic.wav", &serde_json::json!([1, 2, 3]));
        let other = track(&dir, "copy.wav", &serde_json::json!([10, 20, 30]));
        let link = dir.join("system.wav");
        std::os::unix::fs::symlink(other, &link).unwrap();
        let tracks = Tracks::open(&mic, &link).unwrap();
        assert_eq!(tracks.mixed(0, 3).unwrap(), [1, 2, 3]);
        let _ = std::fs::remove_dir_all(dir);
    }

    // spec: playback R1
    #[test]
    fn tracks_deleted_after_they_were_opened_are_still_read_whole() {
        let dir = folder("deleted");
        let mic = track(&dir, "mic.wav", &serde_json::json!([1, 2, 3]));
        let tracks = Tracks::open(&mic, &dir.join("system.wav")).unwrap();
        let whole = tracks.wav_bytes(0, 49).unwrap();
        std::fs::remove_file(&mic).unwrap();
        assert_eq!(tracks.wav_bytes(0, 49).unwrap(), whole);
        drop(tracks);
        let _ = std::fs::remove_dir_all(dir);
    }
}
