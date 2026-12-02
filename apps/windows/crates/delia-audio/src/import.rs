// Spec: docs/specs/import.md
//! A sound or video file's first audio stream as the pipeline's 16 kHz mono WAV (R3), read by Media Foundation's
//! source reader as 32-bit float at the file's own rate and channels, then mixed to mono and resampled here.

use crate::{Resampler, SAMPLE_RATE, WavWriter};
use std::ffi::c_void;
use std::io;
use std::path::Path;
use std::sync::OnceLock;
use windows::Win32::Media::MediaFoundation::{
    IMFByteStream, IMFMediaBuffer, IMFMediaType, IMFSample, IMFSinkWriter, IMFSourceReader,
    MF_ACCESSMODE_READ, MF_ACCESSMODE_READWRITE, MF_E_INVALIDSTREAMNUMBER,
    MF_E_UNSUPPORTED_BYTESTREAM_TYPE, MF_FILE_ACCESSMODE, MF_FILE_OPENMODE, MF_FILEFLAGS_NONE,
    MF_MT_AUDIO_NUM_CHANNELS, MF_MT_AUDIO_SAMPLES_PER_SECOND, MF_MT_MAJOR_TYPE, MF_MT_SUBTYPE,
    MF_OPENMODE_FAIL_IF_EXIST, MF_OPENMODE_FAIL_IF_NOT_EXIST, MF_PD_DURATION,
    MF_SOURCE_READER_ALL_STREAMS, MF_SOURCE_READER_FIRST_AUDIO_STREAM,
    MF_SOURCE_READER_MEDIASOURCE, MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED,
    MF_SOURCE_READERF_ENDOFSTREAM, MF_VERSION, MFAudioFormat_Float, MFMediaType_Audio,
    MFSTARTUP_LITE,
};
use windows::Win32::System::Com::{COINIT_MULTITHREADED, CoInitializeEx, CoUninitialize};
use windows::Win32::System::LibraryLoader::{
    GetProcAddress, LOAD_LIBRARY_SEARCH_SYSTEM32, LoadLibraryExW,
};
use windows::core::{HRESULT, HSTRING, Interface, PCWSTR, s, w};

/// Why a file was not imported (R4).
#[derive(Debug)]
pub enum ImportError {
    /// This Windows has no Media Foundation, as an N edition without the Media Feature Pack.
    Unavailable,
    /// The file holds no audio stream.
    NoAudio,
    /// The file is protected (DRM), so its sound cannot be read.
    Protected,
    /// Windows cannot read the file, or its sound, with what it has; the code is Media Foundation's.
    Unreadable(String),
    /// The sound would not fit in the free space the caller gave.
    Disk,
    /// The WAV could not be written.
    Write(io::Error),
}

impl From<windows::core::Error> for ImportError {
    fn from(e: windows::core::Error) -> ImportError {
        // The MF_E_DRM_* and MF_E_LICENSE_* codes, and NS_E_DRM_*: Media Foundation's protected-content errors.
        let code = e.code().0 as u32;
        if (0xC00D_7100..=0xC00D_71FF).contains(&code)
            || (0xC00D_2700..=0xC00D_28FF).contains(&code)
        {
            ImportError::Protected
        } else {
            ImportError::Unreadable(format!("0x{code:08X}"))
        }
    }
}

impl From<io::Error> for ImportError {
    fn from(e: io::Error) -> ImportError {
        ImportError::Write(e)
    }
}

/// Media Foundation's functions, looked up from System32 when the first import or audio copy starts and never linked:
/// Delia starts on an edition of Windows without them, as an N edition without the Media Feature Pack, and only
/// importing or a copy (recording R47) says so.
struct MediaFoundation {
    startup: Startup,
    shutdown: Shutdown,
    create_media_type: CreateMediaType,
    create_reader: CreateReader,
    create_stream_reader: CreateStreamReader,
    create_writer: CreateWriter,
    create_file: CreateFile,
    create_sample: CreateSample,
    create_buffer: CreateBuffer,
}

