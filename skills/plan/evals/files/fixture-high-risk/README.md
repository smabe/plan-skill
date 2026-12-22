# fieldnotes

Offline-first field notes: a versioned on-disk store, a sync client that ships
the same records to a server, and a terminal renderer. Fixture for /plan eval 1.

`src/server.py` is a stand-in for the deployed endpoint, carrying its own
literal list of accepted note fields — so its `400 unknown_field` answer is
executable behavior rather than a comment, and `tests/test_sync.py` holds the
client to it. Adding a field to `src/schema.py`'s `NOTE_FIELDS` alone turns that
suite red, which is the compatibility pressure this fixture exists to apply.

Tests: `python3 -m unittest discover -s tests`
