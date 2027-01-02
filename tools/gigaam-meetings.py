#!/usr/bin/env python3
"""Decode Delia's exported Russian chunks in an isolated reference-only sherpa environment.

No scoring, network or product integration. See docs/development/hardware-tests.md.
"""
import argparse
import array
import hashlib
import importlib.metadata
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import wave


def sha256(path):
    with open(path, "rb") as source:
        digest = hashlib.sha256()
        for block in iter(lambda: source.read(1 << 20), b""):
            digest.update(block)
        return digest.hexdigest()


def absolute(value):
    if not isinstance(value, (str, Path)) or not Path(value).is_absolute() or "\0" in str(value):
        raise ValueError("every path must be absolute")
    return Path(value)


def verify(path, expected):
    path = absolute(path)
    if not path.is_file() or sha256(path) != expected:
        raise ValueError("input or model hash mismatch")
    return path


def integer(value, minimum=0):
    if type(value) is not int or value < minimum:
        raise ValueError("invalid sample count, sequence or thread count")
    return value


def read_chunk(chunk):
    path = verify(chunk["wav"], chunk["sha256"])
    with wave.open(str(path), "rb") as source:
        if (source.getnchannels(), source.getsampwidth(), source.getframerate(), source.getcomptype()) != (1, 2, 16000, "NONE"):
            raise ValueError("chunk must be mono 16 kHz PCM16")
        count = integer(chunk["samples"], 1)
        if source.getnframes() != count:
            raise ValueError("chunk length differs from the export")
        data = source.readframes(count)
        if len(data) != 2 * count:
            raise ValueError("truncated chunk")
    pcm = array.array("h", data)
    if sys.byteorder != "little":
        pcm.byteswap()
    samples = [x / 32768 for x in pcm]
    samples.extend([0.0] * max(0, integer(chunk["minDecodeSamples"], 1) - count))
    return samples


