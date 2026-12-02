// Spec: docs/specs/recording.md
//! A call's two kept tracks mixed into one AAC track in an `.m4a` (recording R47), by Media Foundation's sink writer,
//! and the length such a file says it holds, as Media Foundation reads it back.

use crate::import::Started;
use crate::mix::Tracks;
use crate::{Resampler, SAMPLE_RATE};
use std::io;
use std::path::{Path, PathBuf};
use windows::Win32::Media::MediaFoundation::{
    IMFMediaType, MF_MT_AUDIO_AVG_BYTES_PER_SECOND, MF_MT_AUDIO_BITS_PER_SAMPLE,
    MF_MT_AUDIO_BLOCK_ALIGNMENT, MF_MT_AUDIO_NUM_CHANNELS, MF_MT_AUDIO_SAMPLES_PER_SECOND,
    MF_MT_MAJOR_TYPE, MF_MT_SUBTYPE, MF_PD_DURATION, MF_SOURCE_READER_MEDIASOURCE,
    MFAudioFormat_AAC, MFAudioFormat_PCM, MFMediaType_Audio,
};

/// R47: the AAC a copy is written as: its rate, one the encoder takes, and its bytes a second.
#[derive(Clone, Copy, Debug)]
pub struct Aac {
    pub sample_rate: u32,
    pub bytes_per_second: u32,
}

/// Media Foundation's failure as an I/O error carrying its code as the OS error, which the log keeps.
fn failed(e: windows::core::Error) -> io::Error {
    io::Error::from_raw_os_error(e.code().0)
}

fn started() -> io::Result<Started> {
    Started::enter().map_err(|e| io::Error::other(format!("{e:?}")))
}

/// One channel of 16-bit samples at `rate`, as PCM or as `aac`.
fn audio_type(
    started: &Started,
    rate: u32,
    aac: Option<u32>,
) -> windows::core::Result<IMFMediaType> {
    let kind = started.media_type()?;
    unsafe {
        kind.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Audio)?;
        kind.SetUINT32(&MF_MT_AUDIO_BITS_PER_SAMPLE, 16)?;
        kind.SetUINT32(&MF_MT_AUDIO_SAMPLES_PER_SECOND, rate)?;
        kind.SetUINT32(&MF_MT_AUDIO_NUM_CHANNELS, 1)?;
        match aac {
            Some(bytes) => {
                kind.SetGUID(&MF_MT_SUBTYPE, &MFAudioFormat_AAC)?;
                kind.SetUINT32(&MF_MT_AUDIO_AVG_BYTES_PER_SECOND, bytes)?;
            }
            None => {
                kind.SetGUID(&MF_MT_SUBTYPE, &MFAudioFormat_PCM)?;
                kind.SetUINT32(&MF_MT_AUDIO_BLOCK_ALIGNMENT, 2)?;
                kind.SetUINT32(&MF_MT_AUDIO_AVG_BYTES_PER_SECOND, rate * 2)?;
            }
        }
    }
    Ok(kind)
}

/// R47: `path` in its extended-length form, as Media Foundation opens a path longer than Windows' short paths only so;
/// its folder must exist.
fn extended(path: &Path) -> io::Result<PathBuf> {
    let name = path
        .file_name()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "not a file's path"))?;
    let folder = path
        .parent()
        .filter(|folder| !folder.as_os_str().is_empty());
    Ok(std::fs::canonicalize(folder.unwrap_or(Path::new(".")))?.join(name))
}

