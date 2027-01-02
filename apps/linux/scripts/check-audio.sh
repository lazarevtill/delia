#!/usr/bin/env bash
# All devices in this check are synthetic. Never connect its streams to the desktop's server.
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
mkdir -p "$repo/_prive"
runtime=$(mktemp -d "$repo/_prive/delia-audio.XXXXXXXX")
chmod 700 "$runtime"
mkdir "$runtime/delia-test-pulse"
export PULSE_SERVER="unix:$runtime/delia-test-pulse/socket"
export DELIA_LINUX_AUDIO_TESTS=1
cat > "$runtime/server.pa" <<EOF
load-module module-native-protocol-unix socket=$runtime/delia-test-pulse/socket auth-anonymous=1
load-module module-null-sink sink_name=delia_test_output channels=2 channel_map=front-left,front-right
load-module module-null-sink sink_name=delia_test_surround channels=8 channel_map=front-left,front-right,rear-left,rear-right,front-center,lfe,side-left,side-right
load-module module-remap-source master=delia_test_output.monitor source_name=delia_test_microphone channels=1 master_channel_map=front-left channel_map=mono remix=no
set-default-sink delia_test_output
set-default-source delia_test_microphone
EOF
pulseaudio -n --file="$runtime/server.pa" --daemonize=no --exit-idle-time=-1 --use-pid-file=no --disable-shm > "$runtime/server.log" 2>&1 &
server=$!
cleanup() {
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
    rm -rf -- "$runtime"
}
trap cleanup EXIT
ready=false
for _ in {1..100}; do
    if pactl info >/dev/null 2>&1; then ready=true; break; fi
    kill -0 "$server" 2>/dev/null || break
    sleep 0.05
done
if [[ "$ready" != true ]]; then
    cat "$runtime/server.log" >&2
    exit 1
fi
cd "$repo/apps/windows"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$repo/_prive/linux/target}"
cargo test --locked -p delia-audio --test linux_server -- --ignored --test-threads=1
# Ask libpulse to batch the microphone input longer than the last 50 ms
# checked here. Stop must still drain audio the source has not delivered.
PULSE_LATENCY_MSEC=150 cargo test --locked -p delia-audio --test linux_server \
    stopping_during_a_tone_keeps_the_last_words_up_to_the_cutoff -- --ignored --exact
cargo test --locked -p delia-audio --lib a_stalled_reader_keeps_the_backlog_on_the_timeline -- --ignored --test-threads=1
