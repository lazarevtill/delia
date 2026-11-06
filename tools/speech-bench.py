"""Throwaway Windows speech bench of the spike/speech-bench branch; never merged.

Runs the ignored test `engine::bench::speech_bench` of delia-speech one process at a time, then tabulates the JSON
results. Every path comes from the command line; the fixtures come from this checkout.

  python -I tools/speech-bench.py run --exe <delia_speech test exe> --out <dir> --engine v3|ultra|gigaam
      --models <folder of the four files> --phase load|fixtures|meetings [--meetings <folder>] [--runs N] [--start K]
  python -I tools/speech-bench.py report --out <dir> [--label <text for audio that is not byte-verified>]
"""
import argparse
import json
import os
import statistics
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = [("librispeech-6930-75918", "en"), ("fleurs-es", "es"), ("fleurs-ru", "ru")]
KIND = {"v3": "parakeet", "ultra": "parakeet", "gigaam": "gigaam"}
LANGS = {"v3": ("en", "es", "ru"), "ultra": ("en", "es", "ru"), "gigaam": ("ru",)}
TEST = "engine::bench::speech_bench"


def run_one(a, name, mode, items=None):
    out = a.out / f"{name}.json"
    if out.exists():
        sys.exit(f"{out} exists; results are never overwritten")
    env = dict(os.environ, DELIA_HW_TESTS="1", DELIA_BENCH_ENGINE=KIND[a.engine], DELIA_BENCH_MODELS=str(a.models),
               DELIA_BENCH_MODE=mode, DELIA_BENCH_OUT=str(out), DELIA_BENCH_LOADS="2")
    if items is not None:
        path = a.out / f"{name}.items.json"
        path.write_text(json.dumps(items, indent=1) + "\n", encoding="utf-8", newline="\n")
        env["DELIA_BENCH_ITEMS"] = str(path)
    with open(a.out / f"{name}.log", "wb") as log:
        code = subprocess.run([str(a.exe), "--exact", TEST, "--ignored", "--nocapture", "--test-threads=1"],
                              env=env, stdout=log, stderr=subprocess.STDOUT).returncode
    print(name, "exit", code, flush=True)
    if code != 0 or not out.exists():
        sys.exit(f"{name} failed: see {a.out / (name + '.log')}")


def run(a):
    a.out.mkdir(parents=True, exist_ok=True)
    for r in range(a.start, a.start + a.runs):
        if a.phase == "load":
            run_one(a, f"{a.engine}-load-run{r}", "load")
        elif a.phase == "fixtures":
            for fixture, lang in FIXTURES:
                if lang in LANGS[a.engine]:
                    base = ROOT / "shared/fixtures/speech" / fixture
                    item = {"id": fixture, "language": lang, "wav": str(base) + ".wav", "reference": str(base) + ".txt"}
                    run_one(a, f"{a.engine}-fixture-{fixture}-run{r}", "transcribe", [item])
        else:
            manifest = json.loads((a.meetings / "manifest.json").read_text(encoding="utf-8"))
            items = [{"id": m["id"], "language": m["language"], "wav": str(a.meetings / (m["id"] + ".wav")),
                      "reference": str(a.meetings / (m["id"] + ".txt"))}
                     for m in manifest["items"] if m["language"] in LANGS[a.engine]]
            run_one(a, f"{a.engine}-meetings-run{r}", "transcribe", items)


def med(xs):
    return statistics.median(xs) if xs else float("nan")


def pct(e, w):
    return f"{100 * e / w:.2f} % ({e}/{w})"


