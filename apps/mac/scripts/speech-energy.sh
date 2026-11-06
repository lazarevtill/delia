#!/bin/bash
# Release speech runs, each with a quiet baseline. The owner authenticates before this script; it never prompts.
# Usage: speech-energy.sh <parakeet-coreml-v3|parakeet-coreml-ultra|parakeet-sherpa|gigaam> <hour.wav> [models folder]
set -euo pipefail
load_settings() {
    local settings
    settings=$(python3 -I -c '
import json, math, pathlib, sys
config = pathlib.Path(sys.argv[1]) / "shared/config"
identifier = json.loads((config / "app.json").read_text())["identifier"]
energy = json.loads((config / "speech.json").read_text())["energy"]
keys = ("runs", "baselineSeconds", "sampleIntervalSeconds", "pollIntervalSeconds", "timeoutSeconds")
values = [energy[key] for key in keys]
if not isinstance(identifier, str) or not identifier or any(c.isspace() for c in identifier):
    raise ValueError("app identifier must be a nonempty identifier")
if any(type(v) not in (int, float) or not math.isfinite(v) or v <= 0 for v in values):
    raise ValueError("energy settings must be finite positive numbers")
if type(values[0]) is not int or type(values[-1]) is not int:
    raise ValueError("energy runs and timeoutSeconds must be positive integers")
print(identifier, *values, sep="\t")
' "$1") || fail "cannot read measurement settings"
    IFS=$'\t' read -r identifier runs seconds_baseline sample_interval poll_interval timeout_seconds <<< "$settings"
}
# ps can see a root-owned sampler even when an unprivileged kill -0 would return EPERM.
process_exists() { ps -p "$1" -o pid= > /dev/null 2>&1; }
descendants() { local c; for c in $(pgrep -P "$1"); do echo "$c"; descendants "$c"; done; }
# Only wait(1) for a child after it has stopped; every polling wait has one shared deadline. SECONDS counts
# whole seconds, so each deadline passes only after at least its configured time.
await_exit() {
    local deadline=$((SECONDS + timeout_seconds)) pid alive
    while :; do
        alive=0
        for pid in "$@"; do
            if [ -n "$pid" ] && process_exists "$pid"; then alive=1; fi
        done
        [ "$alive" -ne 0 ] || return 0
        [ "$SECONDS" -le "$deadline" ] || return 1
        sleep "$poll_interval"
    done
}
stop_sampler() {
    local target=${pmpid:-$pm} status=0 pid kin
    [ -n "$pm" ] || return 0
    if process_exists "$target"; then
        if ! sampler_control kill -INT "$target"; then
            echo "speech-energy.sh: sampler SIGINT failed for PID $target" >&2
            status=1
        fi
    fi
    if ! await_exit "$pmpid" "$pm"; then
        echo "speech-energy.sh: sampler did not terminate within $timeout_seconds s; sending SIGKILL" >&2
        status=1
        # sudo cannot relay SIGKILL: stop it so it starts nothing more, then kill all it started before it,
        # so a sampler that discovery missed cannot outlive it.
        if process_exists "$pm" && ! sampler_control kill -STOP "$pm"; then
            echo "speech-energy.sh: sudo SIGSTOP failed for PID $pm" >&2
        fi
        kin=$(descendants "$pm")
        for pid in "$pmpid" $kin "$pm"; do
            if [ -n "$pid" ] && process_exists "$pid"; then
                if ! sampler_control kill -KILL "$pid"; then
                    echo "speech-energy.sh: sampler SIGKILL failed for PID $pid" >&2
                fi
            fi
        done
        if ! await_exit "$pmpid" $kin "$pm"; then
            echo "speech-energy.sh: sampler termination failed (sudo PID $pm, powermetrics PID ${pmpid:-unknown})" >&2
            return 1 # Keep both PIDs for cleanup; never wait on a process still running.
        fi
    fi
    if ! process_exists "$pm"; then
        if ! wait "$pm"; then
            echo "speech-energy.sh: powermetrics exited with an error" >&2
            status=1
        fi
    fi
    pm=""; pmpid=""
    return "$status"
}
cleanup() {
    local status=$?
    trap - EXIT INT TERM HUP
    if [ -n "$worker" ]; then
        if kill -0 "$worker" 2> /dev/null; then
            kill -TERM "$worker" || echo "speech-energy.sh: worker SIGTERM failed for PID $worker" >&2
        fi
        if ! await_exit "$worker"; then
            echo "speech-energy.sh: worker did not terminate within $timeout_seconds s; sending SIGKILL" >&2
            status=1
            kill -KILL "$worker" || echo "speech-energy.sh: worker SIGKILL failed for PID $worker" >&2
            if ! await_exit "$worker"; then
                echo "speech-energy.sh: worker termination failed (PID $worker)" >&2
            fi
        fi
        if ! kill -0 "$worker" 2> /dev/null; then
            if ! wait "$worker"; then status=1; fi
        fi
    fi
    if ! stop_sampler; then status=1; fi
    if [ -n "$active_capture" ]; then printf '\nDELIA_CAPTURE_FAILED\n' >> "$active_capture"; fi
    [ -z "$ready" ] || rm -f "$ready" "$release"
    exit "$status"
}
initialize_capture() {
    pm=""; pmpid=""; worker=""; active_capture=""; ready=""; release=""
    trap cleanup EXIT
    trap 'exit 1' INT TERM HUP
}
# The background launcher becomes sudo itself, keeping its PID available even if discovery fails.
sampler_control() {
    if [ "$1" = powermetrics ]; then exec sudo -n "$@"; else sudo -n "$@"; fi
}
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
    local before deadline=$((SECONDS + timeout_seconds))
    before=$(complete_samples "$active_capture")
    sampler_control kill -INFO "$pmpid" || fail "cannot request a sample"
    while [ "$(complete_samples "$active_capture")" -le "$before" ]; do
        process_exists "$pm" || fail "sampler died before a complete sample"
        sleep "$poll_interval"
        [ "$SECONDS" -le "$deadline" ] || fail "no complete sample after SIGINFO"
    done
}
sample() {
    local kind=$1 capture=$2 deadline
    shift 2
    [ ! -e "$capture" ] || fail "capture already exists: $capture"
    active_capture=$capture
    : > "$capture"
    sampler_control powermetrics --samplers "$samplers" --show-process-samp-norm -b 0 -i 0 -o "$capture" &
    pm=$!
    deadline=$((SECONDS + timeout_seconds))
    until pmpid=$(find_sampler "$pm"); do
        process_exists "$pm" || fail "powermetrics did not start"
        [ "$SECONDS" -le "$deadline" ] || fail "cannot discover powermetrics PID"
        sleep "$poll_interval"
    done
    if [ "$kind" = bench ]; then
        ready="$capture.ready"; release="$capture.release"
        [ ! -e "$ready" ] && [ ! -e "$release" ] || fail "stale handshake files"
        mkfifo "$release"
        exec 3<> "$release"
        "$@" --energy-ready "$ready" < "$release" &
        worker=$!
        while [ ! -f "$ready" ]; do
            kill -0 "$worker" 2> /dev/null || fail "bench exited before its ready signal"
            sleep "$sample_interval"
            if [ ! -f "$ready" ]; then take_sample; fi
        done
        # The bench has flushed its result and is blocked on the FIFO. Its PID remains attributable.
        kill -0 "$worker" 2> /dev/null || fail "bench died before its terminal sample"
        take_sample
        # Validate the terminal tasks attribution before releasing the bench's result.
        validate_capture "$capture" bench
        printf 'sampled\n' >&3
        exec 3>&-
        await_exit "$worker" || fail "bench did not exit after acknowledgement"
        wait "$worker" || fail "bench failed after its terminal sample"
        worker=""
        rm -f "$ready" "$release"
        ready=""; release=""
    else
        "$@" &
        worker=$!
        while kill -0 "$worker" 2> /dev/null; do sleep "$sample_interval"; take_sample; done
        wait "$worker" || fail "baseline command failed"
        worker=""
        take_sample
    fi
    stop_sampler || fail "sampler termination failed"
    validate_capture "$capture" "$kind"
    printf '\nDELIA_CAPTURE_OK\n' >> "$capture"
    active_capture=""
}
validate_capture() {
    python3 - "$1" "$2" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "tools")
from delialib.energy import parse
parse(Path(sys.argv[1]).read_text(), terminal_process="delia-speech-bench" if sys.argv[2] == "bench" else None)
PY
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
    load_settings "$root"
    models="${3:-${DELIA_MODELS_DIR:-$HOME/Library/Application Support/$identifier/models}}"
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
