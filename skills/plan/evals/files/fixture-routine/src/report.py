"""The `report` command — renders the queue as aligned text."""
from . import store

HEADER = "ID  PRIORITY  STATE   TITLE"


def render(tickets):
    lines = [HEADER]
    for t in tickets:
        lines.append("%-3d %-9s %-7s %s" % (t["id"], t["priority"], t["state"],
                                            t["title"]))
    return "\n".join(lines)


def report(path=store.DEFAULT_PATH):
    return render(store.load(path))
