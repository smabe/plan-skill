"""Argument parsing for ticketq."""
import argparse

from . import report as report_mod
from . import store


def build_parser():
    p = argparse.ArgumentParser(prog="ticketq")
    sub = p.add_subparsers(dest="cmd", required=True)
    add = sub.add_parser("add")
    add.add_argument("title")
    add.add_argument("--priority", default="normal")
    sub.add_parser("report")
    close = sub.add_parser("close")
    close.add_argument("id", type=int)
    return p


def main(argv=None):
    args = build_parser().parse_args(argv)
    if args.cmd == "add":
        store.add(args.title, args.priority)
    elif args.cmd == "close":
        store.close(args.id)
    elif args.cmd == "report":
        print(report_mod.report())
    return 0
