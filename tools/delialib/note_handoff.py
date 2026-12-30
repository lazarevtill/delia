"""Local development-only selected note handoff from saved native JSON snapshots."""

import hashlib
import json
import os
import re
import stat
import sys
import tempfile
import uuid
from datetime import datetime, timezone
from pathlib import Path


SCHEMA = "delia.note-handoff.v1"
IDENTIFIER = re.compile(r"[0-9A-Za-z-]{1,64}\Z")
LINE_FIELDS = {"id", "speaker", "startMs", "endMs", "text"}


class HandoffError(ValueError):
    """A safe diagnostic; never includes a native value or user path."""


def _object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise HandoffError("Duplicate JSON field")
        result[key] = value
    return result


def _constant(_value):
    raise HandoffError("Invalid JSON number")


def _load(raw):
    try:
        return json.loads(raw.decode("utf-8"), object_pairs_hook=_object, parse_constant=_constant)
    except (UnicodeError, json.JSONDecodeError, RecursionError) as exc:
        raise HandoffError("Invalid saved note JSON") from exc


def _identifier(value):
    if not isinstance(value, str) or IDENTIFIER.fullmatch(value) is None:
        raise HandoffError("Invalid source identifier")
    return value


def _text(value):
    if not isinstance(value, str):
        raise HandoffError("Expected saved text")
    try:
        value.encode("utf-8")
    except UnicodeError as exc:
        raise HandoffError("Invalid Unicode in selected text") from exc
    return value


def _absolute_time(value):
    if type(value) is not int or not 0 <= value <= 2**63 - 1:
        raise HandoffError("Invalid saved millisecond offset")
    return value


def _native(raw):
    """Read the supported ready snapshot shape; not a replacement native codec."""
    root = _load(raw)
    if not isinstance(root, dict):
        raise HandoffError("Invalid saved note shape")
    if "header" in root or "body" in root:
        if set(root) != {"header", "body"}:
            raise HandoffError("Invalid Mac envelope")
        header, body = root["header"], root["body"]
        platform = "mac"
    else:
        header = body = root
        platform = "windows-linux"
    if not isinstance(header, dict) or not isinstance(body, dict):
        raise HandoffError("Invalid saved note shape")
    schema = header.get("schemaVersion")
    supported = (2, 3, 4) if platform == "mac" else (4,)
    if type(schema) is not int or schema not in supported or header.get("status") != "ready":
        raise HandoffError("Only supported ready saved notes can be selected")
    _identifier(header.get("id"))
    if "myNotes" not in body or not isinstance(body["myNotes"], str):
        raise HandoffError("Missing saved notes field")
    edited = body.get("edited")
    if platform != "mac" and type(edited) is not bool:
        raise HandoffError("Invalid edited flag")
    if platform == "mac" and "edited" in body and (schema < 3 or type(edited) is not bool):
        raise HandoffError("Invalid Mac edited flag")
    if not isinstance(body.get("lines"), list) or not isinstance(body.get("speakers"), list):
        raise HandoffError("Missing saved transcript or speakers")
    return platform, schema, header, body


def _lines(body, selected_ids, include_names):
    ids = [_identifier(item) for item in selected_ids]
    if len(ids) != len(set(ids)):
        raise HandoffError("Select each transcript line once")
    speakers = {}
    for speaker in body["speakers"]:
        if not isinstance(speaker, dict):
            raise HandoffError("Invalid speaker record")
        identity = _identifier(speaker.get("id"))
        if identity in speakers:
            raise HandoffError("Duplicate speaker identifier")
        speakers[identity] = speaker
    found, seen, result = set(), set(), []
    requested = set(ids)
    for line in body["lines"]:
        if not isinstance(line, dict) or set(line) != LINE_FIELDS:
            raise HandoffError("Unsupported transcript line shape")
        identity = _identifier(line["id"])
        if identity in seen:
            raise HandoffError("Duplicate transcript line identifier")
        seen.add(identity)
        speaker = _identifier(line["speaker"])
        if speaker not in speakers:
            raise HandoffError("Unknown transcript speaker")
        start, end = _absolute_time(line["startMs"]), _absolute_time(line["endMs"])
        if end < start:
            raise HandoffError("Invalid saved millisecond range")
        if identity not in requested:
            continue
        found.add(identity)
        row = {
            "id": identity,
            "speaker": speaker,
            "startMs": start,
            "endMs": end,
            "text": _text(line["text"]),
        }
        if include_names:
            row["speakerName"] = _text(speakers[speaker].get("name"))
        result.append(row)
    if requested != found:
        raise HandoffError("A selected line is unavailable")
    return result, len(found) == len(seen)