/// R47: writes the whole mix of `tracks` (playback R1), to the end of the longer, as `aac` into a new `.m4a` at
/// `out`, mixed `part` samples at a time so a long call is never held whole, at `aac`'s rate, and returns how many ms
/// of the call it holds. The file is the sink writer's own; the caller removes it when this fails.
pub fn write_m4a(tracks: &Tracks, part: usize, out: &Path, aac: Aac) -> io::Result<u64> {
    let total = tracks.samples()?;
    let started = started()?;
    let writer = started.sink_writer(&extended(out)?).map_err(failed)?;
    let mut resampler =
        (aac.sample_rate != SAMPLE_RATE).then(|| Resampler::between(SAMPLE_RATE, aac.sample_rate));
    // The rate's samples the call holds, which the resampler's last ones are cut to.
    let wanted = (total as u64 * u64::from(aac.sample_rate) / u64::from(SAMPLE_RATE)) as usize;
    let mut written = 0usize;
    let at_100ns = |n: usize| (n as u64 * 10_000_000 / u64::from(aac.sample_rate)) as i64;
    let write = |samples: &[i16], written: &mut usize| -> windows::core::Result<()> {
        let take = samples.len().min(wanted - *written);
        // A media buffer's length is 32-bit: the samples go in buffers of at most 2 MB.
        for chunk in samples[..take].chunks(1 << 20) {
            let bytes = (chunk.len() * 2) as u32;
            let buffer = started.memory_buffer(bytes)?;
            unsafe {
                let mut at = std::ptr::null_mut();
                buffer.Lock(&mut at, None, None)?;
                std::ptr::copy_nonoverlapping(chunk.as_ptr().cast::<u8>(), at, chunk.len() * 2);
                buffer.Unlock()?;
                buffer.SetCurrentLength(bytes)?;
                let sample = started.sample()?;
                sample.AddBuffer(&buffer)?;
                sample.SetSampleTime(at_100ns(*written))?;
                sample.SetSampleDuration(at_100ns(*written + chunk.len()) - at_100ns(*written))?;
                writer.WriteSample(0, &sample)?;
            }
            *written += chunk.len();
        }
        Ok(())
    };
    unsafe {
        let stream = writer
            .AddStream(
                &audio_type(&started, aac.sample_rate, Some(aac.bytes_per_second))
                    .map_err(failed)?,
            )
            .map_err(failed)?;
        debug_assert_eq!(stream, 0);
        writer
            .SetInputMediaType(
                stream,
                &audio_type(&started, aac.sample_rate, None).map_err(failed)?,
                None,
            )
            .map_err(failed)?;
        writer.BeginWriting().map_err(failed)?;
    }
    let mut offset = 0;
    let mut floats = Vec::new();
    while offset < total {
        let len = part.max(1).min(total - offset);
        let mixed = tracks.mixed(offset, len)?;
        match &mut resampler {
            None => write(&mixed, &mut written).map_err(failed)?,
            Some(resampler) => {
                floats.clear();
                let input: Vec<f32> = mixed.iter().map(|&s| f32::from(s) / 32768.0).collect();
                resampler.process(&input, &mut floats);
                write(&to_i16(&floats), &mut written).map_err(failed)?;
            }
        }
        offset += len;
    }
    // The resampler holds its last samples until more come: silence brings them out, cut to the call's length.
    if let Some(resampler) = &mut resampler {
        floats.clear();
        resampler.process(&[0.0; 256], &mut floats);
        write(&to_i16(&floats), &mut written).map_err(failed)?;
    }
    unsafe { writer.Finalize() }.map_err(failed)?;
    Ok(written as u64 * 1000 / u64::from(aac.sample_rate))
}

fn to_i16(samples: &[f32]) -> Vec<i16> {
    samples
        .iter()
        .map(|&s| (s * 32768.0).round().clamp(-32768.0, 32767.0) as i16)
        .collect()
}

/// R47: how many ms the `.m4a` at `path` says it holds, as Media Foundation reads it; an error when it cannot read it.
pub fn m4a_duration_ms(path: &Path) -> io::Result<u64> {
    let started = started()?;
    let reader = started.file_reader(&extended(path)?).map_err(failed)?;
    let value = unsafe {
        reader.GetPresentationAttribute(MF_SOURCE_READER_MEDIASOURCE.0 as u32, &MF_PD_DURATION)
    }
    .map_err(failed)?;
    // MF_PD_DURATION is in 100 ns units.
    u64::try_from(&value)
        .map(|units| units / 10_000)
        .map_err(failed)
}

