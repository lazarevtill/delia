"""Delia's one check command: python tools/delia.py <command>. Standard library only."""
import argparse
import sys
from pathlib import Path

from delialib import config, docs, energy, fixtures, models, notice, note_handoff, rules, strings, transcription_evidence, version

ROOT = Path(__file__).resolve().parent.parent

# Each check is a module in tools/delialib/ with check(root) -> list of error lines.
CHECKS = [docs.check, strings.check, rules.check, fixtures.check, notice.check, config.check, version.check]


def _report(errors):
    for error in errors:
        print(error, file=sys.stderr)
    return 1 if errors else 0


def main(argv=None, root=ROOT):
    parser = argparse.ArgumentParser(prog="delia.py", description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    cmd = commands.add_parser("docs", help="check the docs and the generated index")
    cmd.add_argument("--write", action="store_true", help="regenerate docs/README.md first")
    cmd = commands.add_parser("outline", help="print the headings of a doc")
    cmd.add_argument("doc")
    commands.add_parser("strings", help="generate the typed string accessors from shared/strings/catalog.json")
    commands.add_parser("notice", help="generate NOTICE.md from shared/config/ported.json, shared/config/libraries.json and shared/config/models.json")
    cmd = commands.add_parser("models", help="fetch a model set from the selected model manifest, checking size and sha256")
    cmd.add_argument("set")
    cmd.add_argument("--manifest", help="model manifest; default: shared/config/models-mac.json on macOS, otherwise shared/config/models.json")
    cmd.add_argument("--dir", help="the models folder; default: DELIA_MODELS_DIR, else models/ in the data folder")
    cmd = commands.add_parser("energy", help="joules per subsystem of delia-speech-bench runs from powermetrics captures, each run's quiet baseline subtracted, and the median of the runs")
    cmd.add_argument("capture", nargs="+", help="pairs: a bench run's capture, then its baseline capture")
    cmd = commands.add_parser("evidence", help="check the Mac transcription evidence index and its artifacts: accepted, provisional or invalid")
    cmd.add_argument("index", help="the index; its artifacts are relative to its folder")
    cmd = commands.add_parser("note-handoff", help="review a selected local structured note handoff (development tool)")
    cmd.add_argument("note", type=Path, help="explicit saved note.json")
    cmd.add_argument("output", type=Path, help="new local JSON file; never replaces a file")
    cmd.add_argument("--line", action="append", default=[], help="explicit saved transcript line ID; repeat")
    cmd.add_argument("--pick-lines", action="store_true", help="pick transcript lines in a private interactive terminal; no other fields")
    cmd.add_argument("--notes", action="store_true", help="explicitly review and include all saved My notes")
    cmd.add_argument("--title", action="store_true", help="explicitly review and include title")
    cmd.add_argument("--speaker-names", action="store_true", help="explicitly include selected speakers' names")
    cmd.add_argument("--origin-identity", action="store_true", help="explicitly include private native note ID and source snapshot digest")
    commands.add_parser("check", help="run every check")
    args = parser.parse_args(argv)

    if args.command == "note-handoff":
        try:
            return note_handoff.command(args, root)
        except note_handoff.HandoffError as e:
            return _report([str(e)])
        except OSError:
            return _report(["Local handoff could not be read or saved"])
    if args.command == "docs":
        errors = docs.write_index(root) if args.write else []
        return _report(errors or docs.check(root))
    if args.command == "outline":
        try:
            text = docs.read(args.doc)
        except (OSError, ValueError) as e:
            return _report([f"{args.doc}: {getattr(e, 'strerror', None) or e}"])
        print("\n".join(docs.outline(text)))
        return 0
    if args.command == "strings":
        return _report(strings.write(root))
    if args.command == "notice":
        return _report(notice.write(root))
    if args.command == "energy":
        if len(args.capture) % 2:
            return _report(["energy takes pairs: a run's capture, then its baseline capture"])
        lines, errors = energy.medians(list(zip(args.capture[::2], args.capture[1::2])))
        print("\n".join(lines))
        return _report(errors)
    if args.command == "evidence":
        lines, errors = transcription_evidence.command(args.index, root / "shared" / "config")
        if lines:
            print("\n".join(lines))
        return _report(errors)
    if args.command == "models":
        return _report(models.fetch(root, args.dir or models.default_dir(root), args.set, manifest=args.manifest))
    # several checks read the same files, so one unreadable file would otherwise be several identical lines
    return _report(list(dict.fromkeys(error for check in CHECKS for error in check(root))))


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8")  # headings and errors may hold non-ASCII text
    sys.exit(main())