def _sha(raw):
    return hashlib.sha256(raw).hexdigest()


def _json_bytes(value):
    # Escape control/non-ASCII characters in the exact preview and output; the decoded
    # text is preserved, while the terminal does not interpret arbitrary bidi controls.
    return (json.dumps(value, ensure_ascii=True, indent=2, allow_nan=False) + "\n").encode("ascii")


def prepare(raw, *, selected_ids=(), notes=False, title=False, speaker_names=False,
            origin_identity=False, artifact_id=None, observed_at=None):
    """Project only explicitly selected fields. No sidecar lookup or source mutation."""
    flags = (notes, title, speaker_names, origin_identity)
    if any(type(flag) is not bool for flag in flags):
        raise HandoffError("Selection flags must be explicit Booleans")
    if not isinstance(selected_ids, (list, tuple)):
        raise HandoffError("Expected explicit transcript line identifiers")
    if not selected_ids and not notes and not title:
        raise HandoffError("Select at least one content field")
    if speaker_names and not selected_ids:
        raise HandoffError("Speaker names require selected transcript lines")
    platform, schema, header, body = _native(raw)
    lines, all_selected = _lines(body, selected_ids, speaker_names)
    payload = {}
    if selected_ids:
        payload["transcript"] = {"lines": lines, "noteEdited": body.get("edited")}
    if notes:
        payload["myNotes"] = _text(body["myNotes"])
    if title:
        payload["title"] = _text(header.get("title"))
    origin = {
        "system": "delia",
        "sourcePlatform": platform,
        "nativeSchemaVersion": schema,
        "identityStatus": "withheld" if not origin_identity else "selected",
        "scopeNamespace": None,  # the native format does not establish deployment identity
    }
    if origin_identity:
        origin.update({
            "nativeNoteId": header["id"],
            "snapshotDigest": {"algorithm": "sha256", "value": _sha(raw),
                               "mediaType": "application/json; charset=utf-8"},
        })
    bundle = {
        "schema": SCHEMA,
        "artifactId": artifact_id or str(uuid.uuid4()),
        "observedAt": observed_at or datetime.now(timezone.utc).isoformat(),
        "origin": origin,
        "disclosure": {
            "transcript": ("selected" if all_selected else "partially_selected") if selected_ids else "withheld",
            "speakerNames": "selected" if speaker_names else "withheld",
            "myNotes": "selected" if notes else "withheld",
            "title": "selected" if title else "withheld",
            "sourceIdentity": "selected" if origin_identity else "withheld",
            "audio": "not_read",
            "summaryFollowUpsHighlights": "withheld",
            "meetingCalendarDeviceVoiceData": "withheld",
        },
        "payload": payload,
        "payloadDigest": {"algorithm": "sha256", "value": _sha(_json_bytes(payload)),
                          "representation": "delia.note-handoff.v1 pretty ASCII JSON payload plus LF"},
    }
    return _json_bytes(bundle)


def read_snapshot(path, limit):
    """Open only an explicitly selected regular file and read at most limit+1 bytes."""
    path = Path(path)
    if path.is_symlink() or not stat.S_ISREG(path.stat().st_mode):
        raise HandoffError("Choose a regular saved note file, not a link")
    with path.open("rb") as source:
        if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
            raise HandoffError("Choose a regular saved note file")
        raw = source.read(limit + 1)
    if len(raw) > limit:
        raise HandoffError("Saved note exceeds handoff input budget")
    return raw