type Proc = unsafe extern "system" fn() -> isize;
type Startup = unsafe extern "system" fn(u32, u32) -> HRESULT;
type Shutdown = unsafe extern "system" fn() -> HRESULT;
type CreateMediaType = unsafe extern "system" fn(*mut *mut c_void) -> HRESULT;
type CreateReader = unsafe extern "system" fn(PCWSTR, *mut c_void, *mut *mut c_void) -> HRESULT;
type CreateStreamReader =
    unsafe extern "system" fn(*mut c_void, *mut c_void, *mut *mut c_void) -> HRESULT;
type CreateFile = unsafe extern "system" fn(
    MF_FILE_ACCESSMODE,
    MF_FILE_OPENMODE,
    i32,
    PCWSTR,
    *mut *mut c_void,
) -> HRESULT;
type CreateWriter =
    unsafe extern "system" fn(PCWSTR, *mut c_void, *mut c_void, *mut *mut c_void) -> HRESULT;
type CreateSample = unsafe extern "system" fn(*mut *mut c_void) -> HRESULT;
type CreateBuffer = unsafe extern "system" fn(u32, *mut *mut c_void) -> HRESULT;

fn media_foundation() -> Option<&'static MediaFoundation> {
    static FOUND: OnceLock<Option<MediaFoundation>> = OnceLock::new();
    FOUND
        .get_or_init(|| unsafe {
            let plat = LoadLibraryExW(w!("mfplat.dll"), None, LOAD_LIBRARY_SEARCH_SYSTEM32).ok()?;
            let readwrite =
                LoadLibraryExW(w!("mfreadwrite.dll"), None, LOAD_LIBRARY_SEARCH_SYSTEM32).ok()?;
            let startup = GetProcAddress(plat, s!("MFStartup"))?;
            let shutdown = GetProcAddress(plat, s!("MFShutdown"))?;
            let create_media_type = GetProcAddress(plat, s!("MFCreateMediaType"))?;
            let create_reader = GetProcAddress(readwrite, s!("MFCreateSourceReaderFromURL"))?;
            let create_stream_reader =
                GetProcAddress(readwrite, s!("MFCreateSourceReaderFromByteStream"))?;
            let create_writer = GetProcAddress(readwrite, s!("MFCreateSinkWriterFromURL"))?;
            let create_file = GetProcAddress(plat, s!("MFCreateFile"))?;
            let create_sample = GetProcAddress(plat, s!("MFCreateSample"))?;
            let create_buffer = GetProcAddress(plat, s!("MFCreateMemoryBuffer"))?;
            // SAFETY: each name is the documented export with exactly the signature it is read as.
            Some(MediaFoundation {
                startup: std::mem::transmute::<Proc, Startup>(startup),
                shutdown: std::mem::transmute::<Proc, Shutdown>(shutdown),
                create_media_type: std::mem::transmute::<Proc, CreateMediaType>(create_media_type),
                create_reader: std::mem::transmute::<Proc, CreateReader>(create_reader),
                create_stream_reader: std::mem::transmute::<Proc, CreateStreamReader>(
                    create_stream_reader,
                ),
                create_writer: std::mem::transmute::<Proc, CreateWriter>(create_writer),
                create_file: std::mem::transmute::<Proc, CreateFile>(create_file),
                create_sample: std::mem::transmute::<Proc, CreateSample>(create_sample),
                create_buffer: std::mem::transmute::<Proc, CreateBuffer>(create_buffer),
            })
        })
        .as_ref()
}

/// COM on this thread and Media Foundation, left again in reverse order when the guard drops.
pub(crate) struct Started {
    com: bool,
    mf: &'static MediaFoundation,
}

