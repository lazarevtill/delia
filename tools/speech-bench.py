#!/usr/bin/env python3
"""The Windows speech bench: one measurement per process through the opt-in test `speech_bench` of delia-speech,
built once in release; `report` prints the results as tables. See docs/development/hardware-tests.md.

  python tools/speech-bench.py run --engine parakeet|gigaam --mode load|transcribe --output <json>
      [--wav <wav> [--reference <txt>] | --manifest <manifest.json>] [--set-dir <folder>] [--max-chunk-seconds <s>]
  python tools/speech-bench.py report <json>...
"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "apps/windows"
TEST = "speech_bench"


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as source:
        for block in iter(lambda: source.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def git(*args):
    return subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True, check=True).stdout.strip()


def executable(messages):
    """The test executable of `speech_bench`, from cargo's JSON messages."""
    for line in messages.splitlines():
        message = json.loads(line) if line.startswith("{") else {}
        if message.get("reason") == "compiler-artifact" and message.get("executable") \
                and message["target"]["name"] == TEST:
            return Path(message["executable"])
    raise SystemExit(f"cargo built no {TEST} test executable")


def build():
    if not os.environ.get("SHERPA_ONNX_ARCHIVE_DIR"):
        raise SystemExit("SHERPA_ONNX_ARCHIVE_DIR is not set: see docs/operations/build.md")
    built = subprocess.run(["cargo", "test", "--release", "-p", "delia-speech", "--locked", "--test", TEST, "--no-run",
                            "--message-format=json"], cwd=APP, stdout=subprocess.PIPE, text=True, encoding="utf-8")
    if built.returncode != 0:
        raise SystemExit("the release build failed")
    return executable(built.stdout)


def request(args):
    """The test's request: every path absolute; the run's context names the tested commit and the inputs' hashes."""
    paths = {key: Path(value).resolve() for key in ("output", "wav", "reference", "manifest", "set_dir")
             if (value := getattr(args, key)) is not None}
    if paths["output"].exists():
        raise SystemExit(f"{paths['output']} exists: a result is never replaced")
    inputs = [paths[key] for key in ("wav", "reference", "manifest") if key in paths]
    if "manifest" in paths and (paths["manifest"].parent / "SHA256SUMS").is_file():
        inputs.append(paths["manifest"].parent / "SHA256SUMS")
    context = {"testedSHA": git("rev-parse", "HEAD"), "treeClean": git("status", "--porcelain") == "",
               "date": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
               "inputs": {str(path): sha256(path) for path in inputs}}
    names = {"set_dir": "setDir"}
    body = dict({"engine": args.engine, "mode": args.mode, "context": context},
                **{names.get(key, key): str(path) for key, path in paths.items()})
    if args.max_chunk_seconds is not None:
        body["maxChunkSeconds"] = args.max_chunk_seconds
    return body


def run(args):
    body = request(args)
    exe = build()
    env = dict(os.environ, DELIA_HW_TESTS="1", DELIA_BENCH=json.dumps(body))
    code = subprocess.run([str(exe), "--exact", TEST, "--ignored", "--nocapture", "--test-threads=1"], env=env).returncode
    if code != 0 or not Path(body["output"]).is_file():
        raise SystemExit(f"the run failed (exit {code}); it wrote no result")
    print(body["output"])


def pct(errors, words):
    return f"{100 * errors / words:.2f} % ({errors}/{words})"


def report(paths):
    """Markdown tables: one row per run, then each meeting run's languages and items."""
    results = [(Path(p).name, json.loads(Path(p).read_text(encoding="utf-8"))) for p in paths]
    out = ["| Run | Engine | Set | Mode | Chunk s | Load s | Ready s | Audio s | Decode s | Real-time factor "
           "| Decode CPU s | Process CPU s | Peak private MB | WER |",
           "|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|"]
    for name, r in results:
        timed = r["mode"] == "transcribe"
        wer = pct(r["wordErrors"], r["referenceWords"]) if "wordErrors" in r else (
            f"mean {100 * r['threeLanguageMean']:.2f} %" if r.get("threeLanguageMean") is not None else "")
        cells = [name, r["engine"], r["set"] or f"{r['setDir']} (explicit folder)", r["mode"],
                 f"{r['maxChunkSeconds']:g}", f"{r['loadSeconds']:.2f}", f"{r['readySeconds']:.2f}",
                 f"{r['audioSeconds']:.1f}" if timed else "", f"{r['decodeSeconds']:.2f}" if timed else "",
                 f"{r['realTimeFactor']:.1f}" if timed else "", f"{r['decodeCpuSeconds']:.2f}" if timed else "",
                 f"{r['cpuSeconds']:.2f}", f"{r['peakPrivateBytes'] / 2 ** 20:.0f}", wer]
        out.append("| " + " | ".join(cells) + " |")
    for name, r in results:
        if "languages" not in r:
            continue
        out += ["", f"{name}: per language (errors over normalized reference words, pooled)", "",
                "| Language | Items | WER | Insertions | Deletions | Substitutions |", "|---|---:|---|---:|---:|---:|"]
        # A result from before the breakdown was counted has only the error total: its breakdown shows as "–".
        out += [f"| {lang} | {s['items']} | {pct(s['wordErrors'], s['referenceWords'])} | "
                + " | ".join(str(s.get(kind, "–")) for kind in ("insertions", "deletions", "substitutions")) + " |"
                for lang, s in r["languages"].items()]
        mean = r["threeLanguageMean"]
        out += ["", f"Three-language mean: {'none' if mean is None else f'{100 * mean:.4f} %'}; "
                f"word-weighted: {100 * r['wordWeightedWER']:.2f} %", "",
                "| Item | Language | WER |", "|---|---|---|"]
        out += [f"| {i['id']} | {i['language']} | {pct(i['wordErrors'], i['referenceWords'])} |" for i in r["items"]]
    return "\n".join(out)


def main(argv):
    parser = argparse.ArgumentParser(description="The Windows speech bench (docs/development/hardware-tests.md).")
    sub = parser.add_subparsers(dest="command", required=True)
    r = sub.add_parser("run", help="one measurement in its own process")
    r.add_argument("--engine", choices=("parakeet", "gigaam"), required=True)
    r.add_argument("--mode", choices=("load", "transcribe"), required=True)
    r.add_argument("--output", required=True, help="the result JSON, which must not exist")
    r.add_argument("--wav")
    r.add_argument("--reference")
    r.add_argument("--manifest", help="a meeting set's manifest.json")
    r.add_argument("--set-dir", help="the engine's files from this folder, for a set not in models.json")
    r.add_argument("--max-chunk-seconds", type=float,
                   help="chunks of at most this many seconds instead of speech.json's, for measurement only")
    s = sub.add_parser("report", help="tables of results")
    s.add_argument("results", nargs="+")
    args = parser.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    if args.command == "run":
        run(args)
    else:
        print(report(args.results))


if __name__ == "__main__":
    main(sys.argv[1:])
