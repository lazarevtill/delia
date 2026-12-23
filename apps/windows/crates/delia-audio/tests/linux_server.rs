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

fn play(device: &str, hz: f32, path: &std::path::Path) -> std::process::Child {
    let samples: Vec<f32> = (0..delia_audio::SAMPLE_RATE)
        .map(|n| {
            (n as f32 * hz * std::f32::consts::TAU / delia_audio::SAMPLE_RATE as f32).sin() * 0.2
        })
        .collect();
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
    let crossings = |samples: &[f32]| {
        samples
            .windows(2)
            .filter(|w| w[0] <= 0.0 && w[1] > 0.0)
            .count()
    };
    assert!(
        crossings(&call) > crossings(&mic) * 3 / 2,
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