def report(a):
    res = {p.stem: json.loads(p.read_text(encoding="utf-8")) for p in sorted(a.out.glob("*-run*.json"))
           if not p.name.endswith(".items.json")}
    engines = [e for e in ("v3", "ultra", "gigaam") if any(k.startswith(e + "-") for k in res)]
    runs = lambda prefix: [v for k, v in res.items() if k.startswith(prefix + "-run")]
    o = []
    any_run = next(iter(res.values()))
    o.append(f"Threads passed to sherpa-onnx: **{any_run['threads']}** (speech.json `threads`, capped by "
             f"{any_run['logicalProcessors']} logical processors). Release build. RTF = decode wall time / audio "
             "seconds (smaller is faster); the Mac's RTF is the inverse.\n")

    o.append("### Load\n")
    o.append("| Engine | Runs | First load in a fresh process, s (median; all) | Second load, same process, s (median) | "
             "First decode of 0.3 s after load, s (median) | Load CPU s, first load (median) |")
    o.append("|---|---:|---|---:|---:|---:|")
    for e in engines:
        rs = runs(f"{e}-load")
        if not rs:
            continue
        first = [r["loads"][0]["loadSeconds"] for r in rs]
        second = [r["loads"][1]["loadSeconds"] for r in rs]
        ready = [x["firstDecodeSeconds"] for r in rs for x in r["loads"]]
        cpu = [r["loads"][0]["loadCpuSeconds"] for r in rs]
        o.append(f"| {e} | {len(rs)} | {med(first):.2f} ({', '.join(f'{x:.2f}' for x in first)}) | {med(second):.2f} | "
                 f"{med(ready):.3f} | {med(cpu):.2f} |")

    o.append("\n### Fixtures (verified inputs; one process per fixture and run)\n")
    o.append("| Engine | Fixture | WER | Same in every run | Audio s | Decode s (median) | RTF (median) | Decode CPU s "
             "(median) | Process CPU s (median) | Load s (median) | Peak private MB (median) | Runs |")
    o.append("|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    fixture_wer = {}
    for e in engines:
        for fixture, lang in FIXTURES:
            rs = runs(f"{e}-fixture-{fixture}")
            if not rs:
                continue
            items = [r["items"][0] for r in rs]
            if any(i.get("failed") for i in items):
                o.append(f"| {e} | {fixture} | FAILED | | | | | | | | | {len(rs)} |")
                continue
            errs = {i["errors"] for i in items}
            i0 = items[0]
            fixture_wer[(e, lang)] = (i0["errors"], i0["referenceWords"])
            o.append(f"| {e} | {fixture} | {pct(i0['errors'], i0['referenceWords'])} | {'yes' if len(errs) == 1 else sorted(errs)} | "
                     f"{i0['audioSeconds']:.2f} | {med([i['decodeSeconds'] for i in items]):.3f} | "
                     f"{med([i['rtf'] for i in items]):.4f} | {med([i['decodeCpuSeconds'] for i in items]):.2f} | "
                     f"{med([r['processCpuSeconds'] for r in rs]):.2f} | {med([r['loadSeconds'] for r in rs]):.2f} | "
                     f"{med([r['peakPrivateBytes'] for r in rs]) / 2**20:.0f} | {len(rs)} |")

    meet = {e: runs(f"{e}-meetings") for e in engines}
    meet = {e: rs for e, rs in meet.items() if rs}
    lang_wer = {}
    if meet:
        label = f" ({a.label})" if a.label else ""
        o.append(f"\n### Meetings per language{label}\n")
        o.append("Language WER = sum of errors / sum of normalized reference words; never the mean of item rates.\n")
        o.append("| Engine | Language | Items | Audio s | WER | Decode s | RTF | Decode CPU s | Runs, same errors |")
        o.append("|---|---|---:|---:|---|---:|---:|---:|---|")
        for e, rs in meet.items():
            for lang in LANGS[e]:
                per_run = []
                for r in rs:
                    its = [i for i in r["items"] if i["language"] == lang]
                    if any(i.get("failed") for i in its):
                        per_run.append(None)
                        continue
                    per_run.append((sum(i["errors"] for i in its), sum(i["referenceWords"] for i in its),
                                    sum(i["audioSeconds"] for i in its), sum(i["decodeSeconds"] for i in its),
                                    sum(i["decodeCpuSeconds"] for i in its), len(its)))
                if None in per_run:
                    o.append(f"| {e} | {lang} | FAILED item(s) | | | | | | |")
                    continue
                e0, w0, audio, _, _, n = per_run[0]
                dec = med([p[3] for p in per_run])
                lang_wer[(e, lang)] = (e0, w0)
                same = len({p[0] for p in per_run}) == 1
                o.append(f"| {e} | {lang} | {n} | {audio:.1f} | {pct(e0, w0)} | {dec:.2f} | {dec / audio:.4f} | "
                         f"{med([p[4] for p in per_run]):.2f} | {len(per_run)}, {'yes' if same else 'no'} |")
        o.append("\n| Engine | Three-language mean (en, es, ru equal weight) | Word-weighted WER |")
        o.append("|---|---|---|")
        for e in meet:
            if all((e, l) in lang_wer for l in ("en", "es", "ru")):
                mean = statistics.mean(100 * lang_wer[(e, l)][0] / lang_wer[(e, l)][1] for l in ("en", "es", "ru"))
                te = sum(lang_wer[(e, l)][0] for l in ("en", "es", "ru"))
                tw = sum(lang_wer[(e, l)][1] for l in ("en", "es", "ru"))
                o.append(f"| {e} | {mean:.4f} % | {pct(te, tw)} |")

        o.append("\n### Meeting processes (one per engine and run, all of its items; peak includes the longest item's "
                 "samples as f32)\n")
        o.append("| Engine | Run | Load s | Warm-up s | Decode s, all items | Process CPU s | Peak private MB | "
                 "Peak working set MB |")
        o.append("|---|---:|---:|---:|---:|---:|---:|---:|")
        for e, rs in meet.items():
            for k, r in enumerate(rs, 1):
                o.append(f"| {e} | {k} | {r['loadSeconds']:.2f} | {r['warmupSeconds']:.3f} | "
                         f"{sum(i['decodeSeconds'] for i in r['items']):.2f} | {r['processCpuSeconds']:.2f} | "
                         f"{r['peakPrivateBytes'] / 2**20:.0f} | {r['peakWorkingSetBytes'] / 2**20:.0f} |")

        o.append("\n### Meetings per item (run 1)\n")
        cols = list(meet)
        o.append("| Item | Lang | Audio s | Ref words | " + " | ".join(f"{e} WER | {e} RTF" for e in cols) + " |")
        o.append("|---|---|---:|---:|" + "---|---:|" * len(cols))
        first = {e: {i["id"]: i for i in rs[0]["items"]} for e, rs in meet.items()}
        base = next(iter(first.values()))
        for item_id in [i["id"] for i in meet[cols[0]][0]["items"]] + [
                i for e in cols[1:] for i in first[e] if i not in first[cols[0]]]:
            ref = next(first[e][item_id] for e in cols if item_id in first[e])
            cells = []
            for e in cols:
                i = first[e].get(item_id)
                cells.append("–|–" if i is None else ("FAILED|" if i.get("failed") else
                             f"{pct(i['errors'], i['referenceWords'])}|{i['rtf']:.4f}"))
            o.append(f"| {item_id} | {ref['language']} | {ref['audioSeconds']:.1f} | {ref['referenceWords']} | "
                     + " | ".join(c.replace("|", " | ") for c in cells) + " |")

    o.append("\n### Decision operands (Mac rules, docs/development/hardware-tests.md)\n")
    for e in ("v3", "ultra"):
        if (e, "en") in fixture_wer:
            en, es = fixture_wer[(e, "en")], fixture_wer.get((e, "es"))
            o.append(f"- {e}: English R7 {pct(*en)} ≤ 6 %: **{'pass' if en[0] / en[1] <= 0.06 else 'FAIL'}**; Spanish "
                     f"R10 {pct(*es)} ≤ 10 %: **{'pass' if es[0] / es[1] <= 0.10 else 'FAIL'}**; R11 word times: not "
                     "measured on Windows.")
    if ("gigaam", "ru") in fixture_wer:
        g = fixture_wer[("gigaam", "ru")]
        o.append(f"- gigaam: Russian R9 {pct(*g)} ≤ 12 %: **{'pass' if g[0] / g[1] <= 0.12 else 'FAIL'}**.")
    means = {}
    for e in ("v3", "ultra"):
        if all((e, l) in lang_wer for l in ("en", "es", "ru")):
            means[e] = statistics.mean(100 * lang_wer[(e, l)][0] / lang_wer[(e, l)][1] for l in ("en", "es", "ru"))
    if len(means) == 2:
        d = means["v3"] - means["ultra"]
        lead = "ultra" if d > 0 else "v3"
        o.append(f"- Three-language mean: v3 {means['v3']:.4f} %, ultra {means['ultra']:.4f} %; {lead} leads by "
                 f"{abs(d):.4f} points: {'within' if abs(d) <= 0.5 else 'beyond'} the 0.5-point tie threshold.")
    if ("gigaam", "ru") in lang_wer:
        g = 100 * lang_wer[("gigaam", "ru")][0] / lang_wer[("gigaam", "ru")][1]
        for e in ("v3", "ultra"):
            if (e, "ru") in lang_wer and (e, "ru") in fixture_wer:
                p = 100 * lang_wer[(e, "ru")][0] / lang_wer[(e, "ru")][1]
                f = 100 * fixture_wer[(e, "ru")][0] / fixture_wer[(e, "ru")][1]
                ok = p <= g + 2 and f <= 12
                o.append(f"- Russian guard, {e}: meeting {p:.4f} % ≤ GigaAM {g:.4f} % + 2 = {g + 2:.4f} %: "
                         f"**{'yes' if p <= g + 2 else 'no'}**; FLEURS ru {f:.2f} % ≤ 12 %: **{'yes' if f <= 12 else 'no'}**"
                         f" → Russian {'stays on Parakeet' if ok else 'goes to GigaAM'} for {e}.")
    print("\n".join(o))


p = argparse.ArgumentParser()
sub = p.add_subparsers(dest="cmd", required=True)
r = sub.add_parser("run")
r.add_argument("--exe", type=Path, required=True)
r.add_argument("--out", type=Path, required=True)
r.add_argument("--engine", choices=KIND, required=True)
r.add_argument("--models", type=Path, required=True)
r.add_argument("--phase", choices=("load", "fixtures", "meetings"), required=True)
r.add_argument("--meetings", type=Path)
r.add_argument("--runs", type=int, default=1)
r.add_argument("--start", type=int, default=1, help="the first run number")
s = sub.add_parser("report")
s.add_argument("--out", type=Path, required=True)
s.add_argument("--label", default="")
args = p.parse_args()
sys.stdout.reconfigure(encoding="utf-8", newline="\n")
run(args) if args.cmd == "run" else report(args)