impl Started {
    pub(crate) fn enter() -> Result<Started, ImportError> {
        let mf = media_foundation().ok_or(ImportError::Unavailable)?;
        // A thread already in another apartment keeps it; Media Foundation's source reader works in either.
        let com = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) }.is_ok();
        if let Err(e) = unsafe { (mf.startup)(MF_VERSION, MFSTARTUP_LITE) }.ok() {
            if com {
                unsafe { CoUninitialize() };
            }
            return Err(e.into());
        }
        Ok(Started { com, mf })
    }

    pub(crate) fn reader(&self, file: &Path) -> windows::core::Result<IMFSourceReader> {
        let url = HSTRING::from(file.as_os_str());
        let mut raw = std::ptr::null_mut();
        // SAFETY: the URL lives through the call and `raw` takes the reader it makes, owned by the interface after.
        unsafe {
            (self.mf.create_reader)(PCWSTR(url.as_ptr()), std::ptr::null_mut(), &mut raw).ok()?;
            Ok(IMFSourceReader::from_raw(raw))
        }
    }

    pub(crate) fn media_type(&self) -> windows::core::Result<IMFMediaType> {
        let mut raw = std::ptr::null_mut();
        // SAFETY: `raw` takes the media type the call makes, owned by the interface after.
        unsafe {
            (self.mf.create_media_type)(&mut raw).ok()?;
            Ok(IMFMediaType::from_raw(raw))
        }
    }

    /// Media Foundation's byte stream on the file at `file`, opened by the path as given, so one in its extended-length
    /// form, as a path longer than Windows' short paths, opens (recording R47): Media Foundation opens no such path from
    /// a URL.
    fn file(
        &self,
        file: &Path,
        access: MF_FILE_ACCESSMODE,
        open: MF_FILE_OPENMODE,
    ) -> windows::core::Result<IMFByteStream> {
        let path = HSTRING::from(file.as_os_str());
        let mut raw = std::ptr::null_mut();
        // SAFETY: the path lives through the call and `raw` takes the stream it makes, owned by the interface after.
        unsafe {
            (self.mf.create_file)(
                access,
                open,
                MF_FILEFLAGS_NONE.0,
                PCWSTR(path.as_ptr()),
                &mut raw,
            )
            .ok()?;
            Ok(IMFByteStream::from_raw(raw))
        }
    }

    /// R47: a source reader of the file at `file`, read through a byte stream on it, so its extended-length path opens.
    pub(crate) fn file_reader(&self, file: &Path) -> windows::core::Result<IMFSourceReader> {
        let stream = self.file(file, MF_ACCESSMODE_READ, MF_OPENMODE_FAIL_IF_NOT_EXIST)?;
        let mut raw = std::ptr::null_mut();
        // SAFETY: the reader takes its own reference to the stream, and `raw` the reader the call makes, owned by the
        // interface after.
        unsafe {
            (self.mf.create_stream_reader)(stream.as_raw(), std::ptr::null_mut(), &mut raw).ok()?;
            Ok(IMFSourceReader::from_raw(raw))
        }
    }

    /// R47: a sink writer to a new file at `file`, its container chosen by the file's extension, written through a byte
    /// stream on it, so its extended-length path opens; a file already there is never replaced.
    pub(crate) fn sink_writer(&self, file: &Path) -> windows::core::Result<IMFSinkWriter> {
        let stream = self.file(file, MF_ACCESSMODE_READWRITE, MF_OPENMODE_FAIL_IF_EXIST)?;
        // With a byte stream, the URL only names the container, by its extension.
        let name = HSTRING::from(file.file_name().unwrap_or_default());
        let mut raw = std::ptr::null_mut();
        // SAFETY: the name lives through the call, the writer takes its own reference to the stream, and `raw` the
        // writer the call makes, owned by the interface after.
        unsafe {
            (self.mf.create_writer)(
                PCWSTR(name.as_ptr()),
                stream.as_raw(),
                std::ptr::null_mut(),
                &mut raw,
            )
            .ok()?;
            Ok(IMFSinkWriter::from_raw(raw))
        }
    }

    pub(crate) fn sample(&self) -> windows::core::Result<IMFSample> {
        let mut raw = std::ptr::null_mut();
        // SAFETY: `raw` takes the sample the call makes, owned by the interface after.
        unsafe {
            (self.mf.create_sample)(&mut raw).ok()?;
            Ok(IMFSample::from_raw(raw))
        }
    }

    pub(crate) fn memory_buffer(&self, bytes: u32) -> windows::core::Result<IMFMediaBuffer> {
        let mut raw = std::ptr::null_mut();
        // SAFETY: `raw` takes the buffer the call makes, owned by the interface after.
        unsafe {
            (self.mf.create_buffer)(bytes, &mut raw).ok()?;
            Ok(IMFMediaBuffer::from_raw(raw))
        }
    }
}

