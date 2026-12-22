#![cfg(target_os = "linux")]
// Spec: docs/specs/import.md R3 R4; docs/specs/recording.md R47.
use delia_audio::m4a::{Aac, m4a_duration_ms, write_m4a};
use delia_audio::mix::Tracks;
use delia_audio::{ImportError, SAMPLE_RATE, WavWriter, import_file, read_wav};
use std::path::{Path, PathBuf};

struct Folder(PathBuf);
impl Folder {
    fn new(name: &str) -> Self {
        let path =
            std::env::temp_dir().join(format!("delia-linux-media-{}-{name}", std::process::id()));
        std::fs::create_dir_all(&path).unwrap();
        Self(path)
    }
}
impl Drop for Folder {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn tone(path: &Path) {
    let samples: Vec<f32> = (0..SAMPLE_RATE)
        .map(|n| (n as f32 * 440.0 * std::f32::consts::TAU / SAMPLE_RATE as f32).sin() * 0.2)
        .collect();
    let mut wav = WavWriter::create(path).unwrap();
    wav.write(&samples).unwrap();
    wav.finish().unwrap();
}

#[test]
fn local_import_preserves_the_length_and_audio_and_checks_space_before_writing() {
    let root = Folder::new("import");
    let input = root.0.join("a call; '$() русский.wav");
    let output = root.0.join("imported.wav");
    tone(&input);
    assert!(matches!(
        import_file(&input, &output, 100, 384_000),
        Err(ImportError::Disk)
    ));
    assert!(!output.exists());
    assert_eq!(
        import_file(&input, &output, 1_000_000, 384_000).unwrap(),
        1000
    );
    let samples = read_wav(&output).unwrap();
    assert_eq!(samples.len(), SAMPLE_RATE as usize);
    let crossings = samples
        .windows(2)
        .filter(|w| w[0] <= 0.0 && w[1] > 0.0)
        .count();
    assert!((439..=441).contains(&crossings));
    assert!(samples.iter().any(|s| s.abs() > 0.19));
}

#[test]
fn aac_copy_is_readable_and_never_replaces_an_existing_destination() {
    let root = Folder::new("aac");
    let input = root.0.join("mic.wav");
    tone(&input);
    let tracks = Tracks::open(&input, &root.0.join("absent.wav")).unwrap();
    let output = root.0.join("copy.m4a");
    let aac = Aac {
        sample_rate: 48_000,
        bytes_per_second: 12_000,
    };
    assert_eq!(write_m4a(&tracks, 1000, &output, aac).unwrap(), 1000);
    assert!(m4a_duration_ms(&output).unwrap().abs_diff(1000) <= 100);
    let before = std::fs::read(&output).unwrap();
    assert!(write_m4a(&tracks, 1000, &output, aac).is_err());
    assert_eq!(std::fs::read(&output).unwrap(), before);
    let decoded = root.0.join("decoded.wav");
    let ms = import_file(&output, &decoded, 1_000_000, 384_000).unwrap();
    assert!(ms.abs_diff(1000) <= 100);
    assert!(read_wav(&decoded).unwrap().iter().any(|s| s.abs() > 0.1));
}

#[test]
fn an_imported_playlist_cannot_fetch_audio_from_the_network() {
    let root = Folder::new("network");
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let input = root.0.join("remote.m3u8");
    std::fs::write(
        &input,
        format!(
            "#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nhttp://{}/audio.ts\n#EXT-X-ENDLIST\n",
            listener.local_addr().unwrap()
        ),
    )
    .unwrap();
    assert!(import_file(&input, &root.0.join("out.wav"), 1_000_000, 384_000).is_err());
    assert_eq!(
        listener.accept().unwrap_err().kind(),
        std::io::ErrorKind::WouldBlock
    );
}
