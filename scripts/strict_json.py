"""Read a committed JSON file, and refuse one that writes a key twice in one object.

json alone keeps the last value and drops the others, so a hand-edited file could lose a line and still pass every
check. Two keys are one key when their NFC forms are equal, as Swift's String and its dictionaries hold them.
scripts/tests/test_strict_json.py holds every Python file here to this module.

Standard library only.
"""

import json
import unicodedata
from collections import Counter


def without_repeats(pairs):
    """One JSON object; ValueError when it repeats a key."""
    counts = Counter(unicodedata.normalize("NFC", key) for key, _ in pairs)
    repeated = sorted(key for key, n in counts.items() if n > 1)
    if repeated:
        raise ValueError(f"repeated key {', '.join(map(repr, repeated))}")
    return dict(pairs)


def loads(text):
    return json.loads(text, object_pairs_hook=without_repeats)


def read(path):
    """The JSON in the file; ValueError, with the path, for bad UTF-8, bad JSON or a repeated key."""
    try:
        with open(path, encoding="utf-8") as f:
            return loads(f.read())
    except ValueError as fault:
        raise ValueError(f"{path}: {fault}") from fault