impl Drop for Started {
    fn drop(&mut self) {
        unsafe {
            let _ = (self.mf.shutdown)();
            if self.com {
                CoUninitialize();
            }
        }
    }
}

const FIRST_AUDIO: u32 = MF_SOURCE_READER_FIRST_AUDIO_STREAM.0 as u32;

/// R3: decodes `file`'s first audio stream into a 16 kHz mono WAV at `out`, mixed down from its channels and
/// resampled from its rate, and returns its length in ms. A file whose sound would take more than `free_bytes` as
/// that WAV is refused before anything is written, and one whose rate is over `max_rate` is not read.
pub fn import_file(
    file: &Path,
    out: &Path,
    free_bytes: u64,
    max_rate: u32,
) -> Result<u64, ImportError> {
    let started = Started::enter()?;
    let reader = started.reader(file).map_err(|e| {
        if e.code() == MF_E_UNSUPPORTED_BYTESTREAM_TYPE {
            ImportError::Unreadable(format!("0x{:08X}", e.code().0 as u32))
        } else {
            e.into()
        }
    })?;
    unsafe {
        reader.SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS.0 as u32, false)?;
        if let Err(e) = reader.SetStreamSelection(FIRST_AUDIO, true) {
            return Err(if e.code() == MF_E_INVALIDSTREAMNUMBER {
                ImportError::NoAudio
            } else {
                e.into()
            });
        }
    }
    let seconds = duration_seconds(&reader);
    if seconds * u64::from(SAMPLE_RATE) * 2 > free_bytes {
        return Err(ImportError::Disk);
    }
    let (mut channels, mut rate, mut resampler) = float_output(&started, &reader, max_rate)?;
    let mut writer = WavWriter::create(out)?;
    let (mut mono, mut resampled) = (Vec::new(), Vec::new());
    // How far the media timeline is written, in 100 ns units.
    let mut written_to = 0i64;
    loop {
        let mut flags = 0u32;
        let mut timestamp = 0i64;
        let mut sample = None;
        unsafe {
            reader.ReadSample(
                FIRST_AUDIO,
                0,
                None,
                Some(&mut flags),
                Some(&mut timestamp),
                Some(&mut sample),
            )?
        };
        if flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED.0 as u32 != 0 {
            // A stream that changes its rate or channels midway is read on at the new ones.
            (channels, rate, resampler) = float_output(&started, &reader, max_rate)?;
        }
        if let Some(sample) = sample {
            let buffer = unsafe { sample.ConvertToContiguousBuffer()? };
            let mut data = std::ptr::null_mut();
            let mut len = 0u32;
            unsafe { buffer.Lock(&mut data, None, Some(&mut len))? };
            // SAFETY: the locked buffer holds `len` bytes of 32-bit float samples, the type set on the reader, and
            // stays valid until Unlock.
            let floats =
                unsafe { std::slice::from_raw_parts(data.cast::<f32>(), len as usize / 4) };
            let frames = floats.len() / channels;
            // The buffer goes where its time says: after silence for a gap, without what overlaps the sound written.
            let (silence, skip) = placed(written_to, timestamp, frames, rate);
            // A gap's silence goes a second at a time, so a long one is never held whole.
            let mut left = silence;
            while left > 0 {
                let part = left.min(rate as usize);
                mono.clear();
                mono.resize(part, 0.0);
                resampled.clear();
                resampler.process(&mono, &mut resampled);
                writer.write(&resampled)?;
                if 44 + 2 * writer.written() as u64 > free_bytes {
                    return Err(ImportError::Disk);
                }
                left -= part;
            }
            mono.clear();
            mono.extend(
                floats
                    .chunks_exact(channels)
                    .skip(skip)
                    .map(|frame| frame.iter().sum::<f32>() / channels as f32),
            );
            unsafe { buffer.Unlock()? };
            written_to = written_to.max(timestamp + (frames as i64 * 10_000_000) / i64::from(rate));
            resampled.clear();
            resampler.process(&mono, &mut resampled);
            writer.write(&resampled)?;
            // A file that does not give its length is held to the free space as it is written.
            if 44 + 2 * writer.written() as u64 > free_bytes {
                return Err(ImportError::Disk);
            }
        }
        if flags & MF_SOURCE_READERF_ENDOFSTREAM.0 as u32 != 0 {
            break;
        }
    }
    let written = writer.written() as u64;
    writer.finish()?;
    Ok(written * 1000 / u64::from(SAMPLE_RATE))
}

