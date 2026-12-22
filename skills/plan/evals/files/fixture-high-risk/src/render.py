"""Terminal renderer — the one surface a person looks at."""

WIDTH = 72


def note_line(note):
    tags = " ".join("#" + t for t in note["tags"])
    head = "%s  %s" % (note["created_at"][:10], note["body"])
    if tags:
        head = "%s  %s" % (head, tags)
    return head[:WIDTH]


def screen(doc):
    if not doc["notes"]:
        return "no notes yet"
    return "\n".join(note_line(n) for n in doc["notes"])
