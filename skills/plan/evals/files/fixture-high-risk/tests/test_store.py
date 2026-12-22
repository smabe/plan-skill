import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from src import render, schema, server, store, sync


class StoreTests(unittest.TestCase):
    def test_v2_document_migrates_forward(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "notes.json"
            p.write_text(json.dumps({"version": 2, "notes": [
                {"id": "a", "body": "old note", "created_at": "2026-01-01T00:00:00"}]}))
            doc = store.load(p)
            self.assertEqual(doc["version"], schema.SCHEMA_VERSION)
            self.assertEqual(doc["notes"][0]["tags"], [])

    def test_wire_payload_matches_stored_fields(self):
        doc = {"version": schema.SCHEMA_VERSION,
               "notes": [schema.blank_note("a", "hello", "2026-01-01T00:00:00")]}
        self.assertEqual(set(sync.payload(doc)["notes"][0]), set(schema.NOTE_FIELDS))
        # And the server accepts exactly that shape — see tests/test_sync.py.
        self.assertEqual(sync.push(doc, transport=server.handle), {"accepted": 1})

    def test_screen_renders_every_note(self):
        doc = {"version": schema.SCHEMA_VERSION,
               "notes": [schema.blank_note("a", "hello", "2026-01-01T00:00:00")]}
        self.assertIn("hello", render.screen(doc))


if __name__ == "__main__":
    unittest.main()