/// The file's length in whole seconds, rounded up, as the file says it; zero when it does not say.
fn duration_seconds(reader: &IMFSourceReader) -> u64 {
    let Ok(value) = (unsafe {
        reader.GetPresentationAttribute(MF_SOURCE_READER_MEDIASOURCE.0 as u32, &MF_PD_DURATION)
    }) else {
        return 0;
    };
    // MF_PD_DURATION is in 100 ns units.
    u64::try_from(&value).map_or(0, |units| units.div_ceil(10_000_000))
}

/// R3: where a buffer of `frames` frames at `rate` that starts at `start` goes on the media timeline written up to
/// `written_to`, both in 100 ns units: the frames of silence to put before it, and its own frames to leave out.
fn placed(written_to: i64, start: i64, frames: usize, rate: u32) -> (usize, usize) {
    let gap = (i128::from(start - written_to) * i128::from(rate)) as f64 / 10_000_000.0;
    let gap = gap.round() as i64;
    if gap > 0 {
        (gap as usize, 0)
    } else {
        (0, (gap.unsigned_abs() as usize).min(frames))
    }
}

/// Sets the first audio stream to 32-bit float, at the file's own rate and channels, and gives its channels, its rate
/// and a resampler from it.
fn float_output(
    started: &Started,
    reader: &IMFSourceReader,
    max_rate: u32,
) -> Result<(usize, u32, Resampler), ImportError> {
    unsafe {
        let wanted = started.media_type()?;
        wanted.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Audio)?;
        wanted.SetGUID(&MF_MT_SUBTYPE, &MFAudioFormat_Float)?;
        reader.SetCurrentMediaType(FIRST_AUDIO, None, &wanted)?;
        let actual = reader.GetCurrentMediaType(FIRST_AUDIO)?;
        let channels = actual.GetUINT32(&MF_MT_AUDIO_NUM_CHANNELS)?.max(1) as usize;
        let rate = actual.GetUINT32(&MF_MT_AUDIO_SAMPLES_PER_SECOND)?;
        // A rate the file claims is not taken past `max_rate`: the resampler's filter grows with it.
        if rate == 0 || rate > max_rate {
            return Err(ImportError::Unreadable("rate".into()));
        }
        Ok((channels, rate, Resampler::new(rate)))
    }
}

#[cfg(test)]
mod tests {
    use super::{ImportError, import_file, placed};

    /// The highest rate `shared/config/import.json` takes.
    static MAX_RATE: std::sync::LazyLock<u32> = std::sync::LazyLock::new(|| {
        let config: serde_json::Value =
            serde_json::from_str(include_str!("../../../../../shared/config/import.json")).unwrap();
        config["maxSampleRate"].as_u64().unwrap() as u32
    });

    // spec: import R4
    #[test]
    fn a_file_that_claims_a_rate_past_the_highest_is_not_read() {
        let dir = folder("rate");
        let frames: Vec<Vec<f32>> = vec![vec![0.1]; 64];
        let file = dir.join("call.wav");
        std::fs::write(&file, float_wav(&frames, 1_000_000_000)).unwrap();
        let out = dir.join("system.wav");
        assert!(matches!(
            import_file(&file, &out, u64::MAX, *MAX_RATE),
            Err(ImportError::Unreadable(_))
        ));
        let _ = std::fs::remove_dir_all(dir);
    }

