"""Private interactive transcript-line picker; final review/save remains in note_handoff."""
import json
import re

from . import note_handoff as handoff


_NUMBER = re.compile(r"[1-9][0-9]{0,8}\Z")


def _print_page(lines, first, page_size, chars, selected):
    last = min(first + page_size, len(lines))
    print(f"Transcript lines {first + 1} to {last} of {len(lines)}. Selected {len(selected)}.")
    for index in range(first, last):
        line = lines[index]
        text = handoff._text(line["text"])
        snippet = json.dumps(text[:chars], ensure_ascii=True)
        suffix = " (preview shortened)" if len(text) > chars else ""
        mark = "selected" if index in selected else "not selected"
        # IDs and offsets were validated; escaping text and its ID keeps terminal control
        # characters (including bidi controls) out of the display. No title/name/sidecar.
        identity = json.dumps(line["id"], ensure_ascii=True)
        print(f"{index + 1}. [{mark}] {identity} ({line['startMs']} to {line['endMs']} ms) {snippet}{suffix}")
    print("Commands: add NUMBER [NUMBER...], remove NUMBER [NUMBER...], next, back, review, cancel")


def _numbers(words, first, last, selected, adding):
    if not words or any(_NUMBER.fullmatch(word) is None for word in words):
        return None
    numbers = {int(word) - 1 for word in words}
    # Add only from the displayed page, so the operator can see a local snippet.
    # Remove can refer to an earlier selected row, without exposing its text again.
    if adding and any(number < first or number >= last for number in numbers):
        return None
    if not adding and not numbers.issubset(selected):
        return None
    return numbers


def pick_lines(note, settings):
    """Return explicit line IDs and exact observed snapshot digest, or None on cancel."""
    page_size = settings["pickerPageSize"]
    chars = settings["pickerPreviewCharacters"]
    if type(page_size) is not int or page_size <= 0 or type(chars) is not int or chars <= 0:
        raise handoff.HandoffError("Invalid local picker settings")
    raw = handoff.read_snapshot(note, settings["maxSourceBytes"])
    _, _, _, body = handoff._native(raw)
    handoff._lines(body, (), False)  # validate IDs, speakers, shape and saved time ranges
    lines = body["lines"]
    if not lines:
        raise handoff.HandoffError("No saved transcript lines to select")
    current, selected = 0, set()
    print("Private local transcript picker. Snippets do not select or send any content.")
    print("Review selected exact bytes before saving a new local file. No recipient or model is authorized.")
    while True:
        first = current * page_size
        last = min(first + page_size, len(lines))
        _print_page(lines, first, page_size, chars, selected)
        try:
            words = input().split()
        except (EOFError, KeyboardInterrupt):
            return None
        if words == ["cancel"]:
            return None
        if words == ["review"] and selected:
            return [lines[index]["id"] for index in sorted(selected)], handoff._sha(raw)
        if words == ["next"] and last < len(lines):
            current += 1
            continue
        if words == ["back"] and current:
            current -= 1
            continue
        if words and words[0] in {"add", "remove"}:
            adding = words[0] == "add"
            numbers = _numbers(words[1:], first, last, selected, adding)
            if numbers is not None:
                if adding:
                    selected.update(numbers)
                else:
                    selected.difference_update(numbers)
                continue
        print("Choose valid displayed row numbers, or review a nonempty selection; no file saved.")
