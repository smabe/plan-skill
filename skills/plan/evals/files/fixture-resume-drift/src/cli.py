"""Command-line entry point."""
from . import export as export_mod


def main(argv=None):
    return export_mod.export({"rows": []})
