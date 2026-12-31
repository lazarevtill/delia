#![cfg(target_os = "linux")]
//! Opt-in checks against the private, synthetic server from apps/linux/scripts/check-audio.sh.
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use delia_audio::{Source, Track};
use delia_core::clock::Instant;
use std::time::Duration;

fn isolated_host() -> cpal::Host {
    assert_eq!(std::env::var("DELIA_LINUX_AUDIO_TESTS").as_deref(), Ok("1"));
    let server = std::env::var("PULSE_SERVER").expect("private server");
    assert!(
        server.ends_with("/delia-test-pulse/socket"),
        "refuse the desktop's audio server"
    );
    let host = cpal::host_from_id(cpal::HostId::PulseAudio).unwrap();
    assert_eq!(
        host.default_output_device().unwrap().id().unwrap().id(),
        "delia_test_output"
    );
    assert_eq!(
        host.default_input_device().unwrap().id().unwrap().id(),
        "delia_test_microphone"
    );
    host
}

fn tone(hz: f32) -> Vec<f32> {
    (0..delia_audio::SAMPLE_RATE)
        .map(|n| {
            (n as f32 * hz * std::f32::consts::TAU / delia_audio::SAMPLE_RATE as f32).sin() * 0.2
        })
        .collect()
}

// Both test tones have a whole number of cycles in 100 ms. Measure the share of each
// window's energy at the expected frequency, independent of playback phase and gain.
// A second of playback can straddle two partial windows. Quiet padding has no vote.
fn has_tone(samples: &[f32], hz: f32) -> bool {
    let rate = delia_audio::SAMPLE_RATE as usize;
    let size = rate / 10;
    let mut audible = 0;
    let mut matched = 0;
    for window in samples.chunks(size) {
        let energy: f32 = window.iter().map(|x| x * x).sum();
        if energy < 0.02_f32.powi(2) * size as f32 {
            continue;
        }
        audible += 1;
        let (mut sine, mut cosine) = (0.0, 0.0);
        for (i, sample) in window.iter().enumerate() {
            let (s, c) = (i as f32 * hz * std::f32::consts::TAU / rate as f32).sin_cos();
            sine += sample * s;
            cosine += sample * c;
        }
        let at_tone = 2.0 * (sine * sine + cosine * cosine) / size as f32;
        if at_tone >= 0.8 * energy {
            matched += 1;
        }
    }
    println!("{hz} Hz: {matched} matching windows of {audible} audible");
    (8..=10).contains(&matched) && audible <= 11 && audible - matched <= 2
}

fn distinct_sources(mic: &[f32], call: &[f32]) -> bool {
    let input = has_tone(mic, 330.0);
    let output = has_tone(call, 660.0);
    input && output
}

// spec: recording R13 R15. The WAV timeline includes silence before and after playback.
#[test]
fn source_check_ignores_one_bit_noise_in_silence() {
    let mut mic = tone(330.0);
    let mut call = tone(660.0);
    for _ in 0..200 {
        mic.extend([-1.0 / 32768.0, 1.0 / 32768.0]);
        call.extend([0.0, 0.0]);
    }
    assert!(distinct_sources(&mic, &call));
    let mut delayed = vec![0.0; delia_audio::SAMPLE_RATE as usize / 20];
    delayed.extend_from_slice(&call);
    assert!(distinct_sources(&mic, &delayed));
}

// spec: recording R13 R15. Both tones must really be present on their own tracks.
#[test]
fn source_check_rejects_swapped_duplicated_or_truncated_tracks() {
    let mic = tone(330.0);
    let call = tone(660.0);
    assert!(distinct_sources(&mic, &call));
    assert!(!distinct_sources(&call, &mic));
    assert!(!distinct_sources(&mic, &mic));
    assert!(!distinct_sources(&mic[..mic.len() / 4], &mic));
    assert!(!distinct_sources(&mic[..mic.len() / 4], &call));
    assert!(!distinct_sources(&mic, &tone(880.0)));
    let mixed: Vec<_> = mic.iter().zip(&call).map(|(a, b)| (a + b) / 2.0).collect();
    assert!(!distinct_sources(&mixed, &call));
    assert!(!distinct_sources(&mic, &mixed));
}

fn play(device: &str, hz: f32, path: &std::path::Path) -> std::process::Child {
    let samples = tone(hz);
    let mut wav = delia_audio::WavWriter::create(path).unwrap();
    wav.write(&samples).unwrap();
    wav.finish().unwrap();
    std::process::Command::new("paplay")
        .arg("--device")
        .arg(device)
        .arg(path)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn()
        .unwrap()
}

// spec: recording R13 R15 R41
#[test]
#[ignore = "private synthetic server: run apps/linux/scripts/check-audio.sh"]
fn separate_microphone_and_sink_monitor_reach_the_shared_timeline() {
    let _host = isolated_host();
    let microphones = delia_audio::microphones();
    assert_eq!(microphones.len(), 1);
    assert!(microphones[0].uid.ends_with("delia_test_microphone"));
    let system = delia_audio::current_device(Source::System).unwrap();
    assert_eq!(system.id().unwrap().id(), "delia_test_output.monitor");
    let root = std::env::temp_dir().join(format!("delia-virtual-capture-{}", std::process::id()));
    std::fs::create_dir_all(&root).unwrap();
    let origin = Instant::now();
    let mut microphone =
        Track::start(Source::Microphone, origin, &root.join("microphone.wav")).unwrap();
    let mut system = Track::start(Source::System, origin, &root.join("system.wav")).unwrap();
    assert!(microphone.status().connected && system.status().connected);
    let mut mic_tone = play("delia_test_input", 330.0, &root.join("mic-tone.wav"));
    let mut system_tone = play("delia_test_output", 660.0, &root.join("system-tone.wav"));
    assert!(mic_tone.wait().unwrap().success());
    assert!(system_tone.wait().unwrap().success());
    std::thread::sleep(Duration::from_millis(1200));
    let end = origin.elapsed();
    let mic = microphone.stop_at(end);
    let call = system.stop_at(end);
    drop((mic_tone, system_tone));
    assert!(mic.received && call.received);
    assert!(mic.peak_seen > 0.1 && call.peak_seen > 0.1);
    let mic = delia_audio::read_wav(&root.join("microphone.wav")).unwrap();
    let call = delia_audio::read_wav(&root.join("system.wav")).unwrap();
    assert_eq!(mic.len(), call.len());
    assert!(
        distinct_sources(&mic, &call),
        "each track must contain its own source"
    );
    std::fs::remove_dir_all(root).unwrap();
}

// spec: detection R1 R7
#[test]
#[ignore = "private synthetic server: run apps/linux/scripts/check-audio.sh"]
fn the_event_watch_wakes_and_excludes_our_own_capture() {
    let host = isolated_host();
    let (send, receive) = std::sync::mpsc::channel();
    let mut watch = delia_audio::SessionWatch::start(std::sync::Arc::new(move || {
        let _ = send.send(());
    }))
    .unwrap();
    assert!(watch.holding().unwrap().names.is_empty());
    let device = host.default_input_device().unwrap();
    let stream = device
        .build_input_stream(
            device.default_input_config().unwrap().config(),
            |_: &[f32], _| {},
            |_| {},
            None,
        )
        .unwrap();
    stream.play().unwrap();
    receive
        .recv_timeout(Duration::from_secs(5))
        .expect("source output notification");
    assert!(watch.holding().unwrap().names.is_empty());
    drop(stream);
    drop(watch);
}
