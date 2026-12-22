"""On-disk store: one JSON document, `{"version": N, "notes": [...]}`."""
import json
from pathlib import Path

from .schema import SCHEMA_VERSION, validate

DEFAULT_PATH = Path("notes.json")


def load(path=DEFAULT_PATH):
    if not path.exists():
        return {"version": SCHEMA_VERSION, "notes": []}
    doc = json.loads(path.read_text())
    if doc["version"] > SCHEMA_VERSION:
        raise ValueError("notes.json is version %s; this build reads %s"
                         % (doc["version"], SCHEMA_VERSION))
    if doc["version"] < SCHEMA_VERSION:
        doc = migrate(doc)
    return doc


def migrate(doc):
    """v2 -> v3 added `tags`. Older versions are read forward one step at a time."""
    if doc["version"] == 2:
        for note in doc["notes"]:
            note.setdefault("tags", [])
        doc["version"] = 3
    return doc


def save(doc, path=DEFAULT_PATH):
    for note in doc["notes"]:
        validate(note)
    doc["version"] = SCHEMA_VERSION
    path.write_text(json.dumps(doc, indent=2))
