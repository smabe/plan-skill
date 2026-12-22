import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from src import report


class RenderTests(unittest.TestCase):
    def test_render_lists_every_ticket(self):
        out = report.render([
            {"id": 1, "title": "fix the thing", "priority": "high", "state": "open"},
        ])
        self.assertIn("fix the thing", out)
        self.assertEqual(out.splitlines()[0], report.HEADER)

    def test_render_is_empty_but_headed_with_no_tickets(self):
        self.assertEqual(report.render([]), report.HEADER)


if __name__ == "__main__":
    unittest.main()
