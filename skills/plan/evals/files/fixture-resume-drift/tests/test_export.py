import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from src import export


class ExportTests(unittest.TestCase):
    def test_export_writes_json(self):
        with tempfile.TemporaryDirectory() as d:
            p = export.export({"rows": [1]}, Path(d) / "r.json")
            self.assertEqual(json.loads(Path(p).read_text())["rows"], [1])


if __name__ == "__main__":
    unittest.main()