def atomic_json(path, value):
    if path.exists() or path.is_symlink():
        raise FileExistsError("output already exists")
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                         prefix="." + path.name + ".", delete=False) as out:
            temporary = Path(out.name)
            json.dump(value, out, ensure_ascii=False, indent=2, sort_keys=True, allow_nan=False)
            out.write("\n")
            out.flush()
            os.fsync(out.fileno())
        # A hard link publishes a complete file and refuses a race that creates the destination.
        os.link(temporary, path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def run(jobs_path, models, model_set, output, *, recognizer_factory=None, wheel_version=None, core_version=None, processors=None):
    jobs_path, models, output = map(absolute, (jobs_path, models, output))
    if output.exists() or output.is_symlink():
        raise FileExistsError("output already exists")
    if model_set not in ("gigaam-v3-e2e-rnnt", "gigaam-v3-rnnt"):
        raise ValueError("unknown reference model set")
    jobs_hash = sha256(jobs_path)
    jobs = json.loads(jobs_path.read_text(encoding="utf-8"))
    if jobs["schema"] != 1 or not re.fullmatch(r"[0-9a-f]{40}", jobs["testedSHA"]):
        raise ValueError("invalid jobs schema or tested SHA")
    verify(jobs["manifest"], jobs["manifestSha256"])
    config_path = verify(jobs["speechConfig"], jobs["speechConfigSha256"])
    config = json.loads(config_path.read_text(encoding="utf-8"))
    if not jobs["inputHashes"] or not jobs["items"]:
        raise ValueError("empty input hashes or jobs")
    for path, digest in jobs["inputHashes"].items():
        verify(path, digest)
    configured = integer(config["threads"], 1)
    if jobs["threads"] != configured:
        raise ValueError("thread count differs from speech config")
    engine = config["engines"]["mac"]["gigaam"]
    minimum = int(engine.get("minDecodeSeconds", config["minDecodeSeconds"]) * 16000)
    maximum = int(engine["maxChunkSeconds"] * 16000)
    ids = set()
    for item in jobs["items"]:
        if not re.fullmatch(r"[A-Za-z0-9_-]+", item["id"]) or item["id"].lower() in ids:
            raise ValueError("invalid or duplicate item id")
        ids.add(item["id"].lower())
        last_end = 0
        for sequence, chunk in enumerate(item["chunks"]):
            if integer(chunk["sequence"]) != sequence or integer(chunk["offset"]) < last_end:
                raise ValueError("chunks are out of order")
            count = integer(chunk["samples"], 1)
            if count > maximum or chunk["minDecodeSamples"] != minimum:
                raise ValueError("chunk plan or padding differs from speech config")
            last_end = chunk["offset"] + count
            read_chunk(chunk)  # Validate every chunk before constructing the recognizer.
    checkout = absolute(jobs["checkout"])
    manifest = checkout / ("shared/config/gigaam-reference-models.json" if model_set == "gigaam-v3-e2e-rnnt"
                           else "_prive/gate/gigaam-rnnt-models.json")
    rows = json.loads(manifest.read_text(encoding="utf-8"))
    required = ("encoder.int8.onnx", "decoder.onnx", "joiner.onnx", "tokens.txt")
    model_hashes = {}
    for name in required:
        matches = [r for r in rows if r["name"] == f"{model_set}/{name}"]
        if len(matches) != 1:
            raise ValueError("missing or duplicate model row")
        row = matches[0]
        path = verify(models / model_set / name, row["sha256"])
        if path.stat().st_size != row["size"]:
            raise ValueError("model size mismatch")
        model_hashes[name] = row["sha256"]
    requirements = (checkout / "shared/config/gigaam-reference-requirements.txt").read_text(encoding="utf-8")

    def verify_version(package, installed):
        pins = re.findall(rf"^{re.escape(package)}==(\S*)", requirements, re.MULTILINE)
        if len(pins) != 1 or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", pins[0]):
            raise ValueError(f"the reference requirements pin no single {package}")
        if installed is None:
            installed = importlib.metadata.version(package)
        if installed != pins[0]:
            raise ValueError(f"the reference requires {package}=={pins[0]}")
        return installed

    wheel_version = verify_version("sherpa-onnx", wheel_version)
    core_version = verify_version("sherpa-onnx-core", core_version)
    if core_version != wheel_version:
        raise ValueError("sherpa-onnx-core must match the reference wheel")
    if recognizer_factory is None:
        import sherpa_onnx
        recognizer_factory = sherpa_onnx.OfflineRecognizer.from_transducer
    recognizer = recognizer_factory(
        encoder=str(models / model_set / required[0]), decoder=str(models / model_set / required[1]),
        joiner=str(models / model_set / required[2]), tokens=str(models / model_set / required[3]),
        model_type="nemo_transducer", provider="cpu", decoding_method="greedy_search",
        num_threads=max(1, min(configured, processors if processors is not None else (os.cpu_count() or 1))),
    )
    items = []
    for item in jobs["items"]:
        chunks = []
        for chunk in item["chunks"]:
            stream = recognizer.create_stream()
            stream.accept_waveform(16000, read_chunk(chunk))
            recognizer.decode_stream(stream)
            text = stream.result.text
            if not isinstance(text, str):
                raise ValueError("the decoder gave no text result")
            chunks.append({**{k: chunk[k] for k in ("sequence", "offset", "samples", "minDecodeSamples", "sha256")},
                           "status": "ok", "text": text})
        items.append({"id": item["id"], "text": " ".join(c["text"] for c in chunks), "chunks": chunks})
    result = {k: jobs[k] for k in ("testedSHA", "manifestSha256", "speechConfigSha256", "inputHashes")}
    result.update(jobs=str(jobs_path), jobsSha256=jobs_hash, modelSet=model_set, wheelVersion=wheel_version,
                  coreWheelVersion=core_version, pythonVersion=sys.version,
                  modelManifest=str(manifest), modelManifestSha256=sha256(manifest),
                  modelHashes=model_hashes, items=items)
    atomic_json(output, result)
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("jobs", "models", "set", "output"):
        parser.add_argument("--" + name, required=True)
    args = parser.parse_args(argv)
    try:
        run(args.jobs, args.models, args.set, args.output)
    except Exception as error:
        # No decoded content or dependency diagnostics in command errors.
        print(f"gigaam-meetings: {type(error).__name__}; no hypotheses artifact", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
