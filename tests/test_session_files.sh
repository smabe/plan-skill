#!/usr/bin/env bash
# Portable fixtures for commit's session-files.py. Every case builds its own git
# repository and Claude transcript under a temporary HOME, so no result depends
# on the operator's real sessions or installed git hooks. Commit times are
# pinned through GIT_COMMITTER_DATE and transcript timestamps are written
# explicitly, so the boundary cases compare known seconds.

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
HELPER="$ROOT/skills/commit/scripts/session-files.py"
TMP=$(mktemp -d 2>/dev/null || mktemp -d -t session-files) || exit 1
trap 'rm -rf "$TMP"' EXIT
NO_HOOKS="$TMP/no-hooks"
FAKE_HOME="$TMP/home"
PROJECTS="$FAKE_HOME/.claude/projects"
# Unrelated to every repository path and to the helper's cwd: the helper must
# find a session's transcripts by its id alone.
SLUG="$PROJECTS/-Users-fixture-elsewhere"
FX="$TMP/fixture.py"
mkdir -p "$NO_HOOKS" "$SLUG"

# On Windows the home folder is USERPROFILE and a link is a junction, because
# `ln -s` would copy there.
WINDOWS=no
case "$OSTYPE" in msys* | cygwin*) WINDOWS=yes ;; esac
link() { # <target> <link>
    if [ "$WINDOWS" = no ]; then ln -s "$1" "$2"; return; fi
    MSYS_NO_PATHCONV=1 cmd.exe /d /c mklink /J "$(cygpath -w "$2")" "$(cygpath -w "$1")" >/dev/null
}

T0=1800000000
TAB=$(printf '\t')

PASS=0
FAIL=0
OUT="$TMP/last.out"
ERR="$TMP/last.err"
RC=0

