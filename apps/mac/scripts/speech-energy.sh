#!/bin/bash
# Release speech runs, each with a quiet baseline. The owner authenticates before this script; it never prompts.
# Usage: speech-energy.sh <parakeet-coreml-v3|parakeet-coreml-ultra|parakeet-sherpa|gigaam> <hour.wav> [models folder]
set -euo pipefail
cleanup() {
    if [ -n "$worker" ]; then
        kill "$worker" 2> /dev/null || true
        wait "$worker" 2> /dev/null || true
    fi
    if [ -n "$pm" ]; then
        [ -z "$pmpid" ] || sampler_control kill -INT "$pmpid" 2> /dev/null || true
        wait "$pm" 2> /dev/null || true
    fi
    if [ -n "$active_capture" ]; then printf '\nDELIA_CAPTURE_FAILED\n' >> "$active_capture"; fi
    [ -z "$ready" ] || rm -f "$ready" "$release"
}
initialize_capture() {
    pm=""; pmpid=""; worker=""; active_capture=""; ready=""; release=""
    trap cleanup EXIT
    trap 'exit 1' INT TERM HUP
}
# Tests replace this command boundary; normal runs keep the owner's noninteractive sudo contract.
sampler_control() { sudo -n "$@"; }
fail() { echo "speech-energy.sh: $*" >&2; exit 1; }
# sudo does not pass SIGINFO on to its child, so samples are requested from powermetrics itself,
# found among the descendants of the sudo process that started it.
find_sampler() {
    local c
    for c in $(pgrep -P "$1"); do
        if pgrep -x powermetrics | grep -qx "$c"; then echo "$c"; return 0; fi
        find_sampler "$c" && return 0
    done
    return 1
}
# No periodic sampler races: -i 0 disables its timer. We request each sample, about one second apart.
# The Combined line closes the tasks + CPU/GPU/ANE sample; a header alone is not a complete sample.
complete_samples() { grep -c '^Combined Power (CPU + GPU + ANE):' "$1" 2> /dev/null || true; }
take_sample() {
    local before waited=0
    before=$(complete_samples "$active_capture")
    sampler_control kill -INFO "$pmpid" || fail "cannot request a sample"
    while [ "$(complete_samples "$active_capture")" -le "$before" ]; do
        kill -0 "$pm" 2> /dev/null || fail "sampler died before a complete sample"
        sleep 0.1
        waited=$((waited + 1))
        [ "$waited" -lt 100 ] || fail "no complete sample after SIGINFO"
    done
}
sample() {
    local kind=$1 capture=$2
    shift 2
    [ ! -e "$capture" ] || fail "capture already exists: $capture"
    active_capture=$capture
    : > "$capture"
    sampler_control powermetrics --samplers "$samplers" --show-process-samp-norm -b 0 -i 0 -o "$capture" &
    pm=$!
    sleep 1
    kill -0 "$pm" 2> /dev/null || fail "powermetrics did not start"
    pmpid=$(find_sampler "$pm") || fail "powermetrics did not start"
    if [ "$kind" = bench ]; then
        ready="$capture.ready"; release="$capture.release"
        [ ! -e "$ready" ] && [ ! -e "$release" ] || fail "stale handshake files"
        mkfifo "$release"
        exec 3<> "$release"
        "$@" --energy-ready "$ready" < "$release" &
        worker=$!
        while [ ! -f "$ready" ]; do
            kill -0 "$worker" 2> /dev/null || fail "bench exited before its ready signal"
            sleep 1
            if [ ! -f "$ready" ]; then take_sample; fi
        done
        # The bench has flushed its result and is blocked on the FIFO. Its PID remains attributable.
        kill -0 "$worker" 2> /dev/null || fail "bench died before its terminal sample"
        take_sample
        printf 'sampled\n' >&3
        exec 3>&-
        wait "$worker" || fail "bench failed after its terminal sample"
        worker=""
        rm -f "$ready" "$release"
        ready=""; release=""
    else
        "$@" &
        worker=$!
        while kill -0 "$worker" 2> /dev/null; do sleep 1; take_sample; done
        wait "$worker" || fail "baseline command failed"
        worker=""
        take_sample
    fi
    sampler_control kill -INT "$pmpid" || fail "cannot stop sampler"
    wait "$pm" || fail "powermetrics exited with an error"
    pm=""; pmpid=""
    # Parsing also rejects a truncated sample, a missing subsystem or a missing normalized header.
    python3 - "$capture" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "tools")
from delialib.energy import parse
parse(Path(sys.argv[1]).read_text())
PY
    printf '\nDELIA_CAPTURE_OK\n' >> "$capture"
    active_capture=""
}
main() {
    cd "$(dirname "${BASH_SOURCE[0]}")/../../.."
    root="$PWD"
    [ -z "$(git status --porcelain)" ] || { echo "speech-energy.sh: commit the implementation and start from a clean tree" >&2; exit 1; }
    engine=$1
    case "$engine" in
        parakeet-coreml-v3) bench_engine=parakeet-coreml; variant=(--variant v3) ;;
        parakeet-coreml-ultra) bench_engine=parakeet-coreml; variant=(--variant ultra) ;;
        parakeet-sherpa | gigaam) bench_engine=$engine; variant=() ;;
        *) echo "speech-energy.sh: unknown engine $engine" >&2; exit 1 ;;
    esac
    # Every later task reads the evidence index. Only the Russian decision permits a product sherpa run.
    python3 -I - "$root/_prive/gate/evidence.json" "$engine" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    evidence = json.load(stream)
if sys.argv[2] in ("parakeet-sherpa", "gigaam"):
    assert evidence["decision"]["russian"] == "gigaam", "Task 9 is not authorized by the Russian rule"
PY
    wav="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
    gate="$root/_prive/gate/$(git rev-parse HEAD)"
    models="${3:-${DELIA_MODELS_DIR:-$HOME/Library/Application Support/cloud.lazarev.delia/models}}"
    runs=3
    seconds_baseline=60
    samplers=cpu_power,gpu_power,ane_power,tasks
    if ! sudo -n true 2> /dev/null; then
        echo "speech-energy.sh: powermetrics needs root; run 'sudo -v' first, then this script within its grace period" >&2
        exit 1
    fi
    [ -d "$models" ] || { echo "speech-energy.sh: no models folder $models" >&2; exit 1; }
    models="$(cd "$models" && pwd)"
    swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench
    bench="$(swift build --package-path apps/mac/Packages/DeliaKit -c release --show-bin-path)/delia-speech-bench"
    [ -x "$bench" ] || { echo "speech-energy.sh: the bench was not built" >&2; exit 1; }
    [ -z "$(git status --porcelain)" ] || { echo "speech-energy.sh: the build changed the tree" >&2; exit 1; }
    mkdir -p "$gate"
    initialize_capture
    pairs=()
    for run in $(seq 1 "$runs"); do
        baseline="$gate/baseline-$engine-run$run.txt"
        capture="$gate/powermetrics-$engine-run$run.txt"
        echo "speech-energy.sh: quiet baseline $run of $runs for $seconds_baseline s; touch nothing"
        sample baseline "$baseline" sleep "$seconds_baseline"
        sample bench "$capture" "$bench" "$bench_engine" transcribe "$wav" "$models" "$root" "$gate/$engine-hour-run$run.json" --hour "${variant[@]}"
        pairs+=("$capture" "$baseline")
    done
    python3 tools/delia.py energy "${pairs[@]}" | tee "$gate/energy-$engine.txt"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
