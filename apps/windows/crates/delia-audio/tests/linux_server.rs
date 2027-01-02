#![cfg(target_os = "linux")]
//! Opt-in checks against the private, synthetic server from apps/linux/scripts/check-audio.sh.
use cpal::traits::{DeviceTrait, HostTrait};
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
// Use 10 ms blocks for the duration and onset so losing two whole windows cannot pass.
fn tone_start(samples: &[f32], hz: f32) -> Option<usize> {
    let rate = delia_audio::SAMPLE_RATE as usize;
    let size = rate / 10;
    let block = rate / 100;
    let loud: Vec<_> = samples
        .chunks(block)
        .enumerate()
        .filter(|(_, b)| b.iter().map(|x| x * x).sum::<f32>() >= 0.02_f32.powi(2) * block as f32)
        .map(|(index, _)| index)
        .collect();
    let start = *loud.first()?;
    let span = loud.last()? - start + 1;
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
    println!(
        "{hz} Hz: {matched} matching windows of {audible} audible, {} of {span} blocks from {start}",
        loud.len()
    );
    ((98..=102).contains(&loud.len())
        && span <= 102
        && (8..=10).contains(&matched)
        && audible <= 11
        && audible - matched <= 2)
        .then_some(start)
}

fn distinct_sources(mic: &[f32], call: &[f32]) -> bool {
    // Both paths must receive the same onset within one 100 ms window.
    let input = tone_start(mic, 330.0);
    let output = tone_start(call, 660.0);
    input.zip(output).is_some_and(|(a, b)| a.abs_diff(b) <= 10)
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
    assert!(!distinct_sources(&mic[..mic.len() * 4 / 5], &call));
    let mut missing = mic.clone();
    missing[6400..8000].fill(0.0);
    assert!(!distinct_sources(&missing, &call));
    let mut late = vec![0.0; delia_audio::SAMPLE_RATE as usize / 4];
    late.extend_from_slice(&call);
    assert!(!distinct_sources(&mic, &late));
    assert!(!distinct_sources(&mic, &tone(880.0)));
    let mixed: Vec<_> = mic.iter().zip(&call).map(|(a, b)| (a + b) / 2.0).collect();
    assert!(!distinct_sources(&mixed, &call));
    assert!(!distinct_sources(&mic, &mixed));
}

fn prepare_tone(device: &str, hz: f32, path: &std::path::Path) -> std::process::Command {
    let samples = tone(hz);
    let mut wav = delia_audio::WavWriter::create(path).unwrap();
    wav.write(&samples).unwrap();
    wav.finish().unwrap();
    let mut player = std::process::Command::new("paplay");
    player
        // The extra latency run varies the reader alone.
        .env_remove("PULSE_LATENCY_MSEC")
        .arg("--device")
        .arg(device)
        .arg(path)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null());
    player
}

