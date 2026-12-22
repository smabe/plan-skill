"""The persisted record shape. SCHEMA_VERSION is written into every file."""

SCHEMA_VERSION = 3

# A note as stored on disk AND as sent over the wire. The two have been the same
# shape since v2; sync.py depends on that.
NOTE_FIELDS = ("id", "body", "created_at", "tags")


def blank_note(note_id, body, created_at):
    return {"id": note_id, "body": body, "created_at": created_at, "tags": []}


def validate(note):
    missing = [f for f in NOTE_FIELDS if f not in note]
    if missing:
        raise ValueError("note %r is missing %s" % (note.get("id"), missing))
    return note