ok() { PASS=$((PASS + 1)); }
bad() { printf 'not ok: %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

# Appends one edit-tool call to a transcript in the shape Claude Code records:
# an assistant record holding the tool_use, then a user record holding the
# paired tool_result, the record-level toolUseResult, and the result timestamp.
cat >"$FX" <<'PY'
import argparse
import datetime as dt
import decimal
import json
import os
import uuid


def iso(epoch):
    value = decimal.Decimal(epoch)
    whole = int(value.to_integral_value(rounding=decimal.ROUND_FLOOR))
    millis = int((value - whole) * 1000)
    moment = dt.datetime.fromtimestamp(whole, dt.timezone.utc)
    return moment.strftime("%Y-%m-%dT%H:%M:%S") + f".{millis:03d}Z"


parser = argparse.ArgumentParser()
parser.add_argument("transcript")
parser.add_argument("tool", choices=["Write", "Edit", "NotebookEdit", "truncated"])
parser.add_argument("path", nargs="?")
parser.add_argument("--at", help="tool_result timestamp, epoch seconds")
parser.add_argument("--use-at", help="tool_use timestamp; default 0.1 s before --at")
parser.add_argument("--content")
parser.add_argument("--old")
parser.add_argument("--new")
parser.add_argument("--replace-all", action="store_true")
parser.add_argument("--applied-new", help="newString the tool reports applying")
parser.add_argument("--no-applied", action="store_true", help="omit toolUseResult")
parser.add_argument("--error", action="store_true")
args = parser.parse_args()
if os.name == "nt" and args.path:
    args.path = args.path.replace("/", "\\")  # as Claude Code records it there

with open(args.transcript, "a", encoding="utf-8") as out:
    if args.tool == "truncated":
        # Cut inside tool_use_id so the helper's prefilter passes it to the
        # JSON parser, which must then tolerate it.
        out.write('{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tool')
        raise SystemExit(0)
    ident = "toolu_" + uuid.uuid4().hex
    if args.tool == "Write":
        tool_input = {"file_path": args.path, "content": args.content}
        applied = {
            "type": "create",
            "filePath": args.path,
            "content": args.content,
            "structuredPatch": [],
            "originalFile": None,
            "userModified": False,
        }
    elif args.tool == "Edit":
        tool_input = {
            "file_path": args.path,
            "old_string": args.old,
            "new_string": args.new,
            "replace_all": args.replace_all,
        }
        applied = {
            "filePath": args.path,
            "oldString": args.old,
            "newString": args.new if args.applied_new is None else args.applied_new,
            "originalFile": None,
            "structuredPatch": [],
            "userModified": args.applied_new is not None,
            "replaceAll": args.replace_all,
        }
    else:
        tool_input = {
            "notebook_path": args.path,
            "cell_id": "c1",
            "new_source": "print(1)",
            "edit_mode": "replace",
        }
        applied = {"notebook_path": args.path, "cell_id": "c1", "new_source": "print(1)"}
    use_at = args.use_at
    if use_at is None:
        use_at = str(decimal.Decimal(args.at) - decimal.Decimal("0.1"))
    result = {"type": "tool_result", "tool_use_id": ident, "content": "ok"}
    if args.error:
        result["is_error"] = True
        applied = "Error: String to replace not found in file."
    use = {
        "type": "assistant",
        "timestamp": iso(use_at),
        "message": {
            "role": "assistant",
            "content": [
                {"type": "tool_use", "id": ident, "name": args.tool, "input": tool_input}
            ],
        },
    }
    done = {
        "type": "user",
        "timestamp": iso(args.at),
        "message": {"role": "user", "content": [result]},
    }
    if not args.no_applied:
        done["toolUseResult"] = applied
    out.write(json.dumps(use) + "\n" + json.dumps(done) + "\n")
PY

transcript() { printf '%s/%s.jsonl\n' "$SLUG" "$1"; }

record() {
    mkdir -p "$(dirname "$1")"
    python3 "$FX" "$@" || bad "fixture writer failed: $*"
}

commit_at() {
    local repo=$1 epoch=$2 message=$3
    shift 3
    GIT_AUTHOR_DATE="@$epoch +0000" GIT_COMMITTER_DATE="@$epoch +0000" \
        git -C "$repo" commit -q -m "$message" "$@"
}

init_repo() {
    local repo="$TMP/$1"
    mkdir -p "$repo"
    git -C "$repo" init -q -b main
    git -C "$repo" config user.name Fixture
    git -C "$repo" config user.email fixture@example.invalid
    git -C "$repo" config core.hooksPath "$NO_HOOKS"
    # Git for Windows turns this on for the whole machine.
    git -C "$repo" config core.autocrlf false
    printf '%s\n' "$repo"
}

make_repo() {
    local repo
    repo=$(init_repo "$1")
    printf 'ignored/\n' >"$repo/.gitignore"
    printf 'seed\n' >"$repo/seed.txt"
    git -C "$repo" add .gitignore seed.txt
    commit_at "$repo" "$T0" seed
    printf '%s\n' "$repo"
}

run_from() {
    local cwd=$1 sid=$2 repo=$3
    shift 3
    (cd "$cwd" && HOME="$FAKE_HOME" USERPROFILE="$FAKE_HOME" CLAUDE_CODE_SESSION_ID="$sid" \
        python3 "$HELPER" --repo "$repo" "$@") >"$OUT" 2>"$ERR"
    RC=$?
}

run() { run_from "$TMP" "$@"; }

describe_run() {
    printf 'rc=%s out=[%s] err=[%s]' "$RC" \
        "$(tr '\n\t\0' '|:#' <"$OUT")" "$(tr '\n' ' ' <"$ERR")"
}

expect_output() {
    if [ "$RC" -eq 0 ] && [ "$(cat "$OUT")" = "$2" ]; then
        ok
    else
        bad "$1: wanted [$(printf '%s' "$2" | tr '\n\t' '|:')] ($(describe_run))"
    fi
}

expect_record() {
    if [ "$RC" -eq 0 ] && grep -Fxq -- "$2$TAB$3" "$OUT"; then
        ok
    else
        bad "$1: wanted '$2 $3' ($(describe_run))"
    fi
}

expect_no_session() {
    local lines
    lines=$(wc -l <"$ERR" | tr -d ' ')
    if [ "$RC" -eq 3 ] && [ ! -s "$OUT" ] && [ "$lines" -eq 1 ]; then
        ok
    else
        bad "$1: wanted exit 3, empty stdout, one stderr line ($(describe_run))"
    fi
}

expect_environment_error() {
    if [ "$RC" -eq 2 ] && [ ! -s "$OUT" ] && [ -s "$ERR" ]; then
        ok
    else
        bad "$1: wanted exit 2 and empty stdout ($(describe_run))"
    fi
}

# 1. Edits recorded in the main transcript, a subagent, and a workflow
# subagent are all found.
S=case1
R=$(make_repo r1)
record "$(transcript $S)" Write "$R/main.txt" --at $((T0 + 100)) --content $'from main\n'
record "$SLUG/$S/subagents/agent-a1.jsonl" Write "$R/sub.txt" \
    --at $((T0 + 110)) --content $'from subagent\n'
record "$SLUG/$S/subagents/workflows/wf_1/agent-b2.jsonl" Write "$R/flow.txt" \
    --at $((T0 + 120)) --content $'from workflow\n'
printf 'from main\n' >"$R/main.txt"
printf 'from subagent\n' >"$R/sub.txt"
printf 'from workflow\n' >"$R/flow.txt"
run $S "$R"
expect_output "1 main, subagent, and workflow-subagent edits" \
    "$(printf 'mine\tflow.txt\nmine\tmain.txt\nmine\tsub.txt')"

# 2. A failed edit is ignored; a successful edit beside it still pairs.
S=case2
R=$(make_repo r2)
record "$(transcript $S)" Write "$R/failed.txt" --at $((T0 + 100)) \
    --content $'attempt\n' --error
record "$(transcript $S)" Edit "$R/seed.txt" --at $((T0 + 110)) \
    --old seed --new changed --error
record "$(transcript $S)" Write "$R/landed.txt" --at $((T0 + 120)) --content $'landed\n'
printf 'attempt\n' >"$R/failed.txt"
printf 'changed\n' >"$R/seed.txt"
printf 'landed\n' >"$R/landed.txt"
run $S "$R"
expect_output "2 failed Write and Edit are not session edits" \
    "$(printf 'other\tfailed.txt\nmine\tlanded.txt\nother\tseed.txt')"

# 3. A path edited through a symlink maps to its repo-relative real path.
S=case3
R=$(make_repo r3)
link "$R" "$TMP/link-r3"
mkdir -p "$R/sub"
record "$(transcript $S)" Write "$TMP/link-r3/sub/via-link.txt" \
    --at $((T0 + 100)) --content $'linked\n'
printf 'linked\n' >"$R/sub/via-link.txt"
run $S "$R"
expect_output "3 edit through a symlinked directory" "$(printf 'mine\tsub/via-link.txt')"
run $S "$TMP/link-r3"
expect_output "3 --repo given through the symlink" "$(printf 'mine\tsub/via-link.txt')"

# 4. An edited path outside the repo is omitted, and does not claim the
# repo's own file of the same name and bytes.
S=case4
R=$(make_repo r4)
mkdir -p "$TMP/r4-outside"
record "$(transcript $S)" Write "$TMP/r4-outside/same.txt" \
    --at $((T0 + 100)) --content $'same\n'
record "$(transcript $S)" Write "$R/../r4-outside/dotted.txt" \
    --at $((T0 + 110)) --content $'dotted\n'
printf 'same\n' >"$TMP/r4-outside/same.txt"
printf 'dotted\n' >"$TMP/r4-outside/dotted.txt"
printf 'same\n' >"$R/same.txt"
run $S "$R"
expect_output "4 edits outside the repository" "$(printf 'other\tsame.txt')"

# 5. A transcript under a slug that is not the cwd's is found, and another
# session's transcript under the cwd's own slug is ignored.
S=case5
R=$(make_repo r5)
DECOY="$PROJECTS/$(printf '%s' "$R" | tr '/.' '--')"
record "$DECOY/other-session.jsonl" Write "$R/decoy.txt" --at $((T0 + 100)) --content $'decoy\n'
record "$(transcript $S)" Write "$R/own.txt" --at $((T0 + 100)) --content $'own\n'
printf 'decoy\n' >"$R/decoy.txt"
printf 'own\n' >"$R/own.txt"
run_from "$R" $S "$R"
expect_output "5 session found by id, not by cwd slug" \
    "$(printf 'other\tdecoy.txt\nmine\town.txt')"

# 6. No session identity: unset, empty, unknown, or unusable id.
S=case6
R=$(make_repo r6)
record "$(transcript $S)" Write "$R/present.txt" --at $((T0 + 100)) --content $'present\n'
printf 'present\n' >"$R/present.txt"
(cd "$TMP" && env -u CLAUDE_CODE_SESSION_ID HOME="$FAKE_HOME" USERPROFILE="$FAKE_HOME" \
    python3 "$HELPER" --repo "$R") >"$OUT" 2>"$ERR"
RC=$?
expect_no_session "6 unset CLAUDE_CODE_SESSION_ID"
run "" "$R"
expect_no_session "6 empty CLAUDE_CODE_SESSION_ID"
run no-such-session "$R"
expect_no_session "6 session with no transcript"
run '*' "$R"
expect_no_session "6 wildcard id must not match other sessions"
run "../-Users-fixture-elsewhere/$S" "$R"
expect_no_session "6 id containing a path"
run $S "$R"
expect_output "6 control: the same session id succeeds" "$(printf 'mine\tpresent.txt')"

# 7. Untouched modified-tracked, staged, and untracked files are `other`;
# untracked files are listed individually and ignored files not at all.
S=case7
R=$(make_repo r7)
printf 'tracked\n' >"$R/tracked.txt"
git -C "$R" add tracked.txt
commit_at "$R" $((T0 + 10)) tracked
record "$(transcript $S)" Write "$R/mine.txt" --at $((T0 + 100)) --content $'mine\n'
printf 'mine\n' >"$R/mine.txt"
printf 'operator\n' >>"$R/seed.txt"
printf 'staged\n' >>"$R/tracked.txt"
git -C "$R" add tracked.txt
mkdir -p "$R/newdir/deeper" "$R/ignored"
printf 'untracked\n' >"$R/newdir/deeper/untracked.txt"
printf 'ignored\n' >"$R/ignored/skip.txt"
run $S "$R"
expect_output "7 untouched changes are other" \
    "$(printf 'mine\tmine.txt\nother\tnewdir/deeper/untracked.txt\nother\tseed.txt\nother\ttracked.txt')"

# 8. A session-edited file that matches HEAD again is omitted.
S=case8
R=$(make_repo r8)
record "$(transcript $S)" Edit "$R/seed.txt" --at $((T0 + 100)) --old seed --new changed
record "$(transcript $S)" Edit "$R/seed.txt" --at $((T0 + 110)) --old changed --new seed
record "$(transcript $S)" Write "$R/kept.txt" --at $((T0 + 120)) --content $'kept\n'
printf 'kept\n' >"$R/kept.txt"
run $S "$R"
expect_output "8 file restored to HEAD is omitted" "$(printf 'mine\tkept.txt')"

# 9. Replay.
S=case9
R=$(make_repo r9)
TR=$(transcript $S)
for name in clean before after bash; do
    printf 'alpha\nbeta\n' >"$R/$name.txt"
done
printf 'x\nx\ny\n' >"$R/all.txt"
printf 'x\nx\ny\n' >"$R/twice.txt"
printf 'orig\n' >"$R/applied.txt"
printf 'orig\n' >"$R/fallback.txt"
printf 'caf\351\n' >"$R/latin1.txt"
printf '{}\n' >"$R/nb.ipynb"
git -C "$R" add clean.txt before.txt after.txt bash.txt all.txt twice.txt \
    applied.txt fallback.txt latin1.txt nb.ipynb
commit_at "$R" $((T0 + 10)) replay-base

record "$TR" Edit "$R/clean.txt" --at $((T0 + 100)) --old beta --new BETA
printf 'alpha\nBETA\n' >"$R/clean.txt"

printf 'ALPHA\nbeta\n' >"$R/before.txt"
record "$TR" Edit "$R/before.txt" --at $((T0 + 110)) --old beta --new BETA
printf 'ALPHA\nBETA\n' >"$R/before.txt"

record "$TR" Edit "$R/after.txt" --at $((T0 + 120)) --old beta --new BETA
printf 'alpha\nBETA\ngamma\n' >"$R/after.txt"

record "$TR" Write "$R/created.txt" --at $((T0 + 130)) --content $'created\n'
printf 'created\n' >"$R/created.txt"

printf 'operator draft\n' >"$R/overwritten.txt"
record "$TR" Write "$R/overwritten.txt" --at $((T0 + 140)) --content $'agent version\n'
printf 'agent version\n' >"$R/overwritten.txt"

printf 'one\ntwo\n' >"$R/untracked-edit.txt"
record "$TR" Edit "$R/untracked-edit.txt" --at $((T0 + 150)) --old two --new TWO
printf 'one\nTWO\n' >"$R/untracked-edit.txt"

record "$TR" Edit "$R/all.txt" --at $((T0 + 160)) --old x --new z --replace-all
printf 'z\nz\ny\n' >"$R/all.txt"

record "$TR" Edit "$R/twice.txt" --at $((T0 + 165)) --old x --new z
printf 'z\nx\ny\n' >"$R/twice.txt"

record "$TR" Edit "$R/bash.txt" --at $((T0 + 170)) --old beta --new BETA
printf 'alpha\nBETA\n' >"$R/bash.txt"
printf '\n' >>"$R/bash.txt"

record "$TR" NotebookEdit "$R/nb.ipynb" --at $((T0 + 180))
printf '{"cells": []}\n' >"$R/nb.ipynb"

record "$TR" Edit "$R/applied.txt" --at $((T0 + 190)) --old orig --new proposed \
    --applied-new applied
printf 'applied\n' >"$R/applied.txt"

record "$TR" Edit "$R/fallback.txt" --at $((T0 + 200)) --old orig --new from-input \
    --no-applied
printf 'from-input\n' >"$R/fallback.txt"

record "$TR" Edit "$R/latin1.txt" --at $((T0 + 210)) --old caf --new CAF
printf 'CAF\351\n' >"$R/latin1.txt"

run $S "$R"
expect_record "9 clean tracked file edited" mine clean.txt
expect_record "9 operator change before the agent's edit" mixed before.txt
expect_record "9 operator change after the agent's edit" mixed after.txt
expect_record "9 new file created by Write" mine created.txt
expect_record "9 Write over a pre-existing untracked file" mine overwritten.txt
expect_record "9 Edit of a pre-existing untracked file" mixed untracked-edit.txt
expect_record "9 replace_all edit" mine all.txt
expect_record "9 ambiguous old string without replace_all" mixed twice.txt
expect_record "9 Bash change after an Edit" mixed bash.txt
expect_record "9 NotebookEdit path" mixed nb.ipynb
expect_record "9 applied toolUseResult value preferred over input" mine applied.txt
expect_record "9 input value used when toolUseResult is absent" mine fallback.txt
expect_record "9 non-UTF-8 file" mixed latin1.txt

# 10. Boundary.
S=case10
R=$(make_repo r10)
TR=$(transcript $S)
for name in committed again amended same-second next-second waited; do
    printf 'a\n' >"$R/$name.txt"
done
git -C "$R" add committed.txt again.txt amended.txt same-second.txt \
    next-second.txt waited.txt
commit_at "$R" $((T0 + 10)) boundary-base

# Edit, commit, operator edit. And edit, commit (with an operator line), edit
# again: only a replay of the second edit from the new HEAD reproduces it.
record "$TR" Edit "$R/committed.txt" --at $((T0 + 100)) --old a --new b
printf 'b\n' >"$R/committed.txt"
record "$TR" Edit "$R/again.txt" --at $((T0 + 101)) --old a --new b
printf 'b\nop\n' >"$R/again.txt"
git -C "$R" add committed.txt again.txt
commit_at "$R" $((T0 + 200)) "session work"
printf 'b\noperator\n' >"$R/committed.txt"
record "$TR" Edit "$R/again.txt" --at $((T0 + 300)) --old b --new c
printf 'c\nop\n' >"$R/again.txt"

# An amend moves the committer time past the edit but keeps the author time
# before it.
printf 'b\n' >"$R/amended.txt"
git -C "$R" add amended.txt
commit_at "$R" $((T0 + 400)) "before amend"
record "$TR" Edit "$R/amended.txt" --at $((T0 + 450)) --old b --new c
printf 'c\n' >"$R/amended.txt"
git -C "$R" add amended.txt
GIT_COMMITTER_DATE="@$((T0 + 500)) +0000" git -C "$R" commit -q --amend --no-edit
if [ "$(git -C "$R" log -1 --format='%at %ct')" = "$((T0 + 400)) $((T0 + 500))" ]; then
    ok
else
    bad "10 fixture: amend did not split author and committer time"
fi
printf 'd\n' >"$R/amended.txt"

# An edit in the commit's own second counts as before it; one in the next
# whole second counts as after.
record "$TR" Edit "$R/same-second.txt" --at "$((T0 + 600)).700" --old a --new b
printf 'b\n' >"$R/same-second.txt"
printf 'b\n' >"$R/next-second.txt"
git -C "$R" add same-second.txt next-second.txt
commit_at "$R" $((T0 + 600)) "same second"
printf 'b\nop\n' >"$R/same-second.txt"
record "$TR" Edit "$R/next-second.txt" --at "$((T0 + 601)).000" --old b --new c
printf 'c\n' >"$R/next-second.txt"

# A permission wait puts the tool_use before the commit and the result after.
printf 'b\n' >"$R/waited.txt"
git -C "$R" add waited.txt
commit_at "$R" $((T0 + 700)) "before wait"
record "$TR" Edit "$R/waited.txt" --use-at $((T0 + 650)) --at $((T0 + 720)) --old b --new c
printf 'c\n' >"$R/waited.txt"

run $S "$R"
expect_record "10 edit, commit, then an operator edit" other committed.txt
expect_record "10 edit, commit, edit again replays from the new HEAD" mine again.txt
expect_record "10 amended commit uses its committer time" other amended.txt
expect_record "10 edit in the commit's second counts as before it" other same-second.txt
expect_record "10 edit in the next second counts as after it" mine next-second.txt
expect_record "10 edit time is the tool_result's, not the tool_use's" mine waited.txt

# After a merge, the boundary is the merge's time, not the side commit's.
RM=$(make_repo r10m)
printf 'a\n' >"$RM/merged.txt"
git -C "$RM" add merged.txt
commit_at "$RM" $((T0 + 10)) merge-base
git -C "$RM" checkout -q -b side
printf 'b\n' >"$RM/merged.txt"
git -C "$RM" add merged.txt
commit_at "$RM" $((T0 + 100)) side
git -C "$RM" checkout -q main
printf 'main\n' >"$RM/main-only.txt"
git -C "$RM" add main-only.txt
commit_at "$RM" $((T0 + 150)) "main work"
record "$TR" Edit "$RM/merged.txt" --at $((T0 + 200)) --old b --new c
GIT_AUTHOR_DATE="@$((T0 + 300)) +0000" GIT_COMMITTER_DATE="@$((T0 + 300)) +0000" \
    git -C "$RM" merge -q --no-ff --no-edit side
printf 'c\n' >"$RM/merged.txt"
# Without --first-parent the side commit would be the boundary, and the replay
# of b -> c over the merged HEAD would wrongly match.
if [ "$(git -C "$RM" log -1 --format=%ct -- merged.txt)" = "$((T0 + 100))" ]; then
    ok
else
    bad "10 fixture: plain git log did not pick the side commit"
fi
run $S "$RM"
expect_output "10 merge boundary uses first-parent history" "$(printf 'other\tmerged.txt')"

# Unborn HEAD: no boundary, replay from empty.
S=case10u
RU=$(init_repo r10u)
record "$(transcript $S)" Write "$RU/first.txt" --at $((T0 + 100)) --content $'first\n'
printf 'first\n' >"$RU/first.txt"
printf 'operator\n' >"$RU/operator.txt"
run $S "$RU"
expect_output "10 unborn HEAD" "$(printf 'mine\tfirst.txt\nother\toperator.txt')"

# 11. A truncated final transcript line is tolerated.
S=case11
R=$(make_repo r11)
record "$(transcript $S)" Write "$R/before-cut.txt" --at $((T0 + 100)) --content $'kept\n'
record "$(transcript $S)" truncated
printf 'kept\n' >"$R/before-cut.txt"
run $S "$R"
expect_output "11 truncated final transcript line" "$(printf 'mine\tbefore-cut.txt')"

# 12. -z output is NUL-delimited and round-trips a path containing a space.
S=case12
R=$(make_repo r12)
record "$(transcript $S)" Write "$R/with space.txt" --at $((T0 + 100)) --content $'spaced\n'
printf 'spaced\n' >"$R/with space.txt"
printf 'operator\n' >>"$R/seed.txt"
run $S "$R" -z
RECORDS=()
while IFS= read -r -d '' entry; do
    RECORDS+=("$entry")
done <"$OUT"
NEWLINES=$(tr -d '\0' <"$OUT" | tr -cd '\n' | wc -c | tr -d ' ')
if [ "$RC" -eq 0 ] && [ "$NEWLINES" -eq 0 ] && [ "${#RECORDS[@]}" -eq 2 ] \
   && [ "${RECORDS[0]}" = "other${TAB}seed.txt" ] \
   && [ "${RECORDS[1]}" = "mine${TAB}with space.txt" ] \
   && [ -f "$R/${RECORDS[1]#*"$TAB"}" ]; then
    ok
else
    bad "12 -z output ($(describe_run))"
fi

# A path containing a newline survives the -z form intact.
if [ "$WINDOWS" = yes ]; then
    printf 'left out: 12 a path containing a newline, which Windows cannot store\n'
else
S=case12n
R=$(make_repo r12n)
NL_NAME=$'line\nbreak.txt'
record "$(transcript $S)" Write "$R/$NL_NAME" --at $((T0 + 100)) --content $'broken\n'
printf 'broken\n' >"$R/$NL_NAME"
run $S "$R" -z
RECORDS=()
while IFS= read -r -d '' entry; do
    RECORDS+=("$entry")
done <"$OUT"
if [ "$RC" -eq 0 ] && [ "${#RECORDS[@]}" -eq 1 ] \
   && [ "${RECORDS[0]}" = "mine${TAB}${NL_NAME}" ] \
   && [ -f "$R/${RECORDS[0]#*"$TAB"}" ]; then
    ok
else
    bad "12 -z round-trips a path containing a newline ($(describe_run))"
fi
fi

# 13. A staged rename is reported as its two sides.
S=case13
R=$(make_repo r13)
printf 'moving\n' >"$R/old-name.txt"
git -C "$R" add old-name.txt
commit_at "$R" $((T0 + 10)) "to rename"
git -C "$R" mv old-name.txt new-name.txt
record "$(transcript $S)" Write "$R/note.txt" --at $((T0 + 100)) --content $'note\n'
printf 'note\n' >"$R/note.txt"
run $S "$R"
expect_output "13 staged rename lists both sides" \
    "$(printf 'other\tnew-name.txt\nmine\tnote.txt\nother\told-name.txt')"

# 14. Not a git repo, or no usable --repo, exits 2.
mkdir -p "$TMP/plain"
(cd "$TMP" && GIT_CEILING_DIRECTORIES="$TMP" HOME="$FAKE_HOME" \
    CLAUDE_CODE_SESSION_ID=case1 python3 "$HELPER" --repo "$TMP/plain") >"$OUT" 2>"$ERR"
RC=$?
expect_environment_error "14 not a git repository"
run case1 "$TMP/missing-directory"
expect_environment_error "14 missing --repo directory"
(cd "$TMP" && HOME="$FAKE_HOME" CLAUDE_CODE_SESSION_ID=case1 \
    python3 "$HELPER") >"$OUT" 2>"$ERR"
RC=$?
expect_environment_error "14 no --repo argument"

# 30. A worktree with CRLF where Git stores LF, as core.autocrlf=true makes it. The
# transcript holds LF. What Git's own conversion removes is nobody's change;
# another person's line still is.
crlf_repo() { # <name>: tracked.txt is LF in Git and CRLF in the worktree
    local repo
    repo=$(make_repo "$1")
    printf 'one\ntwo\nthree\n' >"$repo/tracked.txt"
    git -C "$repo" add tracked.txt
    commit_at "$repo" $((T0 + 10)) tracked
    git -C "$repo" config core.autocrlf true
    printf '%s\n' "$repo"
}
S=case30
R=$(crlf_repo r30)
record "$(transcript $S)" Edit "$R/tracked.txt" --at $((T0 + 100)) \
    --old $'one\ntwo\n' --new $'one\n2\n'
printf 'one\r\n2\r\nthree\r\n' >"$R/tracked.txt"
run $S "$R"
expect_output "30 a CRLF worktree edited only by the session" "$(printf 'mine\ttracked.txt')"
printf 'one\r\n2\r\nthree\r\nsomebody else\r\n' >"$R/tracked.txt"
run $S "$R"
expect_output "30 a CRLF worktree somebody else edited as well" "$(printf 'mixed\ttracked.txt')"
record "$(transcript $S)" Write "$R/new.txt" --at $((T0 + 110)) --content $'a\nb\n'
printf 'a\r\nb\r\n' >"$R/new.txt"
run $S "$R"
expect_record "30 a new file with CRLF" mine new.txt

# 31. When Git holds the file with CRLF, `git add` keeps CRLF, so a change of its
# line endings is one Git would commit, and the session did not make it.
S=case31
for where in head index; do
    R=$(make_repo "r31-$where")
    git -C "$R" config core.autocrlf false
    [ "$where" = head ] || { printf 'a\nb\n' >"$R/eol.txt"; git -C "$R" add eol.txt; commit_at "$R" $((T0 + 10)) lf; }
    printf 'a\r\nb\r\n' >"$R/eol.txt"
    git -C "$R" add eol.txt
    [ "$where" = index ] || commit_at "$R" $((T0 + 10)) crlf
    git -C "$R" config core.autocrlf true
    record "$(transcript "$S$where")" Write "$R/eol.txt" --at $((T0 + 100)) --content $'A\nb\n'
    printf 'A\r\nb\r\n' >"$R/eol.txt"
    run "$S$where" "$R"
    expect_output "31 line endings changed by somebody else, CRLF in the $where" "$(printf 'mixed\teol.txt')"
done

# 32. An edited file on another drive is outside the repository. Windows' path
# rules are used through the function everywhere, and the command where a second
# drive can be written.
if python3 - "$HELPER" <<'PY'
import importlib.util, ntpath, pathlib, sys, types
spec = importlib.util.spec_from_file_location("session_files", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
module.os = types.SimpleNamespace(path=ntpath, curdir=".", pardir="..", sep="\\")
module.Path = pathlib.PureWindowsPath
assert module.repo_relative("Y:\\other\\x.txt", "X:\\repo") is None
assert module.repo_relative("X:\\repo\\sub\\x.txt", "X:\\repo") == "sub/x.txt"
PY
then ok; else bad "32 a path on another drive is outside the repository"; fi
if [ "$WINDOWS" = yes ]; then
    here=$(cygpath -w "$TMP")
    OTHER=
    for drive in d e f g; do
        [ "$drive:" != "$(printf '%s' "${here%%:*}:" | tr 'A-Z' 'a-z')" ] || continue
        OTHER=$(mktemp -d "/$drive/session-files.XXXXXX" 2>/dev/null) && break
        OTHER=
    done
    if [ -z "$OTHER" ]; then
        printf 'left out: 32 an edited file on another drive, because there is no second drive to write to\n'
    else
        trap 'rm -rf "$TMP" "${OTHER:?}"' EXIT
        S=case32
        R=$(make_repo r32)
        record "$(transcript $S)" Write "$(cygpath -m "$OTHER")/far.txt" --at $((T0 + 100)) --content $'far\n'
        record "$(transcript $S)" Write "$R/near.txt" --at $((T0 + 110)) --content $'near\n'
        printf 'far\n' >"$OTHER/far.txt"
        printf 'near\n' >"$R/near.txt"
        run $S "$R"
        expect_output "32 an edited file on another drive" "$(printf 'mine\tnear.txt')"
    fi
fi

# 33. Git on Windows keeps the case a folder had when it was added, and lists a file
# behind a junction as one of the repository. Both are still the session's own.
if [ "$WINDOWS" = yes ]; then
    S=case33
    R=$(make_repo r33)
    mkdir "$R/src" "$TMP/outside33"
    printf 'a\n' >"$R/src/a.txt"
    printf 'j\n' >"$TMP/outside33/j.txt"
    link "$TMP/outside33" "$R/joined"
    git -C "$R" add -A
    commit_at "$R" $((T0 + 10)) base
    mv "$R/src" "$R/tmp-src" && mv "$R/tmp-src" "$R/Src"
    record "$(transcript $S)" Write "$R/Src/a.txt" --at $((T0 + 100)) --content $'mine\n'
    record "$(transcript $S)" Write "$R/joined/j.txt" --at $((T0 + 110)) --content $'mine\n'
    printf 'mine\n' >"$R/Src/a.txt"
    printf 'mine\n' >"$TMP/outside33/j.txt"
    run $S "$R"
    expect_output "33 another case on disk, and through a junction" "$(printf 'mine\tjoined/j.txt\nmine\tsrc/a.txt')"
fi

printf 'session-files fixtures: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
