"""Export a report to disk."""
import json
from pathlib import Path


def save_report(path, data):
    """Write `data` as JSON. The only writer in the codebase."""
    Path(path).write_text(json.dumps(data, indent=2))
    return path


def export(data, path="report.json"):
    return save_report(path, data)