#[cfg(test)]
mod tests {
    use super::{Aac, failed, m4a_duration_ms, write_m4a};
    use crate::mix::Tracks;
    use crate::wav::write_header;
    use std::path::{Path, PathBuf};

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("delia-m4a-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// A 16 kHz track of a tone at `freq` for `seconds`.
    fn tone(dir: &Path, name: &str, freq: f64, seconds: f64) -> PathBuf {
        let samples: Vec<i16> = crate::resample::tone(freq, crate::SAMPLE_RATE, seconds)
            .into_iter()
            .map(|s| (s * 16000.0) as i16)
            .collect();
        let mut bytes = Vec::new();
        write_header(&mut bytes, samples.len() as u32).unwrap();
        for s in samples {
            bytes.extend(s.to_le_bytes());
        }
        let path = dir.join(name);
        std::fs::write(&path, bytes).unwrap();
        path
    }

    // spec: recording R47
    #[test]
    fn media_foundations_failure_keeps_its_code_for_the_log() {
        // MF_E_INVALIDMEDIATYPE.
        let code = 0xC00D_36B4_u32 as i32;
        let e = failed(windows::core::Error::from_hresult(windows::core::HRESULT(
            code,
        )));
        assert_eq!(e.raw_os_error(), Some(code));
    }

    // spec: recording R47
    #[test]
    fn a_call_is_written_as_one_aac_track_as_long_as_the_longer_and_reads_back_as_long() {
        let dir = folder("whole");
        // The call's sound ends later than the microphone, so the copy is as long as it.
        let tracks = Tracks::open(
            &tone(&dir, "mic.wav", 440.0, 2.0),
            &tone(&dir, "system.wav", 660.0, 3.5),
        )
        .unwrap();
        // The config's rate, one the encoder takes.
        let copy = &crate::config().copy;
        let aac = Aac {
            sample_rate: copy.sample_rate,
            bytes_per_second: copy.aac_bytes_per_second,
        };
        let out = dir.join("copy.m4a");
        // Parts of a fraction of a second and of more than the call give the same length.
        for part in [1000, 1_000_000] {
            let _ = std::fs::remove_file(&out);
            assert_eq!(write_m4a(&tracks, part, &out, aac).unwrap(), 3500);
            let said = m4a_duration_ms(&out).unwrap();
            assert!(said.abs_diff(3500) <= 100, "{said} ms");
            // Its sound is the call's: decoded again it is as long, and not silence.
            let back = dir.join("back.wav");
            let ms = crate::import_file(&out, &back, u64::MAX, 192_000).unwrap();
            assert!(ms.abs_diff(3500) <= 1000, "{ms}");
            let samples = crate::read_wav(&back).unwrap();
            assert!(samples.iter().any(|s| s.abs() > 0.1));
        }
        drop(tracks);
        let _ = std::fs::remove_dir_all(dir);
    }

    // spec: recording R47
    #[test]
    fn a_call_is_written_and_read_back_where_its_path_is_longer_than_windows_short_paths() {
        let dir = folder("long").join("a".repeat(120)).join("b".repeat(60));
        std::fs::create_dir_all(&dir).unwrap();
        let tracks = Tracks::open(
            &tone(&dir, "mic.wav", 440.0, 1.0),
            &tone(&dir, "system.wav", 660.0, 1.0),
        )
        .unwrap();
        let copy = &crate::config().copy;
        let aac = Aac {
            sample_rate: copy.sample_rate,
            bytes_per_second: copy.aac_bytes_per_second,
        };
        let out = dir.join(format!("{}.m4a", "c".repeat(80)));
        assert!(out.as_os_str().len() > 260);
        assert_eq!(write_m4a(&tracks, 1000, &out, aac).unwrap(), 1000);
        let said = m4a_duration_ms(&out).unwrap();
        assert!(said.abs_diff(1000) <= 100, "{said} ms");
        drop(tracks);
        let _ = std::fs::remove_dir_all(folder("long"));
    }

    // spec: recording R47
    #[test]
    fn a_file_that_is_not_one_has_no_length() {
        let dir = folder("not");
        let path = dir.join("copy.m4a");
        std::fs::write(&path, b"not sound").unwrap();
        assert!(m4a_duration_ms(&path).is_err());
        let _ = std::fs::remove_dir_all(dir);
    }
}
