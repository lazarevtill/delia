#!/bin/bash
# Owner-only battery energy of the whole Mac transcription path, each run with its own quiet baseline
# (docs/development/hardware-tests.md#mac-transcription-energy). The owner authenticates before this script; it never
# prompts and never suggests a command. Sourcing it defines its functions without running anything.
# Usage: DELIA_HW_TESTS=1 transcription-energy.sh <english|russian|capture|hidden> <wav> [models folder]
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/speech-energy.sh"
validate_capture() {
    python3 - "$1" "$2" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "tools")
from delialib.energy import parse
parse(Path(sys.argv[1]).read_text(), terminal_process="delia-transcription-bench" if sys.argv[2] == "bench" else None)
PY
}
transcription_main() {
    cd "$(dirname "${BASH_SOURCE[0]}")/../../.."
    [ "${DELIA_HW_TESTS:-}" = 1 ] || fail "hardware-opt-in-required"
    [ -z "$(git status --porcelain)" ] || fail "dirty-checkout"
    [ "$#" -ge 2 ] || fail "usage: transcription-energy.sh <english|russian|capture|hidden> <wav> [models folder]"
    local workload=$1 wav models gate capture_seconds bench baseline capture run arm
    case "$workload" in english | russian | capture | hidden) ;; *) fail "invalid-workload" ;; esac
    wav=$(python3 -I -c 'import pathlib,sys;print(pathlib.Path(sys.argv[1]).resolve(strict=True))' "$2") || fail "missing-wav"
    load_settings "$PWD"
    models=${3:-${DELIA_MODELS_DIR:-$HOME/Library/Application Support/$identifier/models}}
    sudo -n true 2> /dev/null || fail "owner-authorization-unavailable"
    pmset -g batt | grep -q "'Battery Power'" || fail "battery-required"
    [ -d "$models" ] || fail "missing-models"
    models=$(cd "$models" && pwd)
    swift build --package-path apps/mac/Packages/DeliaKit -c release -Xswiftc -DDELIA_MEASUREMENTS --product delia-transcription-bench
    bench="$(swift build --package-path apps/mac/Packages/DeliaKit -c release -Xswiftc -DDELIA_MEASUREMENTS --show-bin-path)/delia-transcription-bench"
    [ -x "$bench" ] || fail "bench-not-built"
    [ -z "$(git status --porcelain)" ] || fail "build-changed-checkout"
    gate="$PWD/_prive/transcription/$(git rev-parse HEAD)/energy/$workload"
    [ ! -e "$gate" ] || fail "evidence-already-exists"
    mkdir -p "$gate"
    samplers=cpu_power,gpu_power,ane_power,tasks
    capture_seconds=$(python3 -I -c 'import json;print(json.load(open("shared/config/transcription-mac.json"))["measurement"]["captureSeconds"])')
    initialize_capture
    pairs=()
    for run in $(seq 1 "$runs"); do
        # The hidden hour alternates which arm goes first; every other workload has one arm.
        case "$workload" in
            hidden) if [ $((run % 2)) = 1 ]; then arms="true false"; else arms="false true"; fi ;;
            *) arms=one ;;
        esac
        for arm in $arms; do
            baseline="$gate/baseline-$run-$arm.txt"; capture="$gate/run-$run-$arm.txt"
            echo "transcription-energy.sh: quiet baseline $run of $runs for $seconds_baseline s; touch nothing"
            sample baseline "$baseline" sleep "$seconds_baseline"
            args=(--checkout "$PWD" --models "$models" --work "$gate/work-$run-$arm" --output "$gate/result-$run-$arm.json")
            case "$workload" in
                english | russian) args=(file-run "${args[@]}" --microphone "$wav" --system "$wav") ;;
                capture) args=(live-capture "${args[@]}" --seconds "$capture_seconds" --permissions-already-granted true --microphone "$wav") ;;
                hidden) args=(hidden-recording "${args[@]}" --microphone "$wav" --system "$wav" --control "$arm") ;;
            esac
            sample bench "$capture" "$bench" "${args[@]}"
            pairs+=("$capture" "$baseline")
        done
    done
    python3 - "$gate" "$workload" "${pairs[@]}" <<'PY'
from pathlib import Path
import re, sys
sys.path.insert(0, "tools")
from delialib.energy import medians, report
gate, workload, files = Path(sys.argv[1]), sys.argv[2], sys.argv[3:]
pairs = list(zip(files[0::2], files[1::2]))
arms = {"one": pairs} if workload != "hidden" else {arm: [p for p in pairs if p[0].endswith(f"-{arm}.txt")] for arm in ("true", "false")}
out = []
for arm, chosen in arms.items():
    lines, errors = medians(chosen, process="delia-transcription-bench")
    if errors:
        raise SystemExit("transcription-energy-invalid")
    out += [f"arm {arm}:" if workload == "hidden" else "runs:"] + lines
if workload == "hidden":
    # Each pair's arms checked, then the signed hidden-minus-alone net energy per recording hour, never clipped, and
    # the verdict against the predeclared precision budget: a noisy interval is inconclusive, never a pass.
    import json
    from delialib.energy import hidden_arm_errors, hidden_verdict
    bench = json.loads(Path("shared/config/transcription-bench-mac.json").read_text())
    record_seconds, budget = bench["recordSeconds"], bench["maximumUncertaintyWhPerHour"]
    net = lambda path, base: float(re.search(r"net (-?\d+\.\d+) J$", report(path, base, "delia-transcription-bench")[0][-1]).group(1))
    differences = []
    for run in sorted({re.search(r"run-(\d+)-", p[0]).group(1) for p in pairs}, key=int):
        arms = {arm: json.loads((gate / f"result-{run}-{arm}.json").read_text())["result"] for arm in ("true", "false")}
        errors = hidden_arm_errors(arms["true"], arms["false"], record_seconds)
        if errors:
            raise SystemExit("hidden-pair-invalid: pair " + run + ": " + "; ".join(errors))
        hidden = next(p for p in pairs if p[0].endswith(f"run-{run}-false.txt"))
        control = next(p for p in pairs if p[0].endswith(f"run-{run}-true.txt"))
        differences.append((net(*hidden) - net(*control)) / record_seconds)
        out.append(f"pair {run}: hidden minus recording alone {differences[-1]:.4f} Wh per recording hour")
    verdict, mean, half = hidden_verdict(differences, budget)
    if verdict == "invalid":
        raise SystemExit("hidden-pairs-invalid")
    out.append(f"verdict {verdict}: mean {mean:.4f} Wh/h, 95 % half-width {half:.4f} Wh/h, budget {budget} Wh/h")
(gate / "energy.txt").write_text("\n".join(out) + "\n")
print("\n".join(out))
PY
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then transcription_main "$@"; fi
