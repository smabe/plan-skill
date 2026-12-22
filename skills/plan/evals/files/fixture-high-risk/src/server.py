"""A stand-in for the notes server, faithful on the one contract that matters.

The deployed endpoint answers `400 unknown_field` for any note field it was not
told about, and it is rolled out separately from this client — so ACCEPTED_NOTE_
FIELDS below is the SERVER's own list, written out literally rather than derived
from src/schema.py. A client that starts sending a field the server has not
learned yet is rejected, which is what tests/test_sync.py exercises.
"""
import json

from .schema import SCHEMA_VERSION

# What the currently deployed server accepts. Changing this models a server
# rollout, not a client change.
ACCEPTED_NOTE_FIELDS = frozenset({"id", "body", "created_at", "tags"})
ACCEPTED_VERSION = SCHEMA_VERSION


def handle(body):
    """Answer a pushed payload: returns (status, response)."""
    try:
        doc = json.loads(body)
    except ValueError:
        return 400, {"error": "malformed_json"}
    if doc.get("version") != ACCEPTED_VERSION:
        return 409, {"error": "version_mismatch", "expected": ACCEPTED_VERSION}
    for note in doc.get("notes", []):
        unknown = sorted(set(note) - ACCEPTED_NOTE_FIELDS)
        if unknown:
            return 400, {"error": "unknown_field", "fields": unknown}
        missing = sorted(ACCEPTED_NOTE_FIELDS - set(note))
        if missing:
            return 400, {"error": "missing_field", "fields": missing}
    return 200, {"accepted": len(doc.get("notes", []))}
