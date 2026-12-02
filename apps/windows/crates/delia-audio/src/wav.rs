// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/audio.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The 16 kHz mono 16-bit WAV files a recording is kept in until its note is saved (R13, R14).

use crate::SAMPLE_RATE;
use std::fs::File;
use std::io::{self, BufReader, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::Path;

/// A 16 kHz mono 16-bit WAV written as the samples come in.
pub struct WavWriter {
    out: BufWriter<File>,
    samples: u32,
}

impl WavWriter {
    /// A new WAV at `path` whose header is on the disk at once, so a kill before the first samples leaves an empty
    /// recording that reads back, not a file too short to be a WAV (R14).
    pub fn create(path: &Path) -> io::Result<WavWriter> {
        let mut out = BufWriter::new(File::create(path)?);
        write_header(&mut out, 0)?;
        out.flush()?;
        Ok(WavWriter { out, samples: 0 })
    }

    pub fn write(&mut self, samples: &[f32]) -> io::Result<()> {
        for &s in samples {
            let v = (s.clamp(-1.0, 1.0) * 32767.0) as i16;
            self.out.write_all(&v.to_le_bytes())?;
        }
        let too_long = || io::Error::other("recording too long");
        self.samples = u32::try_from(samples.len())
            .ok()
            .and_then(|n| self.samples.checked_add(n))
            .filter(|n| *n <= (u32::MAX - 36) / 2)
            .ok_or_else(too_long)?;
        Ok(())
    }

    /// Hands what is buffered to the OS, so a crash of the process keeps it; a power cut still needs `finish`.
    pub fn flush(&mut self) -> io::Result<()> {
        self.out.flush()
    }

    /// How many samples were written.
    pub fn written(&self) -> usize {
        self.samples as usize
    }

    /// After a failed write: the file is cut back to the samples counted as written, and writing goes on from
    /// there. Bytes the failed write left half-written or buffered are dropped, and counted samples that never
    /// reached the disk read back as silence, so every sample stays whole and on its place in the timeline.
    pub fn recover(&mut self) -> io::Result<()> {
        let file = self.out.get_ref().try_clone()?;
        let end = 44 + 2 * u64::from(self.samples);
        file.set_len(end)?;
        let mut fresh = BufWriter::new(file);
        fresh.seek(SeekFrom::Start(end))?;
        let failed = std::mem::replace(&mut self.out, fresh);
        // Taken apart rather than dropped: a dropped writer would try to flush its buffer once more.
        drop(failed.into_parts());
        Ok(())
    }

    /// Cuts the WAV back to its first `len` samples, when it holds more.
    pub fn truncate(&mut self, len: usize) -> io::Result<()> {
        if len < self.written() {
            self.out.flush()?;
            self.samples = u32::try_from(len).expect("under the written count");
            self.recover()?;
        }
        Ok(())
    }

    /// Writes the sizes into the header and closes the file, on the disk and not only in the OS cache, so a power
    /// cut right after Stop keeps the call's end.
    pub fn finish(mut self) -> io::Result<()> {
        self.out.flush()?;
        let mut file = self.out.into_inner().map_err(|e| e.into_error())?;
        file.seek(SeekFrom::Start(0))?;
        write_header(&mut file, self.samples)?;
        file.sync_all()
    }
}

pub(crate) fn write_header(out: &mut impl Write, samples: u32) -> io::Result<()> {
    let data = samples.saturating_mul(2);
    out.write_all(b"RIFF")?;
    out.write_all(&36u32.saturating_add(data).to_le_bytes())?;
    out.write_all(b"WAVEfmt ")?;
    out.write_all(&16u32.to_le_bytes())?;
    out.write_all(&1u16.to_le_bytes())?; // PCM
    out.write_all(&1u16.to_le_bytes())?; // mono
    out.write_all(&SAMPLE_RATE.to_le_bytes())?;
    out.write_all(&(SAMPLE_RATE * 2).to_le_bytes())?;
    out.write_all(&2u16.to_le_bytes())?;
    out.write_all(&16u16.to_le_bytes())?;
    out.write_all(b"data")?;
    out.write_all(&data.to_le_bytes())
}

/// Reads a WAV written by `WavWriter`. A file cut short by a crash is read to the end of its data, whatever the
/// header says (R14). Decoded as it is read, so a long call never holds its bytes and its samples at once.
pub fn read_wav(path: &Path) -> io::Result<Vec<f32>> {
    read_wav_range(path, 0, usize::MAX)
}

/// Reads `len` samples from sample `offset` of a WAV written by `WavWriter`, fewer where the data ends sooner, as
/// `read_wav` reads the whole: to the end of the data, whatever the header says (R14).
pub fn read_wav_range(path: &Path, offset: usize, len: usize) -> io::Result<Vec<f32>> {
    let (mut file, available) = open_wav(path)?;
    let start = offset.min(available);
    let count = len.min(available - start);
    file.seek(SeekFrom::Start(44 + 2 * start as u64))?;
    // Sized up front: growing the vector would briefly need half again as much.
    let mut samples = Vec::with_capacity(count);
    let mut pair = [0u8; 2];
    while samples.len() < count {
        match file.read_exact(&mut pair) {
            Ok(()) => samples.push(i16::from_le_bytes(pair) as f32 / 32768.0),
            Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => break,
            Err(e) => return Err(e),
        }
    }
    Ok(samples)
}

/// How many samples a WAV written by `WavWriter` holds: to the end of its data, whatever the header says (R14).
pub fn wav_len(path: &Path) -> io::Result<usize> {
    open_wav(path).map(|(_, samples)| samples)
}

/// R47: how many samples a WAV holds, as `wav_len` counts them, only when its header is the one `WavWriter` writes, 16 kHz
/// mono 16-bit PCM, whatever its two lengths say, as a crash leaves them (R14): a recording's own.
pub fn own_wav_len(path: &Path) -> io::Result<usize> {
    let samples = wav_len(path)?;
    let mut header = [0u8; 44];
    File::open(path)?.read_exact(&mut header)?;
    let mut own = Vec::with_capacity(44);
    write_header(&mut own, 0)?;
    // The lengths are at 4 and at 40, past the rest.
    if header[8..40] != own[8..40] {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "not a recording's WAV",
        ));
    }
    Ok(samples)
}

