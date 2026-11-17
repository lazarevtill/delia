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
        let open = |path: &Path| match File::open(path) {
            Ok(file) => Ok(Some(file)),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(e),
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

    /// R4: writes the mixed call from `start_ms` to `end_ms` to `out` as a WAV of its own: to a file beside it
    /// first, which then takes its place, so a write that fails leaves an earlier file at `out` as it was.
    pub fn write_clip(&self, start_ms: u64, end_ms: u64, out: &Path) -> io::Result<()> {
        let at = |ms: u64| (ms * u64::from(SAMPLE_RATE) / 1000) as usize;
        let (first, last) = (at(start_ms), at(end_ms));
        let samples = self.mixed(first, last.saturating_sub(first))?;
        // Each export its own beside-file, as two saves to one place can overlap.
        static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        let n = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let mut temp = out.as_os_str().to_os_string();
        temp.push(format!(".{}.{n}.tmp", std::process::id()));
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
}

#[cfg(test)]
mod tests {
    use super::Tracks;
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
        let tracks = Tracks::open(&mic, &system).unwrap();
        // The longer track sets the length; the sum is held within full scale.
        assert_eq!(tracks.wav_len().unwrap(), 44 + 8);
        let whole = tracks.wav_bytes(0, 51).unwrap();
        assert_eq!(&whole[..4], b"RIFF");
        assert_eq!(u32::from_le_bytes(whole[40..44].try_into().unwrap()), 8);
        let samples: Vec<i16> = whole[44..]
            .chunks(2)
            .map(|c| i16::from_le_bytes([c[0], c[1]]))
            .collect();
        // Each track stores 0.25 as 8191 and 0.75 as 24575.
        assert_eq!(samples, vec![16382, 0, 32767, 0]);
        // A range that starts and ends inside samples, and one across the header's end, give the same bytes.
        assert_eq!(tracks.wav_bytes(45, 48).unwrap(), whole[45..=48]);
        assert_eq!(tracks.wav_bytes(40, 47).unwrap(), whole[40..=47]);
        // Files deleted after they were opened are still read whole through their handles.
        std::fs::remove_file(&mic).unwrap();
        assert_eq!(tracks.wav_bytes(0, 51).unwrap(), whole);
        // A missing track is silence.
        let gone = dir.join("gone.wav");
        let alone = Tracks::open(&system, &gone).unwrap();
        assert_eq!(alone.wav_len().unwrap(), 44 + 6);
        // A clip is a WAV of its own; an empty one reads back empty.
        let clip = dir.join("clip.wav");
        alone.write_clip(0, 0, &clip).unwrap();
        assert!(read_wav(&clip).unwrap().is_empty());
        let long = wav(&dir, "long.wav", &vec![0.5; 16_000]);
        Tracks::open(&long, &gone)
            .unwrap()
            .write_clip(250, 500, &clip)
            .unwrap();
        let cut = read_wav(&clip).unwrap();
        assert_eq!(cut.len(), 4000, "a quarter of a second");
        assert_eq!((cut[0] * 32768.0).round() as i16, 16383);
        drop(tracks);
        let _ = std::fs::remove_dir_all(dir);
    }
}
