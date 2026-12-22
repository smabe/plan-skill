"""Export a report to disk.

Rewritten: the writer is a class now, so an output format can carry its own
extension and encoding rather than being a parameter on a function.
"""
import json
from pathlib import Path


class ReportWriter:
    """Base writer. A format is a subclass, registered in WRITERS."""

    extension = None

    def dumps(self, data):
        raise NotImplementedError

    def write(self, path, data):
        target = Path(path).with_suffix(self.extension)
        target.write_text(self.dumps(data))
        return str(target)


class JsonWriter(ReportWriter):
    extension = ".json"

    def dumps(self, data):
        return json.dumps(data, indent=2)


WRITERS = {"json": JsonWriter}


def export(data, path="report", fmt="json"):
    return WRITERS[fmt]().write(path, data)
