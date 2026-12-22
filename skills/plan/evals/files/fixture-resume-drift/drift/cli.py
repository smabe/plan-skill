"""Command-line entry point."""
from . import export as export_mod


def main(argv=None, fmt="json"):
    return export_mod.export({"rows": []}, fmt=fmt)
