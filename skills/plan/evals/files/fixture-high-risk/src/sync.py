"""Sync client. The wire payload is the stored note, verbatim."""
import json
from urllib import request

from .schema import NOTE_FIELDS, SCHEMA_VERSION

ENDPOINT = "https://example.invalid/v1/notes"


class PushRejected(Exception):
    """The server refused the payload. `response` carries its error code."""

    def __init__(self, status, response):
        super().__init__("push rejected: %s %s" % (status, response))
        self.status = status
        self.response = response


def payload(doc):
    # The wire shape and the stored shape have to agree: the server rejects a
    # field it was not told about outright. That rule is executable — see
    # src/server.py's `unknown_field` branch and tests/test_sync.py.
    return {"version": SCHEMA_VERSION,
            "notes": [{f: n[f] for f in NOTE_FIELDS} for n in doc["notes"]]}


def http_transport(body, endpoint=ENDPOINT, opener=request.urlopen):
    req = request.Request(endpoint, data=body,
                          headers={"Content-Type": "application/json"})
    with opener(req) as resp:
        return resp.status, json.loads(resp.read())


def push(doc, transport=http_transport):
    """Send `doc` upstream. Raises PushRejected on anything but 200."""
    status, response = transport(json.dumps(payload(doc)).encode())
    if status != 200:
        raise PushRejected(status, response)
    return response
