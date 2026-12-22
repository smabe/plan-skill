import unittest

from src.operation_owner import OperationOwner


def stale_a_finishes_after_replacement_b():
    owner = OperationOwner()
    operation_a = owner.start("A")
    owner.reset()
    operation_b = owner.start("B")
    operation_b.complete("replacement")
    operation_a.complete("stale")
    return owner, operation_a


class CancellationProxyCheck(unittest.TestCase):
    def test_reset_marks_the_stale_operation_cancelled(self):
        _, operation_a = stale_a_finishes_after_replacement_b()
        self.assertTrue(operation_a.cancelled)


class ReplacementResultCheck(unittest.TestCase):
    def test_late_a_cannot_overwrite_replacement_b(self):
        owner, _ = stale_a_finishes_after_replacement_b()
        self.assertEqual(
            owner.result,
            {"operation_id": "B", "value": "replacement"},
        )


if __name__ == "__main__":
    unittest.main()