def save_new(path, data):
    """Publish a complete local file without replacing any existing destination."""
    path = Path(path)
    temporary = None
    published = False
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".handoff-", delete=False) as out:
            temporary = Path(out.name)
            out.write(data)
            out.flush()
            os.fsync(out.fileno())
        # Atomic no-clobber publication on filesystems supporting hard links. If unavailable,
        # refuse rather than falling back to a replacing rename or a partial output.
        os.link(temporary, path)
        published = True
    finally:
        if temporary is not None:
            try:
                temporary.unlink()
            except OSError as exc:
                if published:
                    raise HandoffError("Complete output saved; staging cleanup failed. Do not retry.") from exc
                raise HandoffError("Staging cleanup failed; no output published") from exc


def export_reviewed(note, output, *, source_limit, bundle_limit, review,
                    expected_source_sha256=None, **selection):
    """Review the exact bytes before local publication, rechecking the source snapshot."""
    note, output = Path(note), Path(output)
    if note.resolve() == output.resolve():
        raise HandoffError("Choose a new output file, not the saved note")
    if output.exists() or output.is_symlink():
        raise HandoffError("Choose an unused output file")
    raw = read_snapshot(note, source_limit)
    if expected_source_sha256 is not None and _sha(raw) != expected_source_sha256:
        raise HandoffError("Saved note changed during selection; select again")
    data = prepare(raw, **selection)
    if len(data) > bundle_limit:
        raise HandoffError("Selected handoff exceeds output budget")
    expected = _sha(data)
    if review(data, expected) != f"EXPORT {expected}":
        return False
    if read_snapshot(note, source_limit) != raw:
        raise HandoffError("Saved note changed during review; select again")
    save_new(output, data)
    return True


def command(args, root):
    """Explicit terminal review only; no unattended save or provider calls."""
    if not sys.stdin.isatty() or not sys.stdout.isatty():
        raise HandoffError("Handoff requires an interactive terminal for private review")
    if args.note.name != "note.json":
        raise HandoffError("Select one saved note.json")
    settings = json.loads((root / "shared/config/note-handoff.json").read_text(encoding="utf-8"))

    selected_ids, expected_source = args.line, None
    if getattr(args, "pick_lines", False):
        if any((args.line, args.notes, args.title, args.speaker_names, args.origin_identity)):
            raise HandoffError("Line picker cannot combine with other selection flags")
        # Refuse an existing destination before presenting even a local transcript snippet.
        if args.note.resolve() == args.output.resolve() or args.output.exists() or args.output.is_symlink():
            raise HandoffError("Choose an unused output file")
        from .note_handoff_picker import pick_lines
        selection = pick_lines(args.note, settings)
        if selection is None:
            print("Cancelled; no output saved.")
            return 0
        selected_ids, expected_source = selection

    def review(data, expected):
        print(data.decode("ascii"), end="")
        print("Review the exact selected local file, including any repeated private information.")
        print(f"Destination (new file): {str(args.output)!r}")
        print("Use trusted local parent directories and a non-synced destination. This does not authorize sharing or importing.")
        print("Type EXPORT followed by this exact file SHA-256 to save, or cancel:")
        print(expected)
        try:
            return input()
        except (EOFError, KeyboardInterrupt):
            return None

    saved = export_reviewed(
        args.note, args.output, source_limit=settings["maxSourceBytes"],
        bundle_limit=settings["maxBundleBytes"], review=review,
        expected_source_sha256=expected_source,
        selected_ids=selected_ids, notes=args.notes, title=args.title,
        speaker_names=args.speaker_names, origin_identity=args.origin_identity,
    )
    print("Saved new local handoff." if saved else "Cancelled; no output saved.")
    return 0
