#!/bin/bash
# Contract tests for change-aware validation in /commit, and for the documented
# phase-review.py commands of the skills that share that helper.
# Run: bash tests/test_commit_skill.sh   (exit 0 = all pass)

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

python3 -X utf8 - \
    "$ROOT/skills/commit/SKILL.md" \
    "$ROOT/skills/auto-review/SKILL.md" \
    "$ROOT/skills/plan/references/EXECUTION.md" \
    "$ROOT/skills/auto-review/scripts/phase-review.py" \
    "$ROOT/skills/plan/references/CHECKPOINTS.md" <<'PY'
import argparse
import importlib.util
from pathlib import Path
import re
import shlex
import sys

commit = Path(sys.argv[1]).read_text()
auto_review_path = Path(sys.argv[2])
execution_path = Path(sys.argv[3])
helper_path = Path(sys.argv[4])
checkpoints_path = Path(sys.argv[5])
checkpoints = checkpoints_path.read_text()
auto_review = auto_review_path.read_text()
execution = execution_path.read_text()

def normalized(text: str) -> str:
    return re.sub(r"\s+", " ", text).strip().lower()

commit_n = normalized(commit)
auto_review_n = normalized(auto_review)
checks: list[tuple[str, bool]] = []

def require(name: str, text: str, phrase: str) -> None:
    checks.append((name, normalized(phrase) in text))

def reject(name: str, text: str, phrase: str) -> None:
    checks.append((name, normalized(phrase) not in text))

require(
    "frontmatter describes change-aware selection",
    commit_n,
    "selecting validation appropriate to the change",
)
require(
    "explicit repository gates take precedence",
    commit_n,
    "An explicit repository requirement to run a named gate or the full suite takes precedence",
)
require("source changes select broad validation", commit_n, "Source or executable configuration")
require("build changes select broad validation", commit_n, "build, dependency, or lockfile")
require("shared test support selects broad validation", commit_n, "shared fixture or test infrastructure")
require("mixed changes select broad validation", commit_n, "mixed or uncertain change")
require("added or modified tests have a branch", commit_n, "Added or modified isolated tests only")
require("changed tests must be proven discovered", commit_n, "prove that the runner discovered and executed it")
require("deleted tests have a branch", commit_n, "Deleted tests only")
require("deleted tests check references", commit_n, "remaining references or imports")
require("deleted tests check manifests", commit_n, "runner manifests")
require("deleted tests check plans and targets", commit_n, "test plans and targets")
require("deleted tests check discovery", commit_n, "discovery or collection configuration")
require("safe test deletion can skip execution", commit_n, "no executable test run is required")
require("prose and media have a branch", commit_n, "Prose or media only")
require("unchanged validation is reused", commit_n, "If the validated content is unchanged, reuse the result")
require("changed content is revalidated", commit_n, "rerun the selected validation")
require("review proactively satisfies the hook", commit_n, "Run this review proactively to satisfy the installed pre-commit review gate")
require("commit footer reports validation", commit_n, "Validation: <selection reason; commands or checks and result>")
require("validation reporting keeps test deltas", commit_n, "test-count delta")
reject("old canonical Tests footer is gone", commit_n, "Tests: <canonical gate and pass count/result>")

# Session-owned scope: commit only the session's changes plus operator-named
# files, stage before review, and leave the operator's files where they are.
require("scope comes from the session-files helper", commit_n, "session-files.py")
require("operator files get one left-alone line", commit_n, "Left alone (not mine)")
require("mixed files are committed whole and flagged", commit_n, "Committed whole — also contained changes I did not make")
require("hook-staged paths are reported", commit_n, "Added by a repository hook")
require(
    "repairs are re-staged before the review resumes",
    commit_n,
    "re-stage the same explicit paths and regenerate the scope from the index before resume, verify, or stamp",
)
require(
    "the helper reruns immediately before committing",
    commit_n,
    "Immediately before committing, rerun the helper with `-z`",
)
require(
    "validation honesty survives",
    commit_n,
    "Never validate a mixed working tree and claim that the intended subset passed on its own",
)
require(
    "an existing marker does not satisfy the review step",
    commit_n,
    "An existing marker or an earlier standalone stamp does not satisfy this step",
)
require(
    "the final recheck reapplies the whole scope rule",
    commit_n,
    "Recompute the whole scope rule, not only the helper's part",
)
require("helper paths reach git as literal pathspecs", commit_n, "git --literal-pathspecs add -- <path1>")
require(
    "standalone intent-to-add uses literal pathspecs",
    auto_review_n,
    "git --literal-pathspecs add -N -- <exact path>",
)
reject("operator files are no longer moved aside", commit_n, "temporarily isolate")
reject("the scope is staged before review", commit_n, "Do not stage yet")
require(
    "standalone reviews add the session's own untracked files",
    auto_review_n,
    "A standalone review must still show the session's own untracked gate-relevant files",
)
require(
    "standalone intent-to-add is visibility only",
    auto_review_n,
    "an intent-to-add entry is not staged and does not count for coverage or the commit",
)