    // spec: import R3
    #[test]
    fn a_buffer_goes_where_its_time_says() {
        // Sound that starts two seconds in has two seconds of silence before it.
        assert_eq!(placed(0, 20_000_000, 480, 48_000), (96_000, 0));
        // One that follows the last goes on at once.
        assert_eq!(placed(10_000_000, 10_000_000, 480, 48_000), (0, 0));
        // An encoder's lead-in before zero, and an overlap, are left out, never more than the buffer holds.
        assert_eq!(placed(0, -210_000, 1024, 48_000), (0, 1008));
        assert_eq!(placed(10_000_000, 9_000_000, 480, 48_000), (0, 480));
    }
    use crate::read_wav;
    use crate::resample::tone;
    use std::path::PathBuf;

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("delia-import-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// A WAV of 32-bit float frames at `rate` with `channels` channels.
    fn float_wav(frames: &[Vec<f32>], rate: u32) -> Vec<u8> {
        let channels = frames[0].len() as u16;
        let data: Vec<u8> = frames
            .iter()
            .flatten()
            .flat_map(|s| s.to_le_bytes())
            .collect();
        let mut out = Vec::new();
        out.extend(b"RIFF");
        out.extend((36 + data.len() as u32).to_le_bytes());
        out.extend(b"WAVEfmt ");
        out.extend(16u32.to_le_bytes());
        out.extend(3u16.to_le_bytes()); // IEEE float
        out.extend(channels.to_le_bytes());
        out.extend(rate.to_le_bytes());
        out.extend((rate * u32::from(channels) * 4).to_le_bytes());
        out.extend((channels * 4).to_le_bytes());
        out.extend(32u16.to_le_bytes());
        out.extend(b"data");
        out.extend((data.len() as u32).to_le_bytes());
        out.extend(data);
        out
    }

    // spec: import R3
    #[test]
    fn a_stereo_file_at_another_rate_becomes_the_pipelines_mono_16_khz_wav() {
        let dir = folder("stereo");
        // Two seconds at 44.1 kHz: a 440 Hz tone on the left, silence on the right, so the mix is half as loud.
        let left = tone(440.0, 44_100, 2.0);
        let frames: Vec<Vec<f32>> = left.iter().map(|&l| vec![l, 0.0]).collect();
        let file = dir.join("call.wav");
        std::fs::write(&file, float_wav(&frames, 44_100)).unwrap();
        let out = dir.join("system.wav");
        let ms = import_file(&file, &out, u64::MAX, *MAX_RATE).unwrap();
        assert!((ms as i64 - 2000).abs() <= 5, "{ms} ms");
        let samples = read_wav(&out).unwrap();
        assert!(
            (samples.len() as i64 - 32_000).abs() <= 80,
            "{}",
            samples.len()
        );
        let mid = &samples[8000..24000];
        let crossings = mid.windows(2).filter(|w| w[0] <= 0.0 && w[1] > 0.0).count();
        assert!((crossings as i64 - 440).abs() <= 3, "{crossings}");
        let peak = mid.iter().fold(0.0f32, |m, &s| m.max(s.abs()));
        assert!((peak - 0.25).abs() < 0.03, "{peak}");
        let _ = std::fs::remove_dir_all(dir);
    }

    // spec: import R4
    #[test]
    fn a_file_that_is_not_sound_or_too_big_for_the_disk_writes_nothing() {
        let dir = folder("refused");
        let text = dir.join("notes.mp4");
        std::fs::write(&text, "not a video").unwrap();
        let out = dir.join("system.wav");
        assert!(matches!(
            import_file(&text, &out, u64::MAX, *MAX_RATE),
            Err(ImportError::Unreadable(_))
        ));
        assert!(!out.exists());
        let frames: Vec<Vec<f32>> = tone(440.0, 48_000, 3.0).iter().map(|&s| vec![s]).collect();
        let file = dir.join("call.wav");
        std::fs::write(&file, float_wav(&frames, 48_000)).unwrap();
        // Three seconds take 96 000 bytes at 16 kHz.
        assert!(matches!(
            import_file(&file, &out, 90_000, *MAX_RATE),
            Err(ImportError::Disk)
        ));
        assert!(!out.exists());
        let _ = std::fs::remove_dir_all(dir);
    }
}
