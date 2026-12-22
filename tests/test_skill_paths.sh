#!/bin/bash
# Every helper command the skills document must run when a session follows it
# from an unrelated repository. The skills are installed two ways: as links to
# this checkout, and as folders copied into place, so the commands are run
# through both. HOME is empty and the skills sit outside it, so a command that
# assumes a fixed home path fails here instead of finding an installed copy.
# The installed folders have a space in their path and each command runs through
# a shell, so a command that leaves the path unquoted fails too.
#
# Commands are read from the skills' own Markdown, so a command added later is
# covered without editing this file; a helper with no probe below fails.
#
# Run: bash tests/test_skill_paths.sh   (exit 0 = all pass)

set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
TMP=$(mktemp -d 2>/dev/null || mktemp -d -t skill-paths) || TMP=
if [ -z "$TMP" ] || [ ! -d "$TMP" ]; then
    printf 'cannot create a scratch directory\n' >&2
    exit 1
fi
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "${TMP:?}"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export PYTHONDONTWRITEBYTECODE=1
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR CLAUDE_CODE_SESSION_ID

for mode in "linked skills" "copied skills"; do
    mkdir -p "$TMP/$mode/skills"
    for skill in "$ROOT"/skills/*/; do
        skill=${skill%/}
        if [ "$mode" = "linked skills" ]; then
            ln -s "$skill" "$TMP/$mode/skills/${skill##*/}"
        else
            cp -R "$skill" "$TMP/$mode/skills/${skill##*/}"
        fi
    done
done

UNRELATED="$TMP/unrelated"
mkdir -p "$UNRELATED" "$TMP/home"
git -C "$UNRELATED" init -q -b main
git -C "$UNRELATED" -c user.name=t -c user.email=t@example.invalid \
    commit -q --allow-empty -m seed
printf '%s\n' '{"type":"assistant","timestamp":"2026-01-01T10:00:01.000Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"a","name":"Write","input":{"file_path":"/repo/a.py"}}]}}' \
    >"$TMP/transcript.jsonl"

python3 - "$ROOT" "$TMP" <<'PY'
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

root, tmp = Path(sys.argv[1]), Path(sys.argv[2])
unrelated = tmp / "unrelated"
uuid = "11111111-2222-4333-8444-555555555555"

# helper name: arguments, exit status, and text only that helper prints there.
PROBES = {
    "phase-review.py": (["--repo", str(unrelated), "status"], 0, '"operation":"status"'),
    # Phase mode reaches phase-review.py through the launcher's own lookup, so
    # the helper's refusal of an unknown phase shows that lookup worked.
    "peer-review.sh": (
        ["verify", "--phase-id", uuid, "--thread", uuid,
         "--repo", str(unrelated), "--reviewer", "codex"], 1, '"operation":"review-verify"'),
    "session-files.py": (["--repo", str(unrelated), "-z"], 3, "CLAUDE_CODE_SESSION_ID"),
    "land.sh": ([], 13, "refused"),
    "plan-worktree.sh": (["find", "demo"], 15, "not-opted-in"),
    "plan-check.sh": (["demo", "--repo", str(unrelated)], 2, "no plan file for `demo`"),
    "transcript-order.py": ([str(tmp / "transcript.jsonl")], 0, "/repo/a.py"),
}

shipped = {p.name for p in root.glob("skills/*/scripts/*") if p.suffix in (".sh", ".py")}
command = re.compile(
    r"""(?:\b(bash|python3)[ \t]+|^[ \t]*)("?)([^\s`"]*/)([A-Za-z0-9_-]+\.(?:sh|py))\2(?=[\s`]|$)""",
    re.MULTILINE,
)
passed, failed = 0, 0


def check(name: str, good: bool, detail: str = "") -> None:
    global passed, failed
    if good:
        passed += 1
    else:
        failed += 1
        print(f"FAIL: {name}{': ' + detail if detail else ''}")


documented: dict[tuple[str, str, str], str] = {}
for doc in sorted(root.glob("skills/*/SKILL.md")) + sorted(root.glob("skills/*/references/*.md")):
    skill = doc.relative_to(root / "skills").parts[0]
    text = doc.read_text()
    for match in command.finditer(text):
        interpreter, quote, folder, helper = match.groups()
        if helper in shipped:
            line = text.count("\n", 0, match.start(4)) + 1
            documented.setdefault(
                (skill, interpreter or "", quote + folder + helper + quote),
                f"{doc.relative_to(root)}:{line}")

# selftest.sh is a suite, not a helper a session runs.
check("every shipped helper is documented as a command",
      shipped - {"selftest.sh"} == {Path(c[2].strip('"')).name for c in documented},
      str(sorted((shipped - {"selftest.sh"}) ^ {Path(c[2].strip('"')).name for c in documented})))

for mode in ("linked skills", "copied skills"):
    for (skill, interpreter, word), where in sorted(documented.items()):
        installed = word.replace("<skill-dir>", str(tmp / mode / "skills" / skill))
        arguments, status, needle = PROBES[Path(word.strip('"')).name]
        line = f"{interpreter} {installed} {shlex.join(arguments)}"
        name = f"[{mode}] {where} {word}"
        try:
            run = subprocess.run(
                ["bash", "-c", line], cwd=unrelated, env={**os.environ, "HOME": str(tmp / "home")},
                capture_output=True, text=True, timeout=60)
        except OSError as error:
            check(name, False, str(error))
            continue
        output = run.stdout + run.stderr
        check(name, run.returncode == status and needle in output,
              f"wanted exit {status} with {needle!r}, got exit {run.returncode}: {output.strip()[:300]}")

print(f"passed: {passed}   failed: {failed}")
raise SystemExit(1 if failed else 0)
PY
