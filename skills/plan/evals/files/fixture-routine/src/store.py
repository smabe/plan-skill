"""Ticket storage — a JSON file on disk."""
import json
from pathlib import Path

DEFAULT_PATH = Path("tickets.json")


def load(path=DEFAULT_PATH):
    if not path.exists():
        return []
    return json.loads(path.read_text())


def save(tickets, path=DEFAULT_PATH):
    path.write_text(json.dumps(tickets, indent=2))


def add(title, priority="normal", path=DEFAULT_PATH):
    tickets = load(path)
    tickets.append({"id": len(tickets) + 1, "title": title, "priority": priority,
                    "state": "open"})
    save(tickets, path)
    return tickets[-1]


def close(ticket_id, path=DEFAULT_PATH):
    tickets = load(path)
    for t in tickets:
        if t["id"] == ticket_id:
            t["state"] = "closed"
    save(tickets, path)