// One playback clock gives the two independent recorders a known onset.
// The remapped microphone hears the left channel alone. On the mono monitor
// (left + right) / 2 cancels the microphone tone and leaves the system tone.
fn play_pair() {
    use std::io::Write as _;
    let mut stereo = Vec::new();
    for (mic, system) in tone(330.0).into_iter().zip(tone(660.0)) {
        stereo.extend(mic.to_le_bytes());
        stereo.extend((2.0 * system - mic).to_le_bytes());
    }
    let mut player = std::process::Command::new("pacat")
        .args([
            "--playback",
            "--raw",
            "--device=delia_test_output",
            "--channels=2",
            "--format=float32le",
        ])
        .arg(format!("--rate={}", delia_audio::SAMPLE_RATE))
        .stdin(std::process::Stdio::piped())
        .spawn()
        .unwrap();
    player.stdin.take().unwrap().write_all(&stereo).unwrap();
    assert!(player.wait().unwrap().success());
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
    // Give each stream time to start without resetting the capture origin.
    let both_open = Instant::now();
    while !microphone.status().received || !system.status().received {
        assert!(
            both_open.elapsed() < Duration::from_secs(6),
            "both streams must deliver silence"
        );
        std::thread::sleep(Duration::from_millis(10));
    }
    play_pair();
    std::thread::sleep(Duration::from_millis(1200));
    let end = origin.elapsed();
    let mic = microphone.stop_at(end);
    let call = system.stop_at(end);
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

// spec: recording R13. Stop in the middle of the sound, with no tail of silence
// to hide a long delivery delay. Audio after the shared cutoff must not extend the WAV.
#[test]
#[ignore = "private synthetic server: run apps/linux/scripts/check-audio.sh"]
fn stopping_during_a_tone_keeps_the_last_words_up_to_the_cutoff() {
    let _host = isolated_host();
    let root = std::env::temp_dir().join(format!("delia-virtual-stop-{}", std::process::id()));
    std::fs::create_dir_all(&root).unwrap();
    let path = root.join("mic.wav");
    let origin = Instant::now();
    let mut mic = Track::start(Source::Microphone, origin, &path).unwrap();
    let mut sound = prepare_tone("delia_test_output", 330.0, &root.join("sound.wav"))
        .spawn()
        .unwrap();
    while mic.status().peak_seen < 0.1 && origin.elapsed() < Duration::from_secs(6) {
        std::thread::sleep(Duration::from_millis(10));
    }
    std::thread::sleep(Duration::from_millis(350));
    let end = origin.elapsed();
    mic.stop_at(end);
    assert!(sound.wait().unwrap().success());
    let samples = delia_audio::read_wav(&path).unwrap();
    let rate = delia_audio::SAMPLE_RATE as usize;
    assert_eq!(
        samples.len(),
        (end.as_secs_f64() * rate as f64).round() as usize
    );
    let last = &samples[samples.len() - rate / 20..];
    // Up to two 10 ms blocks can still be on the device or inside the resampler.
    for block in last.chunks_exact(rate / 100).take(3) {
        assert!(
            block.iter().map(|x| x * x).sum::<f32>() / block.len() as f32 > 0.005,
            "the last 50 ms should contain at least three full blocks of sound"
        );
    }
    std::fs::remove_dir_all(root).unwrap();
}

// spec: recording R13 R36. A suspended source may never send another packet.
#[test]
#[ignore = "private synthetic server: run apps/linux/scripts/check-audio.sh"]
fn a_suspended_monitor_can_pause_at_the_shared_cutoff() {
    let _host = isolated_host();
    let root = std::env::temp_dir().join(format!("delia-virtual-pause-{}", std::process::id()));
    std::fs::create_dir_all(&root).unwrap();
    let path = root.join("system.wav");
    let origin = Instant::now();
    let mut track = Track::start(Source::System, origin, &path).unwrap();
    assert!(track.status().connected);
    let suspend = |state: &str| {
        assert!(
            std::process::Command::new("pactl")
                .args(["suspend-sink", "delia_test_output", state])
                .status()
                .unwrap()
                .success()
        );
    };
    suspend("1");
    let at = origin.elapsed();
    let paused = track.pause_at(at);
    let took = origin.elapsed().saturating_sub(at);
    suspend("0");
    assert!(paused);
    assert!(took < Duration::from_millis(delia_audio::config().device_answer_ms));
    track.stop_at(at);
    let frames = (at.as_secs_f64() * f64::from(delia_audio::SAMPLE_RATE)).round() as usize;
    assert_eq!(delia_audio::read_wav(&path).unwrap().len(), frames);
    std::fs::remove_dir_all(root).unwrap();
}

// spec: recording R13 R15. The default AIFF channel layout cannot describe a 7.1 monitor.
#[test]
#[ignore = "private synthetic server: run apps/linux/scripts/check-audio.sh"]
fn a_surround_monitor_keeps_its_sound_in_the_mono_track() {
    let host = isolated_host();
    let device = host
        .device_by_id(&cpal::DeviceId::new(
            cpal::HostId::PulseAudio,
            "delia_test_surround.monitor",
        ))
        .unwrap();
    assert_eq!(device.default_input_config().unwrap().channels(), 8);
    let root = std::env::temp_dir().join(format!("delia-virtual-surround-{}", std::process::id()));
    std::fs::create_dir_all(&root).unwrap();
    let path = root.join("surround.wav");
    let origin = Instant::now();
    let mut track = Track::start_on(Source::System, origin, &path, Some(device)).unwrap();
    assert!(track.status().connected);
    let mut sound = prepare_tone("delia_test_surround", 660.0, &root.join("sound.wav"))
        .spawn()
        .unwrap();
    assert!(sound.wait().unwrap().success());
    std::thread::sleep(Duration::from_millis(150));
    track.stop_at(origin.elapsed());
    assert!(tone_start(&delia_audio::read_wav(&path).unwrap(), 660.0).is_some());
    std::fs::remove_dir_all(root).unwrap();
}

// spec: detection R1 R7
#[test]
#[ignore = "private synthetic server: run apps/linux/scripts/check-audio.sh"]
fn the_event_watch_wakes_and_excludes_our_own_capture() {
    let _host = isolated_host();
    let (send, receive) = std::sync::mpsc::channel();
    let mut watch = delia_audio::SessionWatch::start(std::sync::Arc::new(move || {
        let _ = send.send(());
    }))
    .unwrap();
    assert!(watch.holding().unwrap().names.is_empty());
    let root = std::env::temp_dir().join(format!("delia-virtual-watch-{}", std::process::id()));
    std::fs::create_dir_all(&root).unwrap();
    let mut mic = Track::start(Source::Microphone, Instant::now(), &root.join("mic.wav")).unwrap();
    assert!(mic.status().connected);
    receive
        .recv_timeout(Duration::from_secs(5))
        .expect("source output notification");
    assert!(watch.holding().unwrap().names.is_empty());
    mic.stop();
    drop(watch);
    std::fs::remove_dir_all(root).unwrap();
}