# Landing: an ordinary commit made in a session's linked worktree goes onto the
# landing branch through land.sh; the main checkout keeps today's behavior.
require("landing runs only from a linked worktree", commit_n, "Land only from a linked worktree")
require(
    "linked worktree is detected by absolute git dirs",
    commit_n,
    "`git rev-parse --path-format=absolute --git-dir` differs from `git rev-parse --path-format=absolute --git-common-dir`",
)
require("the main checkout never lands", commit_n, "In the main checkout, skip this step")
require("a plan phase commit does not land", commit_n, "A plan phase commit does not land")
require(
    "checkpoint commits are phase commits",
    commit_n,
    "A checkpoint commit from the checkpoint route above is a plan phase commit",
)
require("landing calls the installed land.sh", commit_n, 'bash "<skill-dir>/scripts/land.sh"')
require("a landing reports where it landed", commit_n, "`Landed on <branch> at <sha>`")
require("an unlanded commit says why", commit_n, "`Not landed: <reason>`")
require(
    "rebased is not landed",
    commit_n,
    "After **rebased** the work is not on main yet",
)

# Structural command check, not prose matching: extract each documented helper
# invocation, then verify its subcommand and flags against the shipped argparse
# parser. A CLI rename must not leave executable skill guidance silently stale.
spec = importlib.util.spec_from_file_location("phase_review", helper_path)
phase_review = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = phase_review
spec.loader.exec_module(phase_review)
parser = phase_review._parser()
subparsers = next(
    action for action in parser._actions
    if isinstance(action, argparse._SubParsersAction)
)
root_flags = {
    option
    for action in parser._actions
    for option in action.option_strings
}

def helper_commands(text: str, invocation: str) -> list[str]:
    lines = text.splitlines()
    commands: list[str] = []
    index = 0
    while index < len(lines):
        line = lines[index]
        if invocation not in line:
            index += 1
            continue
        command = line[line.index(invocation):].replace("`", "").strip()
        while command.endswith("\\") and index + 1 < len(lines):
            index += 1
            command = command[:-1] + " " + lines[index].replace("`", "").strip()
        commands.append(command)
        index += 1
    return commands

# phase-review.py ships in auto-review; the other skills reach it as a sibling.
own = 'bash "<skill-dir>/scripts/python.sh" "<skill-dir>/scripts/phase-review.py"'
sibling = (
    'bash "<skill-dir>/../auto-review/scripts/python.sh" '
    '"<skill-dir>/../auto-review/scripts/phase-review.py"'
)
for path, text, invocation in (
    (Path(sys.argv[1]), commit, sibling),
    (auto_review_path, auto_review, own),
    (execution_path, execution, sibling),
    (checkpoints_path, checkpoints, sibling),
):
    commands = helper_commands(text, invocation)
    checks.append((f"{path.name} contains a helper command", bool(commands)))
    for command in commands:
        tokens = [
            token.rstrip(".,:;")
            for token in shlex.split(command.replace("[", " ").replace("]", " "))
        ]
        subcommand = next((token for token in tokens if token in subparsers.choices), None)
        checks.append((f"{path.name} helper subcommand resolves: {subcommand}", subcommand is not None))
        if subcommand is None:
            continue
        subcommand_flags = {
            option
            for action in subparsers.choices[subcommand]._actions
            for option in action.option_strings
        }
        documented_flags = set(re.findall(r"--[a-z][a-z-]*", command))
        unknown = documented_flags - root_flags - subcommand_flags
        checks.append((f"{path.name} {subcommand} flags resolve", not unknown))

failed = [name for name, passed in checks if not passed]
for name, passed in checks:
    print(f"{'PASS' if passed else 'FAIL'}: {name}")
print(f"\n{len(checks) - len(failed)}/{len(checks)} checks passed")
if failed:
    raise SystemExit(1)
PY
