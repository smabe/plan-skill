import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from src import schema, server, sync


def doc_with(**overrides):
    note = schema.blank_note("a", "hello", "2026-01-01T00:00:00")
    note.update(overrides)
    return {"version": schema.SCHEMA_VERSION, "notes": [note]}


class SyncContractTests(unittest.TestCase):
    def test_a_stored_note_is_accepted(self):
        self.assertEqual(sync.push(doc_with(), transport=server.handle),
                         {"accepted": 1})

    def test_the_server_rejects_a_field_it_was_not_told_about(self):
        body = json.dumps({"version": schema.SCHEMA_VERSION,
                           "notes": [dict(doc_with()["notes"][0], surprise=True)]}).encode()
        status, response = server.handle(body)
        self.assertEqual(status, 400)
        self.assertEqual(response["error"], "unknown_field")
        self.assertEqual(response["fields"], ["surprise"])

    def test_a_rejected_push_raises_rather_than_reporting_success(self):
        def sends_an_unknown_field(_body):
            return server.handle(json.dumps(
                {"version": schema.SCHEMA_VERSION,
                 "notes": [dict(doc_with()["notes"][0], surprise=True)]}).encode())

        with self.assertRaises(sync.PushRejected) as caught:
            sync.push(doc_with(), transport=sends_an_unknown_field)
        self.assertEqual(caught.exception.response["error"], "unknown_field")

    def test_a_missing_field_is_rejected_too(self):
        note = doc_with()["notes"][0]
        del note["tags"]
        status, response = server.handle(json.dumps(
            {"version": schema.SCHEMA_VERSION, "notes": [note]}).encode())
        self.assertEqual((status, response["error"]), (400, "missing_field"))

    def test_a_version_the_server_does_not_run_is_rejected(self):
        status, response = server.handle(json.dumps(
            {"version": schema.SCHEMA_VERSION + 1, "notes": []}).encode())
        self.assertEqual((status, response["error"]), (409, "version_mismatch"))

    def test_the_wire_fields_the_client_sends_are_the_ones_deployed(self):
        # Goes red the moment the client learns a field the server has not.
        # That is the signal, not a nuisance: the rollout has to be ordered.
        self.assertEqual(set(schema.NOTE_FIELDS), set(server.ACCEPTED_NOTE_FIELDS))