/// The WAV at `path` past its header, and how many whole samples follow.
fn open_wav(path: &Path) -> io::Result<(BufReader<File>, usize)> {
    let file = File::open(path)?;
    let size = file.metadata()?.len();
    let mut file = BufReader::new(file);
    let mut header = [0u8; 44];
    if size >= 44 {
        file.read_exact(&mut header)?;
    }
    if size < 44 || &header[0..4] != b"RIFF" {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "not a WAV file"));
    }
    Ok((file, usize::try_from((size - 44) / 2).unwrap_or(usize::MAX)))
}

#[cfg(test)]
pub(crate) fn temp_path(name: &str) -> std::path::PathBuf {
    use std::sync::atomic::{AtomicU32, Ordering};
    static NEXT: AtomicU32 = AtomicU32::new(0);
    std::env::temp_dir().join(format!(
        "delia-audio-{}-{}-{name}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ))
}

#[cfg(test)]
mod tests {
    use super::{WavWriter, own_wav_len, read_wav, read_wav_range, temp_path, wav_len};
    use std::io::{ErrorKind, Write};

    #[test]
    fn a_wav_reads_back_what_was_written() {
        let path = temp_path("back.wav");
        let mut w = WavWriter::create(&path).unwrap();
        w.write(&[0.0, 0.5, -0.5, 1.0]).unwrap();
        w.finish().unwrap();
        let back = read_wav(&path).unwrap();
        assert_eq!(back.len(), 4);
        assert!((back[1] - 0.5).abs() < 1e-3 && (back[2] + 0.5).abs() < 1e-3);
        let bytes = std::fs::read(&path).unwrap();
        assert_eq!(&bytes[..4], b"RIFF");
        assert_eq!(
            u32::from_le_bytes([bytes[24], bytes[25], bytes[26], bytes[27]]),
            16_000
        );
        assert_eq!(
            u32::from_le_bytes([bytes[40], bytes[41], bytes[42], bytes[43]]),
            8
        );
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R47
    #[test]
    fn a_wav_is_a_recordings_own_only_under_the_header_delia_writes_whatever_its_lengths_say() {
        let path = temp_path("own.wav");
        let mut w = WavWriter::create(&path).unwrap();
        w.write(&[0.25; 3]).unwrap();
        drop(w); // never finished: its lengths still say no data (R14)
        assert_eq!(own_wav_len(&path).unwrap(), 3);
        // The same bytes under a 48 kHz stereo header.
        let mut bytes = std::fs::read(&path).unwrap();
        bytes[22..24].copy_from_slice(&2u16.to_le_bytes());
        bytes[24..28].copy_from_slice(&48_000u32.to_le_bytes());
        std::fs::write(&path, &bytes).unwrap();
        assert_eq!(wav_len(&path).unwrap(), 3);
        assert_eq!(
            own_wav_len(&path).unwrap_err().kind(),
            ErrorKind::InvalidData
        );
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R14
    #[test]
    fn a_wav_cut_short_by_a_crash_reads_to_the_end_of_the_file() {
        let path = temp_path("crash.wav");
        let mut w = WavWriter::create(&path).unwrap();
        w.write(&[0.25; 3]).unwrap();
        drop(w); // never finished: the header still says no data
        let mut file = std::fs::OpenOptions::new()
            .append(true)
            .open(&path)
            .unwrap();
        file.write_all(&[0x7f]).unwrap(); // half a sample
        drop(file);
        let back = read_wav(&path).unwrap();
        assert_eq!(back.len(), 3);
        assert!(back.iter().all(|s| (s - 0.25).abs() < 1e-3));
        std::fs::write(&path, b"RIFF").unwrap();
        assert_eq!(read_wav(&path).unwrap_err().kind(), ErrorKind::InvalidData);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R14
    #[test]
    fn a_wav_killed_right_after_it_was_created_reads_as_empty() {
        let path = temp_path("killed-at-create.wav");
        let writer = WavWriter::create(&path).unwrap();
        // A kill runs no destructor: nothing still buffered reaches the disk.
        std::mem::forget(writer);
        assert_eq!(read_wav(&path).unwrap(), Vec::<f32>::new());
        assert_eq!(wav_len(&path).unwrap(), 0);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn a_range_reads_those_samples_and_stops_at_the_end_of_the_data() {
        let path = temp_path("range.wav");
        let mut w = WavWriter::create(&path).unwrap();
        let written: Vec<f32> = (0..10).map(|i| i as f32 / 16.0).collect();
        w.write(&written).unwrap();
        w.finish().unwrap();
        let whole = read_wav(&path).unwrap();
        assert_eq!(wav_len(&path).unwrap(), 10);
        assert_eq!(read_wav_range(&path, 3, 4).unwrap(), whole[3..7]);
        assert_eq!(
            read_wav_range(&path, 8, 5).unwrap(),
            whole[8..],
            "fewer at the end"
        );
        assert!(
            read_wav_range(&path, 12, 5).unwrap().is_empty(),
            "past the end"
        );
        std::fs::remove_file(path).unwrap();
    }
}
