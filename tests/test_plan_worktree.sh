#!/bin/bash
# Behaviour tests for skills/plan/scripts/plan-worktree.sh, which creates a
# plan's execution worktree and launches its session through Claude Code or
# Orca, finds it again, reports and resumes its session, and schedules removal
# of a plan-owned worktree. Every case builds its own scratch repository under a
# private GIT_CONFIG_GLOBAL and an empty system config, and runs the script with
# a fake `orca`, `claude` and `sleep` first on a PATH that holds no real `orca`
# or `claude`, so no case touches the operator's Orca, sessions, repositories or
# Git settings, and no case waits for real.
#
# Run: bash tests/test_plan_worktree.sh [case ...]   (no names = every case; exit 0 = pass)

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PW="$ROOT/skills/plan/scripts/plan-worktree.sh"

# An empty TMP would put every fixture at an absolute path from / and the
# cleanup would then delete it; refuse instead.
TMP=$(mktemp -d 2>/dev/null || mktemp -d -t plan-worktree) || TMP=
if [ -z "$TMP" ] || [ ! -d "$TMP" ]; then
    printf 'cannot create a scratch directory\n' >&2
    exit 1
fi
TMP=$(cd "$TMP" && pwd -P)

# On Windows every path here has the spelling Git prints there, C:/..., except on
# PATH. PROMPT is how a printed command writes /plan, LIVE_PID a process that is
# there. Orca is not supported there, so its cases are left out by name.
WINDOWS=no PROMPT=/plan IN_SHELL= IN_BASH= LIVE_PID=1 TMP_UNIX=$TMP
case "$OSTYPE" in
    msys* | cygwin*)
        WINDOWS=yes PROMPT=//plan IN_SHELL=" in Git Bash" IN_BASH="in Git Bash: " LIVE_PID=$$
        TMP=$(cygpath -m -l "$TMP")
        ;;
esac

# link <target> <link>: a link to a folder; on Windows a junction, because ln
# makes a copy there.
link() {
    if [ "$WINDOWS" = yes ]; then
        MSYS_NO_PATHCONV=1 "$(cygpath -S)/cmd.exe" /d /c mklink /J "$(cygpath -w "$2")" "$(cygpath -w "$1")" >/dev/null
    else
        ln -s "$1" "$2"
    fi
}
# tool_link <program> <folder>: that program in a folder for PATH; on Windows a
# script that starts it, which a copy could not without its libraries.
tool_link() {
    if [ "$WINDOWS" = yes ]; then
        printf '#!/bin/bash\nexec "%s" "$@"\n' "$(command -v "$1")" >"$2/$1"
    else
        ln -s "$(command -v "$1")" "$2/$1"
    fi
}

# with_orca <command>...: run it, except on Windows, where it is named instead.
with_orca() {
    if [ "$WINDOWS" = yes ]; then printf 'left out on Windows, which has no Orca: %s\n' "$*"; else "$@"; fi
}
# Cases that are about Orca only.
ORCA_CASES=" create_bare_result create_effort_alone create_launch_lost create_launched create_model_settings create_orca_failed create_orca_permission_mode create_orca_unusable create_plan_missing_in_worktree create_prompt_delivery create_test_prompt remove_by_orca remove_cleanup remove_cleanup_rm_failed remove_orca_unusable remove_scheduled remove_terminal_failed resume_orca resume_orca_refused "

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL [%s]: %s\n' "${CASE:-?}" "$1"; }

cleanup() {
    rm -rf "$TMP"
    printf -- '-----\npass=%d fail=%d\n' "$pass" "$fail"
    # A runner that stopped before its last case (an abort under set -u, a
    # killed shell) fails even when no assertion did.
    [ "${COMPLETED:-no}" = yes ] && [ "$fail" -eq 0 ]
    exit $?
}
COMPLETED=no
trap cleanup EXIT

export GIT_CONFIG_GLOBAL="$TMP/gitconfig"
export GIT_CONFIG_SYSTEM=/dev/null
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
git config --global user.name 'Plan Worktree Test'
git config --global user.email 'pw@test.invalid'
git config --global init.defaultBranch main
git config --global advice.detachedHead false

# The script runs with the fake orca first and only system directories after
# it, so the operator's real orca (in /Applications or ~/.local/bin) is never
# reachable. NOORCA has no orca at all.
FAKEBIN="$TMP_UNIX/fakebin"
NOORCA="$TMP_UNIX/noorca"
BASEPATH=/usr/bin:/bin:/usr/sbin:/sbin
mkdir -p "$FAKEBIN" "$NOORCA"
# The bash a stand-in starts: without a path it can be WSL's on Windows, where Git
# and Python are not in the system folders either.
export TEST_BASH=bash
if [ "$WINDOWS" = yes ]; then
    TEST_BASH=$(cygpath -m "$BASH")
    mkdir "$TMP/python"
    tool_link python3 "$TMP/python"
    BASEPATH="$TMP_UNIX/python:/mingw64/bin:$BASEPATH"
fi

# The fake orca. It appends each invocation's arguments, space-joined, to
# $ORCA_LOG and answers with canned JSON shaped like Orca 1.4.262's, steered
# by these variables:
#   ORCA_STATE ready|starting        orca status
#   ORCA_REPO registered|unknown     orca repo show
#   ORCA_CREATE_SHAPE full|bare      worktree create: with result.worktree, or
#                                    only result.worktreeId (then show answers)
#   ORCA_BRANCH_SUFFIX, ORCA_NAME_SUFFIX  appended to the requested branch and
#                                    worktree name, as Orca does for a taken one
#   ORCA_BASE                        a base ref used instead of --base-branch
#   ORCA_PROMPT_OUTCOME              agent launch's result.prompt.outcome
#   ORCA_LAUNCH_LOST id|noid         agent launch's reply was lost: Orca's
#                                    agent_session_operation_unknown error,
#                                    with or without error.data.operationId
#   ORCA_RM_FAIL=1                   worktree rm fails and removes nothing
#   ORCA_TERMINAL_FAIL=1             terminal create fails
#   ORCA_CLOSE full|empty|fail       terminal close --all: closes terminals, has
#                                    none to close (Orca 1.4.317's code answers
#                                    ok with zero counts), or could not end one
# Worktree create really runs `git worktree add` under $ORCA_WS, and worktree
# rm really runs `git worktree remove` (no --force), so the Git state after a
# run is real. terminal create saves its --command to $ORCA_DIR/command.
cat >"$FAKEBIN/orca" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"$ORCA_LOG"
json() { python3 -I -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])))' "$1"; }
flag() {
    # flag <name> args...: the value after --<name>
    local want=$1
    shift
    while [ $# -gt 0 ]; do
        if [ "$1" = "--$want" ]; then printf '%s' "${2:-}"; return 0; fi
        shift
    done
    return 1
}
sub="$1 ${2:-}"
case "$sub" in
    "status --json")
        if [ "${ORCA_STATE:-ready}" = ready ]; then
            echo '{"ok":true,"result":{"runtime":{"state":"ready","reachable":true}}}'
        else
            echo '{"ok":true,"result":{"runtime":{"state":"starting","reachable":false}}}'
        fi
        ;;
    "repo show")
        if [ "${ORCA_REPO:-registered}" = registered ]; then
            echo '{"ok":true,"result":{"repo":{"id":"repo1"}}}'
        else
            echo '{"ok":false,"error":{"code":"selector_not_found"}}'
            exit 1
        fi
        ;;
    "worktree create")
        repo=$(flag repo "$@"); repo=${repo#path:}
        name=$(flag name "$@")$ORCA_NAME_SUFFIX
        branch=$(flag branch "$@")$ORCA_BRANCH_SUFFIX
        base=${ORCA_BASE:-$(flag base-branch "$@")}
        path="$ORCA_WS/$name"
        mkdir -p "$ORCA_WS"
        git -C "$repo" worktree add -q --no-track -b "$branch" "$path" "$base" >&2 || exit 1
        head=$(git -C "$path" rev-parse HEAD)
        python3 -I - "$path" "$branch" "$head" "$ORCA_DIR/worktree.json" "${ORCA_CREATE_SHAPE:-full}" <<'PY'
import json, sys
path, branch, head, saved, shape = sys.argv[1:]
wt = {"id": "repo1::" + path, "path": path, "branch": "refs/heads/" + branch, "head": head}
json.dump(wt, open(saved, "w"))
if shape == "bare":
    print(json.dumps({"ok": True, "result": {"worktreeId": wt["id"]}}))
else:
    print(json.dumps({"ok": True, "result": {"worktree": wt}}))
PY
        ;;
    "worktree show")
        python3 -I - "$ORCA_DIR/worktree.json" <<'PY'
import json, sys
print(json.dumps({"ok": True, "result": {"worktree": json.load(open(sys.argv[1]))}}))
PY
        ;;
    "worktree rm")
        path=$(flag worktree "$@"); path=${path#path:}
        if [ "${ORCA_RM_FAIL:-}" = 1 ]; then
            echo '{"ok":false,"error":{"code":"worktree_removal_in_progress"}}' >&2
            exit 1
        fi
        main=$(git -C "$path" worktree list --porcelain | sed -n '1s/^worktree //p')
        git -C "$main" worktree remove "$path" >&2 || exit 1
        echo '{"ok":true,"result":{"removed":true}}'
        ;;
    "agent launch")
        case "${ORCA_LAUNCH_LOST:-}" in
            id) echo '{"ok":false,"error":{"code":"agent_session_operation_unknown","data":{"launchOutcome":"unknown","operationId":"op-2"}}}'; exit 1 ;;
            noid) echo '{"ok":false,"error":{"code":"agent_session_operation_unknown","data":{"launchOutcome":"unknown"}}}'; exit 1 ;;
        esac
        printf '{"ok":true,"result":{"operationId":"op-1","prompt":{"outcome":"%s"}}}\n' \
            "${ORCA_PROMPT_OUTCOME:-handed-to-terminal}"
        ;;
    "terminal create")
        if [ "${ORCA_TERMINAL_FAIL:-}" = 1 ]; then
            echo '{"ok":false,"error":{"code":"worktree_not_found"}}'
            exit 1
        fi
        flag command "$@" >"$ORCA_DIR/command"
        echo '{"ok":true,"result":{"terminal":{"handle":"term-1"}}}'
        ;;
    "terminal close")
        case "${ORCA_CLOSE:-full}" in
            full) echo '{"ok":true,"result":{"closed":2,"stopped":2,"retiredSurfaces":true}}' ;;
            empty) echo '{"ok":true,"result":{"closed":0,"stopped":0,"retiredSurfaces":true}}' ;;
            fail) echo '{"ok":false,"error":{"code":"terminal_stop_live"}}'; exit 1 ;;
        esac
        ;;
    *) echo "fake orca: unexpected command: $*" >&2; exit 2 ;;
esac
EOF
chmod +x "$FAKEBIN/orca"

# The fake claude. Its sessions are the rows of $CLAUDE_DIR/rows.json, and time
# is the number in $CLAUDE_DIR/clock, which only the fake sleep advances. A
# row's "timeline" says what it reads from a number of seconds after its start:
# "0=idle/working 3=busy/working 9=-/failed" is status/state, where status "-"
# means the process is gone. Rows are listed as Claude Code 2.1.354 lists them:
# `status` and `pid` only with a process, `id` and `state` only for background
# sessions. Every call except `agents` is logged to $CLAUDE_DIR/log. Steering:
#   CLAUDE_TIMELINE                  the timeline of a session `--bg` starts
#   CLAUDE_BG untrusted|error        `--bg` exits 1 and starts nothing
#   CLAUDE_BG warns                  it starts one and prints a warning
#   CLAUDE_BG_HOOK                   a command run before the new session is listed
#   CLAUDE_LIST garbage|fail|object  what `agents` answers instead of the rows
#   CLAUDE_LIST_AT                   the time from which it does so (default 0)
#   CLAUDE_STOP stuck|slow           `stop` does nothing, or takes 5 seconds
# The log line of `stop` and `rm` says whether the session's folder and the
# plan's record still exist, which shows the order of a cleanup.
cat >"$FAKEBIN/claude" <<'EOF'
#!/usr/bin/env python3
import json, os, subprocess, sys

D = os.environ["CLAUDE_DIR"]
ROWS = D + "/rows.json"
args = sys.argv[1:]
rows = json.load(open(ROWS))
clock = int(open(D + "/clock").read())


def save():
    with open(ROWS, "w") as f:
        json.dump(rows, f)


def log(text):
    with open(D + "/log", "a", newline="\n") as f:
        f.write(text + "\n")


def here():
    return os.getcwd().replace("\\", "/") if os.name == "nt" else os.getcwd()


def now(row):
    status, state = "-", "stopped"
    for step in row["timeline"].split():
        at, value = step.split("=")
        if clock - row["start"] >= int(at):
            status, state = value.split("/")
    return status, state


if args[:1] == ["agents"]:
    how = os.environ.get("CLAUDE_LIST", "")
    if clock < int(os.environ.get("CLAUDE_LIST_AT", 0)):
        how = ""
    if how == "fail":
        sys.exit("agents: cannot reach the background service")
    if how == "garbage":
        print("not json")
        sys.exit(0)
    if how == "object":
        print("{}")
        sys.exit(0)
    out = []
    for i, row in enumerate(rows):
        status, state = now(row)
        kind = row.get("kind", "background")
        shown = {"cwd": row["cwd"], "kind": kind, "startedAt": row.get("startedAt", 1000 + i)}
        if kind == "background":
            shown.update(id=row["id"], state=state)
        if status != "-":
            shown.update(pid=100 + i, status=status)
        out.append(shown)
    print(json.dumps(out, indent=2))
elif args[:1] == ["--bg"]:
    log("bg cwd=%s args=%s" % (here(), " ".join(args[1:])))
    hook = os.environ.pop("CLAUDE_BG_HOOK", "")
    if hook:
        subprocess.run([os.environ["TEST_BASH"], "-c", hook])
    how = os.environ.get("CLAUDE_BG", "")
    if how == "untrusted":
        sys.exit("Workspace not trusted. Run `claude` in %s once and accept the trust prompt, then retry." % os.getcwd())
    if how == "error":
        sys.exit("error: unknown option")
    new = "new%05d" % len(rows)
    rows.append({"id": new, "cwd": os.getcwd(), "start": clock, "launched": True,
                 "startedAt": int(os.environ.get("CLAUDE_NEW_STARTED_AT", 1000 + len(rows))),
                 "timeline": os.environ.get("CLAUDE_TIMELINE") or "0=idle/working 3=busy/working"})
    save()
    if how == "warns":
        print("warning: plugin x is not trusted", file=sys.stderr)
    print("backgrounded \u00b7 " + new)
elif args[:1] in (["stop"], ["rm"]):
    row = next((r for r in rows if r["id"] == args[1]), None)
    record = subprocess.run(["git", "-C", os.environ["CLAUDE_MAIN"], "config", "--local",
                             "--get-regexp", r"^plan-worktree\..*\.path$"],
                            capture_output=True, text=True).stdout
    there = row is not None and os.path.isdir(row["cwd"])
    log("%s %s folder=%s record=%s" % (args[0], args[1], "yes" if there else "no", "yes" if record else "no"))
    if row is None:
        sys.exit("No session matching '%s'" % args[1])
    how = os.environ.get("CLAUDE_STOP", "")
    if args[0] == "rm":
        rows.remove(row)
    elif how != "stuck":
        status, state = now(row)
        end = "failed" if state == "failed" else "stopped"
        row["start"] = clock
        row["timeline"] = "0=%s/%s 5=-/%s" % (status, state, end) if how == "slow" else "0=-/" + end
    save()
else:
    log("run cwd=%s args=%s" % (here(), " ".join(args)))
EOF
chmod +x "$FAKEBIN/claude"

# The fake sleep advances the fake claude's clock and returns at once. It notes
# each wait in $CLAUDE_DIR/sleeps. $SLEEP_HOOK, when set, is run by the first
# wait, so a case can change something while the script waits. No wait in the
# script may add up to 1000 seconds, so past that the caller is ended.
cat >"$FAKEBIN/sleep" <<'EOF'
#!/bin/bash
printf '%s\n' "$1" >>"$CLAUDE_DIR/sleeps"
echo $(($(cat "$CLAUDE_DIR/clock") + $1)) >"$CLAUDE_DIR/clock"
if [ -n "${SLEEP_HOOK:-}" ] && [ "$(wc -l <"$CLAUDE_DIR/sleeps")" -eq 1 ]; then eval "$SLEEP_HOOK"; fi
[ -z "${SLEEP_ALWAYS:-}" ] || . "$SLEEP_ALWAYS"
[ "$(cat "$CLAUDE_DIR/clock")" -lt 1000 ] || kill "$PPID"
exit 0
EOF
chmod +x "$FAKEBIN/sleep"

# type_line <text>: run <text> as if typed at a prompt. That is zsh, the macOS
# login shell, whose word splitting and globbing differ from bash's, or bash on
# a system without zsh, as most Linux ones are. The caller sets PATH.
if [ -x /bin/zsh ]; then
    type_line() { /bin/zsh -f -c "$1"; }
else
    type_line() { /bin/bash --noprofile --norc -c "$1"; }
fi

CASE=
OUT=
RC=0
SLUG=foo

# fixture <name>: a main checkout at $M on main, opted in with landing.branch,
# whose second commit ($PLAN) adds plans/$SLUG.md and plans/$SLUG-p1.md.
# $ORCA_DIR holds the fake orca's log and state; $ORCA_WS is where the fake
# creates worktrees. $CLAUDE_DIR holds the fake claude's sessions, clock and log.
# Every steering variable is reset, and the launcher is orca unless a case
# changes it, because most cases here are about Orca.
fixture() {
    D="$TMP/$1"
    M="$D/main"
    mkdir -p "$D/orca" "$D/claude"
    git config --global plan-worktree.launcher "$([ "$WINDOWS" = yes ] && echo claude || echo orca)"
    git init -q -b main "$M"
    (
        cd "$M" || exit 1
        printf 'r\n' >README.md
        git add -A && git commit -qm init
        mkdir plans && printf 'plan\n' >"plans/$SLUG.md" && printf 'p1\n' >"plans/$SLUG-p1.md"
        git add -A && git commit -qm 'approve plan'
        git config landing.branch main
    ) || bad "fixture $1 could not be built"
    PLAN=$(git -C "$M" rev-parse HEAD)
    export ORCA_DIR="$D/orca" ORCA_LOG="$D/orca/log" ORCA_WS="$D/ws"
    [ "$WINDOWS" = no ] || ORCA_WS="$D/main-worktrees" # where the launcher used there puts them
    : >"$ORCA_LOG"
    unset ORCA_STATE ORCA_REPO ORCA_CREATE_SHAPE ORCA_BRANCH_SUFFIX ORCA_NAME_SUFFIX \
        ORCA_BASE ORCA_PROMPT_OUTCOME ORCA_RM_FAIL ORCA_TERMINAL_FAIL ORCA_LAUNCH_LOST ORCA_CLOSE
    export ORCA_BRANCH_SUFFIX= ORCA_NAME_SUFFIX=
    export CLAUDE_DIR="$D/claude" CLAUDE_MAIN="$M"
    echo '[]' >"$CLAUDE_DIR/rows.json"
    echo 0 >"$CLAUDE_DIR/clock"
    : >"$CLAUDE_DIR/log"
    : >"$CLAUDE_DIR/sleeps"
    unset CLAUDE_TIMELINE CLAUDE_BG CLAUDE_BG_HOOK CLAUDE_LIST CLAUDE_LIST_AT CLAUDE_STOP SLEEP_HOOK ORCA_WORKSPACE_ID
}

# run_pw [args...]: run the script from $M (or $RUN_IN when set) with the
# fake orca on PATH (or $RUN_PATH when set).
run_pw() {
    OUT=$(cd "${RUN_IN:-$M}" && PATH="${RUN_PATH:-$FAKEBIN:$BASEPATH}" bash "$PW" "$@" 2>&1)
    RC=$?
}

want_rc() {
    if [ "$RC" = "$1" ]; then ok; else bad "${2:-} want exit $1, got $RC; output: $OUT"; fi
}
want_first() {
    local first=${OUT%%
*}
    case "$first" in
        "$1"*) ok ;;
        *) bad "${2:-} first line should start with '$1', got: $first" ;;
    esac
}
want_out() {
    case "$OUT" in
        *"$1"*) ok ;;
        *) bad "${2:-output} should contain '$1'; got: $OUT" ;;
    esac
}
want_not_out() {
    case "$OUT" in
        *"$1"*) bad "${2:-output} should not contain '$1'; got: $OUT" ;;
        *) ok ;;
    esac
}
want_eq() {
    if [ "$2" = "$3" ]; then ok; else bad "$1: want '$2', got '$3'"; fi
}
want_true() {
    if eval "$2"; then ok; else bad "$1"; fi
}
# orca_log_has <text>: some fake orca invocation contained <text>.
orca_log_has() { grep -qF -- "$1" "$ORCA_LOG"; }
# orca_called <subcommand>: some fake orca invocation was that subcommand (a
# --command text that merely mentions it does not count).
orca_called() { grep -q "^$1 " "$ORCA_LOG"; }

# keep_folder <folder>: make its file impossible to delete, until free_folder. On
# Windows a program has it open.
keep_folder() {
    if [ "$WINDOWS" = no ]; then chmod 555 "$1"; return; fi
    python3 -c 'import sys, time
with open(sys.argv[1] + "/file"):
    open(sys.argv[2], "w").close()
    time.sleep(90)' "$1" "$D/kept" &
    KEEPER=$!
    local i
    for i in $(seq 1 100); do [ ! -e "$D/kept" ] || break; /bin/sleep 0.1; done
}
free_folder() {
    if [ "$WINDOWS" = no ]; then chmod 755 "$1"; return; fi
    kill -9 "$KEEPER" 2>/dev/null
    wait "$KEEPER" 2>/dev/null
}

# launcher <value>: the launcher of this fixture's repository.
launcher() { git -C "$M" config --local plan-worktree.launcher "$1"; }
# claude_log_has <text>: some logged fake claude call contained <text>.
claude_log_has() { grep -qF -- "$1" "$CLAUDE_DIR/log"; }
# record <key>: that value of the slug's record.
record() { git -C "$M" config --local --get "plan-worktree.$SLUG.$1"; }

# state: every ref, worktree and plan-worktree config entry of $M, so two
# snapshots are equal only when no branch, worktree or record changed.
state() {
    git -C "$M" for-each-ref --format='%(refname) %(objectname)'
    git -C "$M" worktree list --porcelain
    git -C "$M" config --local --get-regexp '^plan-worktree\.' || true
    git -C "$M" status --porcelain
}

# ── Cases ───────────────────────────────────────────────────────────────────

# not_opted_in_row <subcommand>: in a repository without landing.branch, the
# subcommand says so, calls no orca and changes nothing.
not_opted_in_row() {
    local label=$1 before
    fixture "noopt-$label"
    git -C "$M" config --unset landing.branch
    git -C "$M" worktree add -q -b other "$D/other"
    before=$(state)
    case $label in
        create) run_pw create "$SLUG" "$PLAN" ;;
        find) run_pw find "$SLUG" ;;
        remove) run_pw remove "$D/other" --delete-branch other --delay 0 ;;
    esac
    want_rc 15 "[$label]"
    want_first not-opted-in "[$label]"
    want_out "landing.branch" "[$label] output"
    want_eq "[$label] orca calls" "" "$(cat "$ORCA_LOG")"
    want_eq "[$label] repository state" "$before" "$(state)"
}
case_not_opted_in() {
    not_opted_in_row create
    not_opted_in_row find
    not_opted_in_row remove
}

# unusable_row <label> <reason>: with Orca unusable in the way <label> names,
# create says so and prints the plain-Git and claude commands and runs none of them.
unusable_row() {
    local label=$1 before
    fixture "unusable-$label"
    before=$(state)
    case $label in
        missing) RUN_PATH="$NOORCA:$BASEPATH" ;;
        starting) export ORCA_STATE=starting ;;
        unregistered) export ORCA_REPO=unknown ;;
    esac
    run_pw create "$SLUG" "$PLAN"
    RUN_PATH=
    want_rc 30 "[$label]"
    want_first "printed: Orca is not usable here ($2)" "[$label]"
    want_out "git -C '$M' worktree add --no-track -b 'plan/$SLUG' '$D/main-worktrees/$SLUG' 'main'" "[$label] output"
    want_out "cd '$D/main-worktrees/$SLUG' && claude '$PROMPT $SLUG'" "[$label] output"
    want_true "[$label] no worktree create" "! orca_log_has 'worktree create'"
    want_true "[$label] no agent launch" "! orca_log_has 'agent launch'"
    want_eq "[$label] repository state" "$before" "$(state)"
}
case_create_orca_unusable() {
    unusable_row missing "orca is not on PATH"
    unusable_row starting "it is not running"
    unusable_row unregistered "it does not have this repository"
}

# Reading Orca's answers takes Python. Without it a ready Orca must not be
# reported as unusable, which would send the user looking at Orca; the script
# says what is missing and does nothing. Where there is no Orca, nothing needs
# Python and the commands are printed as usual.
case_no_python() {
    fixture no-python
    local tool before
    mkdir "$D/bin"
    for tool in basename bash cat git grep sed sort tr; do
        tool_link "$tool" "$D/bin"
    done
    RUN_PATH="$(cd "$D/bin" && pwd)"
    run_pw create "$SLUG" "$PLAN"
    want_rc 30 "[no orca]"
    if [ "$WINDOWS" = yes ]; then
        with_orca "a ready Orca without Python"
    else
        ln -s "$FAKEBIN/orca" "$D/bin/orca"
        git -C "$M" worktree add -q -b other "$D/other"
        before=$(state)
        run_pw create "$SLUG" "$PLAN"
        want_rc 1 "[create]"
        want_first "failed: python3" "[create]"
        run_pw remove "$D/other" --delay 0
        want_rc 1 "[remove]"
        want_first "failed: python3" "[remove]"
    fi
    # Claude Code's session list takes Python too, so its launcher says the same.
    launcher claude
    ln -s "$FAKEBIN/claude" "$D/bin/claude"
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc 1 "[claude]"
    want_first "failed: python3" "[claude]"
    want_eq "repository state" "$before" "$(state)"
}

# printed_line <text>: the printed command line (leading indent stripped)
# that contains <text>.
printed_line() { printf '%s\n' "$OUT" | grep -F -- "$1" | head -1 | sed 's/^  //'; }
# run_printed <text>: type that printed line from the main checkout, as an
# operator following the fallback would.
run_printed() {
    PRINTED=$(cd "$M" && PATH="${RUN_WITH:-$BASEPATH}" type_line "$(printed_line "$1")" 2>&1)
    PRINTED_RC=$?
}

# fallback_create_row <label>: following create's printed fallback (one
# line, typed at a prompt with a fake `claude` on PATH) records the worktree, so
# find locates it before its first commit, and then starts claude there. When
# a record write fails (here a held config lock), claude is never started.
fallback_create_row() {
    local label=$1 home_was=$HOME wt
    fixture "create-fallback-$label"
    wt="$D/main-worktrees/$SLUG"
    if [ "$label" = root ]; then
        # A configured root, written the ways a person might: with ~, doubled
        # and trailing slashes, and through a link. Git lists the worktree by
        # its real path, so the record must hold that one or find misses it.
        mkdir "$D/real home"
        link "$D/real home" "$D/home"
        export HOME="$D/home"
        git config --global plan-worktree.root '~/work//trees/'
        wt="$D/real home/work/trees/main/$SLUG"
    fi
    export ORCA_STATE=starting
    [ "$WINDOWS" = no ] || launcher print
    mkdir -p "$D/claudebin"
    printf '#!/usr/bin/env python3\nimport os, sys\nopen("%s", "a", newline="\\n").write(os.getcwd().replace(os.sep, "/") + "|" + " ".join(sys.argv[1:]) + "\\n")\n' "$D/claude.log" >"$D/claudebin/claude"
    chmod +x "$D/claudebin/claude"
    run_pw create "$SLUG" "$PLAN"
    want_rc 30 "[$label]"
    [ "$label" = locked ] && : >"$M/.git/config.lock"
    export HOME=$home_was
    [ "$label" = root ] && git config --global --remove-section plan-worktree
    case "$OUT" in
        *"cd '$wt'"*)
            PRINTED=$(cd "$M" && PATH="$(cd "$D/claudebin" && pwd):$BASEPATH" type_line "$(printed_line "worktree add")" 2>&1)
            PRINTED_RC=$? ;;
        *) PRINTED_RC=skipped; bad "[$label] fallback path is not in this case's scratch folder; not running it: $OUT" ;;
    esac
    rm -f "$M/.git/config.lock"
    if [ "$label" = locked ]; then
        want_true "[$label] claude not started" "[ ! -s '$D/claude.log' ]"
        return
    fi
    want_eq "[$label] printed line ran" 0 "$PRINTED_RC"
    want_eq "[$label] claude started in the worktree" "$wt|/plan $SLUG" "$(cat "$D/claude.log" 2>/dev/null)"
    run_pw find "$SLUG"
    want_rc 0 "[$label find]"
    want_out "  path $wt" "[$label find] output"
    want_out "  branch plan/$SLUG" "[$label find] output"
}
case_create_fallback_recorded() {
    fallback_create_row ok
    fallback_create_row locked
    fallback_create_row root
}

# A relative root would mean a different folder for each place it is run from.
case_create_relative_root() {
    fixture relative-root
    git -C "$M" config --local plan-worktree.root trees
    export ORCA_STATE=starting
    run_pw create "$SLUG" "$PLAN"
    want_rc 13
    want_first refused
    want_out "plan-worktree.root"
}

# A plan commit that is not on refs/heads/main is refused before anything is
# created: a session launched on a tree without the plan would run
# `/plan <slug>` as plan creation.
case_create_plan_not_on_main() {
    fixture plan-not-on-main
    git -C "$M" switch -q -c side
    printf 'side\n' >"$M/plans/$SLUG.md"
    git -C "$M" commit -qam 'unlanded plan edit'
    local side
    side=$(git -C "$M" rev-parse HEAD)
    git -C "$M" switch -q main
    local before
    before=$(state)
    run_pw create "$SLUG" "$side"
    want_rc 13
    want_first refused
    want_out "$side"
    want_true "no worktree create" "! orca_log_has 'worktree create'"
    want_eq "repository state" "$before" "$(state)"
}

# A create Orca suffixed (the requested branch and name were taken): the
# script records and reports what Orca actually created, launches Claude in a
# terminal there with `/plan <slug>`, and reports the delivered prompt.
case_create_launched() {
    fixture launched
    export ORCA_BRANCH_SUFFIX=-2 ORCA_NAME_SUFFIX=-2
    local wt="$ORCA_WS/$SLUG-2"
    run_pw create "$SLUG" "$PLAN"
    want_rc 0
    want_first launched
    want_out "plan/$SLUG-2"
    want_out "$wt"
    want_eq "recorded branch" "plan/$SLUG-2" "$(git -C "$M" config --local --get "plan-worktree.$SLUG.branch")"
    want_eq "recorded path" "$wt" "$(git -C "$M" config --local --get "plan-worktree.$SLUG.path")"
    want_true "worktree created from local main with no agent" \
        "orca_log_has 'worktree create --repo path:$M --name $SLUG --branch plan/$SLUG --base-branch main --no-parent --json'"
    want_true "agent launched in a terminal with the plan prompt" \
        "orca_log_has 'agent launch --agent claude --surface terminal --worktree path:$wt --prompt /plan $SLUG --json'"
    want_eq "worktree HEAD" "$PLAN" "$(git -C "$wt" rev-parse HEAD 2>/dev/null)"
}

# The model and effort of the execution session come from Git config, where a
# value in the repository wins over the machine's. Orca's launch, the retry line
# for it (which must repeat the original command, or the retry could start the
# session on another model) and the printed fallback all carry them. A model id
# may hold brackets, which zsh would expand in an unquoted word.
case_create_model_settings() {
    fixture model
    git config --global plan-worktree.model haiku
    git config --global plan-worktree.effort medium
    git -C "$M" config --local plan-worktree.model 'opus[1m]'
    export ORCA_PROMPT_OUTCOME=not-delivered
    run_pw create "$SLUG" "$PLAN"
    want_true "Orca launches with them" \
        "orca_log_has 'agent launch --agent claude --surface terminal --model opus[1m] --effort medium --worktree path:$ORCA_WS/$SLUG '"
    want_out "--surface terminal --model 'opus[1m]' --effort 'medium' --worktree 'path:$ORCA_WS/$SLUG' --prompt '/plan $SLUG' --retry-launch 'op-1'" "retry line"
    fixture model-printed
    git -C "$M" config --local plan-worktree.model 'opus[1m]'
    export ORCA_STATE=starting
    run_pw create "$SLUG" "$PLAN"
    want_out "&& claude --model 'opus[1m]' --effort 'medium' '/plan $SLUG'" "printed line"
    git config --global --remove-section plan-worktree
}

# Orca refuses an effort without a model, and it would do so only after the
# worktree exists. Create refuses first. The claude command takes an effort alone.
case_create_effort_alone() {
    fixture effort-alone
    git -C "$M" config --local plan-worktree.effort high
    local before
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc 13
    want_first refused
    want_out "plan-worktree.model"
    want_eq "repository state" "$before" "$(state)"
    export ORCA_STATE=starting
    run_pw create "$SLUG" "$PLAN"
    want_rc 30 "[printed]"
    want_out "&& claude --effort 'high' '/plan $SLUG'" "[printed]"
}

# A create result without result.worktree: the path and branch come from
# `orca worktree show` of the reported id, suffix included.
case_create_bare_result() {
    fixture bare-result
    export ORCA_CREATE_SHAPE=bare ORCA_BRANCH_SUFFIX=-2 ORCA_NAME_SUFFIX=-2
    local wt="$ORCA_WS/$SLUG-2"
    run_pw create "$SLUG" "$PLAN"
    want_rc 0
    want_first launched
    want_true "worktree show by id" "orca_log_has 'worktree show --worktree id:repo1::$wt --json'"
    want_eq "recorded branch" "plan/$SLUG-2" "$(git -C "$M" config --local --get "plan-worktree.$SLUG.branch")"
    want_eq "recorded path" "$wt" "$(git -C "$M" config --local --get "plan-worktree.$SLUG.path")"
    want_true "agent launched there" "orca_log_has 'agent launch --agent claude --surface terminal --worktree path:$wt '"
}

# A worktree create that fails (here Git cannot add it) is reported as
# failed with Orca's output; nothing is launched or recorded. Beyond the
# phase's listed cases: without it a failed create read as an empty path and
# was reported as launched.
case_create_orca_failed() {
    fixture orca-failed
    export ORCA_BASE=no-such-ref
    run_pw create "$SLUG" "$PLAN"
    want_rc 1
    want_first failed
    want_out "no-such-ref"
    want_true "no agent launch" "! orca_log_has 'agent launch'"
    want_eq "no record" "" "$(git -C "$M" config --local --get-regexp '^plan-worktree\.' || true)"
}

# Orca made the worktree from a base without the plan (as if it resolved
# origin/main): no agent is launched, and the clean, agentless worktree, its
# branch and its record are removed.
case_create_plan_missing_in_worktree() {
    fixture plan-missing
    export ORCA_BASE=main~1
    local wt="$ORCA_WS/$SLUG"
    run_pw create "$SLUG" "$PLAN"
    want_rc 1
    want_first failed
    want_out "$PLAN"
    want_true "no agent launch" "! orca_log_has 'agent launch'"
    want_true "removed through Orca" "orca_log_has 'worktree rm --worktree path:$wt'"
    want_true "worktree gone" "! git -C '$M' worktree list --porcelain | grep -qF 'worktree $wt'"
    want_eq "branch deleted" "" "$(git -C "$M" branch --list "plan/$SLUG")"
    want_eq "no record" "" "$(git -C "$M" config --local --get-regexp '^plan-worktree\.' || true)"
}

# dup_row <label> <word> <rc> <named>: create refuses, naming <named> (in which
# @WS@ stands for the fixture's $ORCA_WS), when an
# execution already exists, was interrupted or was abandoned, and creates or
# launches nothing more. The second create of each row is the one under test.
dup_row() {
    local label=$1 word=$2 rc=$3 named=$4 before
    fixture "dup-$label"
    named=${named//@WS@/$ORCA_WS}
    case $label in
        recorded_worktree) run_pw create "$SLUG" "$PLAN" ;;
        plan_branch) git -C "$M" branch "plan/$SLUG" ;;
        abandon_branch) git -C "$M" branch "$SLUG-abandon" ;;
        unlanded_phase)
            # A phase commit to the plan's shard on a branch main lacks,
            # with no record and an unrelated branch name.
            git -C "$M" switch -q -c sess
            printf 'p1 done\n' >"$M/plans/$SLUG-p1.md"
            git -C "$M" commit -qam 'phase p1'
            git -C "$M" switch -q main
            ;;
        recorded_branch)
            # A suffixed branch Orca made, whose worktree is gone.
            git -C "$M" branch "plan/$SLUG-3"
            git -C "$M" config --local "plan-worktree.$SLUG.branch" "plan/$SLUG-3"
            git -C "$M" config --local "plan-worktree.$SLUG.path" "$ORCA_WS/$SLUG-3"
            ;;
    esac
    : >"$ORCA_LOG"
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc "$rc" "[$label]"
    want_first "$word" "[$label]"
    want_out "$named" "[$label] output"
    want_true "[$label] no worktree create" "! orca_log_has 'worktree create'"
    want_true "[$label] no agent launch" "! orca_log_has 'agent launch'"
    want_eq "[$label] repository state" "$before" "$(state)"
}
case_create_duplicates() {
    dup_row recorded_worktree exists 20 "@WS@/$SLUG"
    dup_row plan_branch blocked 21 "plan/$SLUG"
    dup_row recorded_branch blocked 21 "plan/$SLUG-3"
    dup_row abandon_branch blocked 21 "$SLUG-abandon"
    dup_row unlanded_phase blocked 21 "sess"
}

# A branch for slug foo-2 (plan/foo-2) does not block slug foo.
case_create_similar_branch() {
    fixture similar-branch
    git -C "$M" branch "plan/$SLUG-2"
    run_pw create "$SLUG" "$PLAN"
    want_rc 0
    want_first launched
    want_eq "recorded branch" "plan/$SLUG" "$(git -C "$M" config --local --get "plan-worktree.$SLUG.branch")"
}

# PLAN_WORKTREE_TEST_PROMPT replaces the launch prompt, for the live probe
# only (a bare `/plan` lists plans instead of executing one). Beyond the
# phase's listed cases: the probe relies on it.
case_create_test_prompt() {
    fixture test-prompt
    OUT=$(cd "$M" && PLAN_WORKTREE_TEST_PROMPT=/plan PATH="$FAKEBIN:$BASEPATH" bash "$PW" create "$SLUG" "$PLAN" 2>&1)
    RC=$?
    want_rc 0
    want_true "bare prompt" "grep -q -- '--prompt /plan --json\$' '$ORCA_LOG'"
}

# A slug that is not a plain file-name word is refused: it becomes a branch
# name, a directory and a Git config key. Beyond the phase's listed cases.
case_bad_slug() {
    fixture bad-slug
    local before
    before=$(state)
    run_pw create 'a b' "$PLAN"
    want_rc 13 "[create]"
    want_first refused "[create]"
    run_pw find '../x'
    want_rc 13 "[find]"
    want_first refused "[find]"
    want_true "no orca calls" "[ ! -s '$ORCA_LOG' ]"
    want_eq "repository state" "$before" "$(state)"
}

# delivery_row <outcome> <rc> <word>: agent launch's result.prompt.outcome
# decides whether the prompt counts as delivered; only journaled and
# handed-to-terminal do. The worktree and record stay either way, and the
# launch is never retried as a fresh one.
delivery_row() {
    fixture "delivery-$1"
    export ORCA_PROMPT_OUTCOME=$1
    run_pw create "$SLUG" "$PLAN"
    want_rc "$2" "[$1]"
    want_first "$3" "[$1]"
    want_out "$ORCA_WS/$SLUG" "[$1] output"
    want_eq "[$1] agent launches" 1 "$(grep -c 'agent launch' "$ORCA_LOG")"
    want_eq "[$1] recorded path" "$ORCA_WS/$SLUG" "$(git -C "$M" config --local --get "plan-worktree.$SLUG.path")"
}
case_create_prompt_delivery() {
    delivery_row not-delivered 22 undelivered
    want_out "  retry cd '$M' && orca agent launch --agent claude --surface terminal --worktree 'path:$ORCA_WS/$SLUG' --prompt '/plan $SLUG' --retry-launch 'op-1' --json" "[not-delivered] retry command"
    delivery_row journaled 0 launched
}

# A lost launch reply carries the operation id in Orca's error data, not in
# result, so the retry line must take it from there; with no id Orca says a
# retry is unsafe, so no retry command may be printed; the retry line reads
# `retry none` instead.
case_create_launch_lost() {
    fixture launch-lost-id
    export ORCA_LAUNCH_LOST=id
    run_pw create "$SLUG" "$PLAN"
    want_rc 22 "[id]"
    want_out "  operation op-2" "[id] operation id from the error"
    want_out "--surface terminal --worktree 'path:$ORCA_WS/$SLUG' --prompt '/plan $SLUG' --retry-launch 'op-2' --json" "[id] retry uses the error's operation id"
    fixture launch-lost-noid
    export ORCA_LAUNCH_LOST=noid
    run_pw create "$SLUG" "$PLAN"
    want_rc 22 "[noid]"
    want_not_out "--retry-launch" "[noid] retry command"
    want_out "  retry none:" "[noid] output"
}

# find reports a fresh execution worktree (its tip still equals main, so no
# commit marks it) from the record create left.
case_find_fresh() {
    fixture find-fresh
    run_pw create "$SLUG" "$PLAN"
    want_rc 0 "[create]"
    run_pw find "$SLUG"
    want_rc 0
    want_first found
    want_out "  path $ORCA_WS/$SLUG"
    want_out "  branch plan/$SLUG"
}

# find reports none when there is no record, and when the recorded path is
# no longer a worktree of the repository.
case_find_none() {
    fixture find-none
    run_pw find "$SLUG"
    want_rc 24 "[no record]"
    want_first none "[no record]"
    fixture find-stale
    run_pw create "$SLUG" "$PLAN"
    git -C "$M" worktree remove "$ORCA_WS/$SLUG"
    run_pw find "$SLUG"
    want_rc 24 "[stale record]"
    want_first none "[stale record]"
}

# find never takes slug foo-2's worktree for slug foo's, or the reverse,
# although foo-2's branch looks like a suffixed plan/foo.
case_find_similar_slugs() {
    fixture find-similar
    run_pw create "$SLUG-2" "$PLAN"
    want_rc 0 "[create $SLUG-2]"
    run_pw find "$SLUG"
    want_rc 24 "[find $SLUG]"
    fixture find-similar-reverse
    run_pw create "$SLUG" "$PLAN"
    want_rc 0 "[create $SLUG]"
    run_pw find "$SLUG-2"
    want_rc 24 "[find $SLUG-2]"
}

# During an interrupted abandon the execution worktree sits on
# <slug>-abandon; find still reports it and names that branch.
case_find_abandon_branch() {
    fixture find-abandon
    run_pw create "$SLUG" "$PLAN"
    git -C "$ORCA_WS/$SLUG" switch -q -c "$SLUG-abandon" main
    run_pw find "$SLUG"
    want_rc 0
    want_first found
    want_out "  path $ORCA_WS/$SLUG"
    want_out "  branch $SLUG-abandon"
}

# remove_refused_row <label> <phrase>: remove refuses, saying <phrase>, and
# schedules nothing and changes nothing. Each row starts from a launched
# execution worktree $WT on plan/$SLUG (merged: its tip is main's).
remove_refused_row() {
    local label=$1 phrase=$2 target before
    fixture "rm-refused-$label"
    run_pw create "$SLUG" "$PLAN"
    WT="$ORCA_WS/$SLUG"
    target=$WT
    set -- --delete-branch "plan/$SLUG"
    case $label in
        main_checkout) target=$M; set -- ;;
        subagent)
            target="$M/.claude/worktrees/agent-x"
            git -C "$M" worktree add -q -b agent-x "$target"
            set --
            ;;
        untracked) printf 'notes\n' >"$WT/scratch.txt" ;;
        foreign)
            # Another repository's clean checkout. Beyond the phase's listed
            # rows: remove must only ever hand Orca a worktree of this
            # repository.
            target="$D/other-repo"
            git init -q "$target"
            set --
            ;;
        unmerged)
            printf 'p1 done\n' >"$WT/plans/$SLUG-p1.md"
            git -C "$WT" commit -qam 'phase p1'
            ;;
    esac
    : >"$ORCA_LOG"
    before=$(state)
    run_pw remove "$target" "$@" --delay 0
    want_rc 13 "[$label]"
    want_first refused "[$label]"
    want_out "$phrase" "[$label] output"
    want_true "[$label] nothing scheduled" "! orca_log_has 'terminal create'"
    want_true "[$label] nothing removed" "! orca_called 'worktree rm'"
    want_eq "[$label] repository state" "$before" "$(state)"
}
case_remove_refused() {
    remove_refused_row main_checkout "main checkout"
    remove_refused_row subagent "subagent"
    remove_refused_row untracked "scratch.txt"
    remove_refused_row unmerged "plan/$SLUG"
    remove_refused_row foreign "not a worktree of"
}

# With Orca unusable, remove prints the plain-Git commands and runs none.
case_remove_orca_unusable() {
    fixture rm-unusable
    run_pw create "$SLUG" "$PLAN"
    WT="$ORCA_WS/$SLUG"
    export ORCA_STATE=starting
    : >"$ORCA_LOG"
    local before
    before=$(state)
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
    want_rc 30
    want_first printed
    want_out "git -C '$M' worktree remove '$WT'"
    want_out "git -C '$M' branch -D 'plan/$SLUG'"
    want_out "git -C '$M' config --local --remove-section 'plan-worktree.$SLUG'"
    want_true "nothing scheduled" "! orca_log_has 'terminal create'"
    want_true "nothing removed" "! orca_called 'worktree rm'"
    want_eq "repository state" "$before" "$(state)"
}

# fallback_remove_row <label>: following remove's printed fallback removes
# the worktree, deletes the named branch and clears the record; when the
# worktree removal fails (it became dirty after remove checked it), the branch
# and record stay, so find still locates the execution.
fallback_remove_row() {
    local label=$1
    fixture "rm-fallback-$label"
    run_pw create "$SLUG" "$PLAN"
    WT="$ORCA_WS/$SLUG"
    export ORCA_STATE=starting
    [ "$WINDOWS" = no ] || git -C "$M" config --local "plan-worktree.$SLUG.launcher" print
    # An earlier cleanup failed; what it said is settled by this removal.
    mkdir -p "$M/.git/plan-worktree"
    echo "failed: earlier" >"$M/.git/plan-worktree/$SLUG-cleanup.log"
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
    want_rc 30 "[$label]"
    [ "$label" = dirty ] && printf 'late\n' >"$WT/late.txt"
    # The user runs the line later, with another branch checked out by then.
    [ "$label" = elsewhere ] && git -C "$M" checkout -q -b older main~1
    if [ "$label" = files-left ]; then
        echo cache >>"$M/.git/info/exclude"
        mkdir "$WT/cache"
        : >"$WT/cache/file"
        keep_folder "$WT/cache"
    fi
    # A commit made after remove had checked is on no other branch.
    [ "$label" = unlanded ] && git -C "$WT" commit -q --allow-empty -m late
    local line
    line=$(printed_line "worktree remove")
    run_printed "worktree remove"
    [ "$label" != files-left ] || free_folder "$WT/cache"
    if [ "$label" = dirty ]; then
        want_true "[$label] worktree kept" "git -C '$M' worktree list --porcelain | grep -qxF 'worktree $WT'"
        want_true "[$label] branch kept" "git -C '$M' show-ref --verify --quiet refs/heads/plan/$SLUG"
        want_eq "[$label] record kept" "$WT" "$(git -C "$M" config --local --get "plan-worktree.$SLUG.path")"
    elif [ "$label" = unlanded ]; then
        want_true "[$label] branch kept" "git -C '$M' show-ref --verify --quiet refs/heads/plan/$SLUG"
        want_eq "[$label] says so" "kept: plan/$SLUG" "$(printf '%s\n' "$PRINTED" | grep -o '^kept: [^ ]*')"
        want_eq "[$label] record cleared" "" "$(record path)"
    else
        run_pw status "$SLUG"
        want_not_out "  cleanup " "[$label] status"
        # The line, pasted again, leaves a new execution at another path alone.
        git -C "$M" config --local "plan-worktree.$SLUG.path" "$D/elsewhere"
        git -C "$M" worktree add -q -b "plan/$SLUG" "$D/elsewhere" main
        (cd "$M" && PATH="$BASEPATH" type_line "$line") >/dev/null 2>&1
        want_eq "[$label] record of the new execution" "$D/elsewhere" "$(record path)"
        git -C "$M" worktree remove "$D/elsewhere"
        git -C "$M" branch -q -D "plan/$SLUG"
        clear_plan_record
        want_eq "[$label] printed line ran" 0 "$PRINTED_RC"
        want_true "[$label] worktree gone" "! git -C '$M' worktree list --porcelain | grep -qxF 'worktree $WT'"
        want_eq "[$label] branch deleted" "" "$(git -C "$M" branch --list "plan/$SLUG")"
        want_eq "[$label] record cleared" "" "$(git -C "$M" config --local --get-regexp '^plan-worktree\.' || true)"
    fi
}
case_remove_fallback_executed() {
    fallback_remove_row clean
    fallback_remove_row dirty
    fallback_remove_row elsewhere
    fallback_remove_row unlanded
    # Root may delete everything, so nothing would be left.
    [ "$(id -u)" = 0 ] || fallback_remove_row files-left
}

# remove schedules the removal in a terminal of the main checkout's
# workspace, outside the worktree being removed, and returns at once.
case_remove_scheduled() {
    fixture rm-scheduled
    run_pw create "$SLUG" "$PLAN"
    WT="$ORCA_WS/$SLUG"
    : >"$ORCA_LOG"
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 5
    want_rc 0
    want_first scheduled
    want_out "  path $WT"
    want_out "  branch plan/$SLUG"
    want_out "  delay 5"
    # Inside the single-quoted bash -c script, 'x' is typed as '\''x'\''.
    want_true "the command sleeps the delay" "grep -qF \"sleep '\\''5'\\''\" '$ORCA_DIR/command'"
    want_true "terminal in the main checkout" \
        "orca_log_has 'terminal create --worktree path:$M --title $SLUG cleanup --command bash -c '"
    want_true "nothing removed yet" "! orca_called 'worktree rm'"
    want_true "worktree still there" "git -C '$M' worktree list --porcelain | grep -qxF 'worktree $WT'"
}

# A cleanup terminal Orca could not create is reported as failed, not
# scheduled. Beyond the phase's listed cases: without it the caller would
# announce a removal that never runs.
case_remove_terminal_failed() {
    fixture rm-terminal-failed
    run_pw create "$SLUG" "$PLAN"
    export ORCA_TERMINAL_FAIL=1
    run_pw remove "$ORCA_WS/$SLUG" --delete-branch "plan/$SLUG" --delay 0
    want_rc 1
    want_first failed
    want_out worktree_not_found
}

# A delay that is not a whole number of seconds is refused before anything is
# scheduled. Beyond the phase's listed cases: p2 passes the delay through.
case_remove_bad_delay() {
    fixture rm-bad-delay
    run_pw create "$SLUG" "$PLAN"
    : >"$ORCA_LOG"
    run_pw remove "$ORCA_WS/$SLUG" --delay 1m
    want_rc 13
    want_first refused
    want_true "nothing scheduled" "! orca_called 'terminal create'"
}

# abandon_fixture <name> [workspace dir]: a launched execution worktree $WT
# whose phase branch plan/$SLUG carries an unlanded phase commit, now
# switched to $SLUG-abandon, whose archive commit has landed on main (as an
# abandon leaves it).
abandon_fixture() {
    fixture "$1"
    [ -n "${2:-}" ] && export ORCA_WS="$D/$2"
    run_pw create "$SLUG" "$PLAN"
    want_rc 0 "[$1 create]"
    WT="$ORCA_WS/$SLUG"
    printf 'p1 done\n' >"$WT/plans/$SLUG-p1.md"
    git -C "$WT" commit -qam 'phase p1'
    git -C "$WT" switch -q -c "$SLUG-abandon" main
    mkdir -p "$WT/plans/archive"
    git -C "$WT" mv "plans/$SLUG.md" "plans/archive/$SLUG.md"
    git -C "$WT" commit -qm 'archive'
    git -C "$M" merge -q --ff-only "$SLUG-abandon"
}
# run_cleanup: type the scheduled --command from the main checkout, as the
# cleanup terminal does, with the fake orca on PATH.
run_cleanup() {
    CLEAN=$(cd "$M" && PATH="$FAKEBIN:$BASEPATH" type_line "$(cat "$ORCA_DIR/command")" 2>&1)
}

# cleanup_row <label> [workspace dir]: the cleanup removes the worktree,
# deletes the named merged branch, clears the record and leaves the unnamed
# unmerged phase branch alone, for a workspace path with a space too.
cleanup_row() {
    local label=$1
    abandon_fixture "cleanup-$label" "${2:-}"
    run_pw remove "$WT" --delete-branch "$SLUG-abandon" --delay 0
    want_rc 0 "[$label remove]"
    # Another branch is checked out by the time it runs.
    [ "$label" = elsewhere ] && git -C "$M" checkout -q -b older main~1
    run_cleanup
    want_true "[$label] worktree gone" "! git -C '$M' worktree list --porcelain | grep -qxF 'worktree $WT'"
    want_eq "[$label] named merged branch deleted" "" "$(git -C "$M" branch --list "$SLUG-abandon")"
    want_true "[$label] unnamed phase branch kept" "git -C '$M' show-ref --verify --quiet refs/heads/plan/$SLUG"
    want_eq "[$label] record cleared" "" "$(git -C "$M" config --local --get-regexp '^plan-worktree\.' || true)"
    case "$CLEAN" in
        *"deleted: $SLUG-abandon"*) ok ;;
        *) bad "[$label] cleanup should echo the deletion; got: $CLEAN" ;;
    esac
}
case_remove_cleanup() {
    # A resume has claimed the plan by the time it runs.
    abandon_fixture cleanup-starting
    run_pw remove "$WT" --delete-branch "$SLUG-abandon" --delay 0
    git -C "$M" config --local "plan-worktree.$SLUG.starting" $$
    run_cleanup
    want_true "[starting] worktree kept" "[ -d '$WT/plans' ]"
    want_eq "[starting] record kept" "$WT" "$(record path)"
    cleanup_row plain
    cleanup_row space "work space"
    cleanup_row elsewhere
}

# When Orca's removal fails, the cleanup deletes no branch, keeps the record
# and echoes the failure.
case_remove_cleanup_rm_failed() {
    abandon_fixture cleanup-rm-failed
    run_pw remove "$WT" --delete-branch "$SLUG-abandon" --delay 0
    want_rc 0 "[remove]"
    export ORCA_RM_FAIL=1
    run_cleanup
    want_true "named branch kept" "git -C '$M' show-ref --verify --quiet refs/heads/$SLUG-abandon"
    want_eq "record kept" "$WT" "$(git -C "$M" config --local --get "plan-worktree.$SLUG.path")"
    case "$CLEAN" in
        *worktree_removal_in_progress*"rm-failed: $WT"*) ok ;;
        *) bad "cleanup should echo Orca's error and the failure; got: $CLEAN" ;;
    esac
}

# With the launcher set to print, create prints the commands and runs none, even
# with a usable Orca. The value in the repository wins over the global one, which
# every fixture sets to orca. The printed commands record the launcher as print:
# the user starts that session by hand, and a record without one means Orca.
case_launcher_print() {
    fixture launcher-print
    launcher print
    local before
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc 30
    want_first "printed: plan-worktree.launcher is print"
    want_out "config --local 'plan-worktree.$SLUG.launcher' 'print' && "
    want_eq "orca calls" "" "$(cat "$ORCA_LOG")"
    want_eq "repository state" "$before" "$(state)"
}

# claude_case <name>: a fixture whose launcher is Claude Code, which is what a
# repository with nothing set gets: no launcher setting at all. $WT is where its
# worktree goes.
claude_case() {
    fixture "$1"
    git config --global --unset plan-worktree.launcher
    WT="$D/main-worktrees/$SLUG"
}

# With nothing set, create makes the worktree with Git, records it, and starts
# a background session there with `/plan <slug>`. Orca is usable here and is not
# called. The session reads idle for a moment before it is first busy, and it is
# reported launched only after it was busy in every sample for 15 seconds, with
# no two samples closer than 3 seconds.
case_claude_launched() {
    claude_case claude-launched
    export CLAUDE_TIMELINE="0=idle/working 1=busy/working"
    run_pw create "$SLUG" "$PLAN"
    want_rc 0
    want_first "launched: $SLUG on plan/$SLUG at $WT"
    want_out "  path $WT"
    want_out "  branch plan/$SLUG"
    want_out "  session new00000"
    want_eq "orca calls" "" "$(cat "$ORCA_LOG")"
    want_eq "worktree HEAD" "$PLAN" "$(git -C "$WT" rev-parse HEAD 2>/dev/null)"
    want_eq "recorded launcher" claude "$(record launcher)"
    want_eq "recorded branch" "plan/$SLUG" "$(record branch)"
    want_eq "recorded path" "$WT" "$(record path)"
    want_eq "one session started" "bg cwd=$WT args=--name $SLUG /plan $SLUG" "$(cat "$CLAUDE_DIR/log")"
    want_eq "seconds watched" 18 "$(cat "$CLAUDE_DIR/clock")"
    want_eq "waits shorter than 3 seconds" "" "$(awk '$1 < 3' "$CLAUDE_DIR/sleeps")"
}

# The session's model, effort and permission mode come from Git config, and
# nothing is passed for one that is not set (case_claude_launched). Claude Code
# takes an effort without a model. PLAN_WORKTREE_TEST_PROMPT and
# PLAN_WORKTREE_TEST_SETTINGS are for the live check only.
case_claude_flags() {
    claude_case claude-flags
    git -C "$M" config --local plan-worktree.effort high
    git -C "$M" config --local plan-worktree.permission-mode acceptEdits
    OUT=$(cd "$M" && PLAN_WORKTREE_TEST_PROMPT="${PROMPT%plan}nothing here" PLAN_WORKTREE_TEST_SETTINGS='{"a":false}' \
        PATH="$FAKEBIN:$BASEPATH" bash "$PW" create "$SLUG" "$PLAN" 2>&1)
    RC=$?
    want_rc 0
    want_eq "arguments" "bg cwd=$WT args=--name $SLUG --effort high --permission-mode acceptEdits --settings {\"a\":false} /nothing here" \
        "$(cat "$CLAUDE_DIR/log")"
    fixture flags-printed
    launcher print
    git -C "$M" config --local plan-worktree.permission-mode acceptEdits
    run_pw create "$SLUG" "$PLAN"
    want_out "&& claude --permission-mode 'acceptEdits' '$PROMPT $SLUG'" "[printed]"
}

# Orca's launch has no option for a permission mode, so create refuses before
# making anything instead of starting the session in another mode.
case_create_orca_permission_mode() {
    fixture orca-permission-mode
    git -C "$M" config --local plan-worktree.permission-mode acceptEdits
    local before
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc 13
    want_first refused
    want_out "plan-worktree.permission-mode"
    want_eq "repository state" "$before" "$(state)"
}

# verdict_row <label> <timeline> <rc> <word> <seconds watched>: what a session's
# first seconds make of the launch. The worktree and record stay either way, and
# only one session is ever started.
verdict_row() {
    claude_case "verdict-$1"
    export CLAUDE_TIMELINE=$2
    run_pw create "$SLUG" "$PLAN"
    want_rc "$3" "[$1]"
    want_first "$4" "[$1]"
    want_eq "[$1] seconds watched" "$5" "$(cat "$CLAUDE_DIR/clock")"
    want_eq "[$1] sessions started" 1 "$(grep -c '^bg ' "$CLAUDE_DIR/log")"
    want_out "  path $WT" "[$1] output"
    want_out "  session new00000" "[$1] output"
    [ "$4" = launched ] || want_out "  next claude attach new00000" "[$1] output"
    # Leaving an attached session does not end it.
    [ "$4" = launched ] || want_out "claude stop new00000" "[$1] output"
    want_eq "[$1] recorded path" "$WT" "$(record path)"
}
case_claude_launch_verdict() {
    verdict_row busy-then-failed "0=idle/working 1=busy/working 5=-/failed" 22 undelivered 6
    # A session that is not logged in reads idle and blocked, and never works.
    verdict_row never-busy "0=idle/blocked" 22 undelivered 30
    # A prompt for a person, such as a permission question, is a working session.
    verdict_row waiting "0=busy/working 4=waiting/blocked" 0 launched 6
    verdict_row busy-then-idle "0=busy/working 13=idle/working" 22 undelivered 15
    # A bad permission mode fails before it is ever busy; there is nothing to wait for.
    verdict_row failed-at-once "0=-/failed" 22 undelivered 0
    # A failed one can keep its process for a while.
    verdict_row failed-with-process "0=idle/failed" 22 undelivered 0
}

# The launch is judged by the session it started, not by one the user opens
# meanwhile, nor by an old one that is listed before the new one.
case_claude_launch_own_session() {
    claude_case own-session
    export -f sessions
    export M WT CLAUDE_TIMELINE="0=idle/blocked"
    export SLEEP_HOOK="python3 -I -c 'import json; p=\"$CLAUDE_DIR/rows.json\"; r=json.load(open(p)); r.append({\"id\": \"x\", \"cwd\": \"$WT\", \"kind\": \"interactive\", \"start\": 0, \"timeline\": \"0=busy/-\"}); json.dump(r, open(p, \"w\"))'"
    run_pw create "$SLUG" "$PLAN"
    want_first undelivered "[opened meanwhile]"
    recorded_plan own-session-old claude
    sessions "background 0=-/failed"
    export CLAUDE_TIMELINE="0=idle/working 3=busy/working"
    # The new one starts "before" the old one, so it is listed after it.
    export CLAUDE_NEW_STARTED_AT=1
    run_pw resume "$SLUG"
    want_first launched "[old failed one first]"
    unset CLAUDE_NEW_STARTED_AT
}

# A session list that cannot be read while the launch is watched is not taken for
# a working session, whatever the sample before it said.
case_claude_launch_unreadable() {
    claude_case launch-unreadable
    export CLAUDE_LIST=garbage CLAUDE_LIST_AT=6
    run_pw create "$SLUG" "$PLAN"
    want_rc 22
    want_first undelivered
    want_out "could not be read"
    want_eq "seconds watched" 6 "$(cat "$CLAUDE_DIR/clock")"
    want_eq "recorded path" "$WT" "$(record path)"
}

# A warning about trust from a launch that worked is not a refusal: taking it for
# one would remove the worktree under a running session.
case_claude_trust_warning() {
    claude_case trust-warning
    export CLAUDE_BG=warns
    run_pw create "$SLUG" "$PLAN"
    want_first launched
    want_true "worktree kept" "[ -d '$WT/plans' ]"
}

# In a repository Claude Code does not trust, `claude --bg` starts nothing. The
# worktree is still clean, so it, its branch and its record are removed, and the
# user is told to accept the trust prompt in the main checkout, whose answer
# covers its worktrees. The main checkout is on another branch here: deleting the
# new branch must not depend on what is checked out.
case_claude_untrusted() {
    claude_case untrusted
    git -C "$M" switch -q -c elsewhere main~1
    export CLAUDE_BG=untrusted
    local before
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc 1
    want_first failed
    want_out "run \`claude\` once in $M"
    want_eq "repository state" "$before" "$(state)"
    want_true "folder gone" "[ ! -e '$WT' ]"
}

# `claude --bg` failing for another reason started nothing either, so there is
# nothing to watch. What it said is shown.
case_claude_launch_error() {
    claude_case launch-error
    export CLAUDE_BG=error
    run_pw create "$SLUG" "$PLAN"
    want_rc 22
    want_first undelivered
    want_out "error: unknown option"
    want_out "  next once the cause is repaired, ${IN_BASH}bash '$PW' resume '$SLUG'"
    want_eq "seconds watched" 0 "$(cat "$CLAUDE_DIR/clock")"
    want_eq "recorded path" "$WT" "$(record path)"
}

# claude_unusable_row <label> <reason>: with Claude Code unusable, create prints
# the commands, says why, and changes nothing. Orca is usable here and is not
# tried instead.
claude_unusable_row() {
    local label=$1 before
    claude_case "claude-unusable-$label"
    before=$(state)
    case $label in
        missing)
            mkdir "$D/bin"
            ln -s "$FAKEBIN/orca" "$D/bin/orca"
            RUN_PATH="$(cd "$D/bin" && pwd):$BASEPATH"
            ;;
        *) export CLAUDE_LIST=$label ;;
    esac
    run_pw create "$SLUG" "$PLAN"
    RUN_PATH=
    want_rc 30 "[$label]"
    want_first "printed: $2" "[$label]"
    want_out "cd '$WT' && claude '$PROMPT $SLUG'" "[$label] output"
    want_eq "[$label] orca calls" "" "$(cat "$ORCA_LOG")"
    want_eq "[$label] sessions started" "" "$(cat "$CLAUDE_DIR/log")"
    want_eq "[$label] repository state" "$before" "$(state)"
}
case_claude_unusable() {
    claude_unusable_row missing "claude is not on PATH"
    # A Claude Code without a session list, or with one that cannot be read, could
    # start a session this script cannot see.
    claude_unusable_row fail "claude agents --json"
    claude_unusable_row object "claude agents --json"
}

# record_failed_row <launcher>: when the record cannot be written (here Git's
# config is locked), a session started anyway would be one nobody could find. So
# none is started, and the new worktree and branch are removed.
record_failed_row() {
    local before
    claude_case "record-failed-$1"
    launcher "$1"
    before=$(state)
    : >"$M/.git/config.lock"
    run_pw create "$SLUG" "$PLAN"
    rm -f "$M/.git/config.lock"
    want_rc 1 "[$1]"
    want_first "failed: the record" "[$1]"
    want_eq "[$1] sessions started" "" "$(cat "$CLAUDE_DIR/log")"
    want_true "[$1] no agent launch" "! orca_log_has 'agent launch'"
    want_eq "[$1] repository state" "$before" "$(state)"
}
case_create_record_failed() {
    record_failed_row claude
    with_orca record_failed_row orca
}

# plan-worktree.setup runs in the new worktree before the session starts, for
# both launchers, and is part of the printed command. The user's value may be a
# shell line.
setup_row() {
    claude_case "setup-$1"
    launcher "$1"
    [ "$1" = orca ] && WT="$ORCA_WS/$SLUG"
    git -C "$M" config --local plan-worktree.setup 'printf "%s|%s" "$(pwd -W 2>/dev/null || pwd)" "it'"'"'s" >"$SETUP_OUT" && echo noise'
    OUT=$(cd "$M" && SETUP_OUT="$D/setup.out" PATH="$FAKEBIN:$BASEPATH" bash "$PW" create "$SLUG" "$PLAN" 2>&1)
    RC=$?
    if [ "$1" = print ]; then
        want_true "[$1] not run by create" "[ ! -e '$D/setup.out' ]"
        PRINTED=$(cd "$M" && SETUP_OUT="$D/setup.out" PATH="$FAKEBIN:$BASEPATH" type_line "$(printed_line "worktree add")" 2>&1)
        want_true "[$1] claude started" "claude_log_has 'run cwd=$WT args=/plan $SLUG'"
    else
        want_first launched "[$1]"
    fi
    want_eq "[$1] ran in the worktree" "$WT|it's" "$(cat "$D/setup.out" 2>/dev/null)"
}
case_create_setup() {
    setup_row claude
    with_orca setup_row orca
    setup_row print
}

# When the setup command fails, no session starts in a half-prepared worktree.
# The worktree and its record stay, so the user can see what is wrong, and
# `resume` can start the session after the repair; a new create would refuse.
setup_failed_row() {
    claude_case "setup-failed-$1"
    launcher "$1"
    [ "$1" = orca ] && WT="$ORCA_WS/$SLUG"
    git -C "$M" config --local plan-worktree.setup 'echo no such module; exit 3'
    run_pw create "$SLUG" "$PLAN"
    want_rc 1 "[$1]"
    want_first "failed: plan-worktree.setup exited 3" "[$1]"
    want_out "  no such module" "[$1] output"
    want_out "resume '$SLUG'" "[$1] output"
    want_eq "[$1] sessions started" "" "$(cat "$CLAUDE_DIR/log")"
    want_true "[$1] no agent launch" "! orca_log_has 'agent launch'"
    want_eq "[$1] recorded path" "$WT" "$(record path)"
    want_true "[$1] worktree kept" "[ -d '$WT' ]"
}
case_create_setup_failed() {
    setup_failed_row claude
    with_orca setup_failed_row orca
}

# A setup that did not finish is known to the record: status says so, and resume
# runs the command again before it starts a session. (case_resume_after_crash has
# the one that was cut off.)
setup_repeated_row() {
    claude_case "setup-repeated-$1"
    launcher "$1"
    [ "$1" = orca ] && WT="$ORCA_WS/$SLUG"
    git -C "$M" config --local plan-worktree.setup "{ pwd -W 2>/dev/null || pwd; } >>'$D/runs'; [ -e '$D/repaired' ]"
    run_pw create "$SLUG" "$PLAN"
    want_rc 1 "[$1 create]"
    [ "$1" = claude ] || want_out "closing every terminal of its workspace in Orca" "[$1 create]"
    run_pw status "$SLUG"
    want_first stopped "[$1 status]"
    want_out "  next plan-worktree.setup did not finish" "[$1 status]"
    want_out "resume '$SLUG'" "[$1 status]"
    [ "$1" = claude ] || want_out "closing every terminal of its workspace in Orca" "[$1 status]"
    run_pw resume "$SLUG"
    want_rc 1 "[$1 still broken]"
    want_first "failed: plan-worktree.setup exited 1" "[$1 still broken]"
    want_eq "[$1] sessions started" "" "$(cat "$CLAUDE_DIR/log")"
    want_true "[$1] no agent launch" "! orca_log_has 'agent launch'"
    [ "$1" = claude ] || want_out "closed every terminal of this workspace" "[$1 still broken]"
    : >"$D/repaired"
    run_pw resume "$SLUG"
    want_rc 0 "[$1 repaired]"
    want_first launched "[$1 repaired]"
    want_eq "[$1] setup runs" "$WT|$WT|$WT|" "$(tr '\n' '|' <"$D/runs")"
    run_pw status "$SLUG"
    want_not_out "did not finish" "[$1 status afterwards]"
}
case_setup_repeated() {
    setup_repeated_row claude
    with_orca setup_repeated_row orca
}

# So does one whose session is started by hand: the printed create line records a
# setup that failed, and the line status and resume then give runs it again first.
case_setup_repeated_by_hand() {
    claude_case setup-by-hand
    launcher print
    git -C "$M" config --local plan-worktree.setup "echo run >>'$D/runs'; [ -e '$D/repaired' ]"
    mkdir -p "$M/.git/plan-worktree"
    echo "failed: earlier" >"$M/.git/plan-worktree/$SLUG-cleanup.log"
    run_pw create "$SLUG" "$PLAN"
    RUN_WITH="$FAKEBIN:$BASEPATH" run_printed "worktree add"
    want_true "create line stopped" "[ '$PRINTED_RC' -ne 0 ]"
    want_eq "sessions after the create line" "" "$(cat "$CLAUDE_DIR/log")"
    : >"$D/repaired"
    run_pw status "$SLUG"
    want_out "  next ${IN_SHELL:+run$IN_SHELL: }unless plan-worktree.setup still runs in a terminal, cd '$WT' && " "[status]"
    want_out "bash -c " "[status]"
    want_not_out "  cleanup " "[status]"
    run_pw resume "$SLUG"
    want_first printed "[resume]"
    want_out "unless plan-worktree.setup still runs in a terminal" "[resume]"
    RUN_WITH="$FAKEBIN:$BASEPATH" run_printed "cd '$WT'"
    want_eq "setup runs" 2 "$(grep -c run "$D/runs")"
    want_true "session started" "claude_log_has 'run cwd=$WT args=/plan $SLUG'"
    # The same line works again, from the shell's history, without the setup.
    RUN_WITH="$FAKEBIN:$BASEPATH" run_printed "cd '$WT'"
    want_eq "setup runs afterwards" 2 "$(grep -c run "$D/runs")"
    want_eq "sessions started" 2 "$(grep -c '^run ' "$CLAUDE_DIR/log")"
    run_pw status "$SLUG"
    want_not_out "bash -c" "[status afterwards]"
}

# From the record until its session is listed, a plan reads stopped although create
# is starting that session: while the setup command runs, and while `claude --bg`
# does. A resume then would start a second one.
resume_meanwhile_row() {
    local how=${1%-*} meanwhile
    if [ "$how" = create ]; then claude_case "meanwhile-$1"; else recorded_plan "meanwhile-$1" claude; fi
    # Once only: a resume that is wrongly let through would run this again, and so
    # on without end.
    meanwhile="[ ! -e '$D/once' ] || exit 0; : >'$D/once'; cd '$M'; bash '$PW' status '$SLUG' >'$D/status'; bash '$PW' resume '$SLUG' >'$D/resume'; CLAUDE_LIST=garbage bash '$PW' status '$SLUG' >'$D/blind'; true"
    case $1 in
        *-setup)
            git -C "$M" config --local plan-worktree.setup "$meanwhile"
            [ "$how" = create ] || git -C "$M" config --local "plan-worktree.$SLUG.setup" unfinished
            ;;
        *-launch) export CLAUDE_BG_HOOK=$meanwhile ;;
        # `claude --bg` has returned, and the new session reads stopped at first.
        *-late) export CLAUDE_TIMELINE="0=-/stopped 9=busy/working" SLEEP_HOOK=$meanwhile ;;
    esac
    if [ "$how" = create ]; then run_pw create "$SLUG" "$PLAN"; else run_pw resume "$SLUG"; fi
    want_first launched "[$1]"
    want_eq "[$1] sessions started" 1 "$(grep -c '^bg ' "$CLAUDE_DIR/log")"
    OUT=$(cat "$D/status")
    want_first stopped "[$1 status]"
    want_out "  next its session is being started" "[$1 status]"
    OUT=$(cat "$D/resume")
    want_first "refused: the session of $SLUG is being started" "[$1 resume]"
    # Without a session list, the by-hand command would start the second one.
    OUT=$(cat "$D/blind")
    want_first unknown "[$1 blind status]"
    want_out "  next its session is being started" "[$1 blind status]"
    want_not_out "&& claude" "[$1 blind status]"
    want_eq "[$1] nothing left of it in the record" "" "$(record starting)"
}
case_resume_meanwhile() {
    resume_meanwhile_row create-setup
    resume_meanwhile_row create-launch
    resume_meanwhile_row create-late
    resume_meanwhile_row resume-setup
    resume_meanwhile_row resume-launch
    # Process 1 exists and may not be signalled, as another sandbox's may not.
    recorded_plan starting-foreign-process claude
    git -C "$M" config --local "plan-worktree.$SLUG.starting" $LIVE_PID
    run_pw resume "$SLUG"
    want_first "refused: the session of $SLUG is being started by process $LIVE_PID" "[foreign process]"
    want_out "git -C '$M' config --local --unset 'plan-worktree.$SLUG.starting'" "[foreign process]"
    # Without its own claim in the record, resume starts nothing.
    recorded_plan starting-not-recorded claude
    : >"$M/.git/config.lock"
    run_pw resume "$SLUG"
    rm -f "$M/.git/config.lock"
    want_rc 1 "[not recorded]"
    want_first "failed: the record of $SLUG" "[not recorded]"
    want_eq "[not recorded] sessions started" "" "$(cat "$CLAUDE_DIR/log")"
    git -C "$M" config --local "plan-worktree.$SLUG.starting" $LIVE_PID
    # Without Python nobody can tell whether the process exists.
    mkdir "$D/nopython"
    printf '#!/bin/sh\nexit 127\n' >"$D/nopython/python3"
    chmod +x "$D/nopython/python3"
    RUN_PATH="$D/nopython:$FAKEBIN:$BASEPATH"
    run_pw status "$SLUG"
    want_out "  next its session is being started" "[no python]"
    RUN_PATH=
    # Nor is a worktree removed while a session is being started in it.
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
    want_rc 13 "[remove]"
    want_first "refused: the session of $SLUG is being started by process $LIVE_PID" "[remove]"
}

# The user opens a session in the worktree while the setup command runs there.
opened_during_setup_row() {
    claude_case "opened-during-setup-$1"
    launcher "$1"
    [ "$1" = orca ] && WT="$ORCA_WS/$SLUG"
    export -f sessions
    export M WT
    git -C "$M" config --local plan-worktree.setup "sessions 'interactive 0=idle/-'"
    run_pw create "$SLUG" "$PLAN"
    want_rc 13 "[$1]"
    want_first "refused: a session was opened in $WT" "[$1]"
    want_out "  next close it, and then ${IN_BASH}bash '$PW' resume '$SLUG'" "[$1]"
    want_true "[$1] no other session" "! claude_log_has 'bg cwd=' && ! orca_log_has 'agent launch'"
    want_eq "[$1] recorded path" "$WT" "$(record path)"
}
case_opened_during_setup() {
    opened_during_setup_row claude
    with_orca opened_during_setup_row orca
}

# A setup command may leave a process behind that keeps its output open.
case_setup_leaves_process() {
    claude_case setup-leaves-process
    git -C "$M" config --local plan-worktree.setup '/bin/sleep 60 & true'
    local begun=$SECONDS
    run_pw create "$SLUG" "$PLAN"
    want_first launched
    want_true "did not wait for it" "[ $((SECONDS - begun)) -lt 45 ]"
}

# A scheduled removal would end a session that a resume starts meanwhile. It says
# so in the record, until it has failed or should long be over.
case_resume_before_removal() {
    recorded_plan resume-before-cleanup claude
    export SLEEP_HOOK="cd '$M'; bash '$PW' resume '$SLUG' >'$D/resume'"
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 7
    wait_cleanup
    OUT=$(cat "$D/resume")
    want_first "refused: the removal of $WT is under way" "[claude]"
    want_true "[claude] worktree gone" "[ ! -e '$WT' ]"
    want_true "[claude] no session" "! claude_log_has 'bg cwd='"

    if [ "$WINDOWS" = yes ]; then
    with_orca "resume before and after an Orca removal, a late one, and one not scheduled"
    else
    recorded_plan resume-before-orca-cleanup orca
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 60
    run_pw status "$SLUG"
    want_out "  next the removal of its worktree is under way" "[orca status]"
    run_pw resume "$SLUG"
    want_first "refused: the removal of $WT is under way" "[orca]"
    want_true "[orca] nothing closed" "! orca_log_has 'terminal close'"
    export ORCA_RM_FAIL=1
    run_cleanup
    unset ORCA_RM_FAIL
    run_pw resume "$SLUG"
    want_first launched "[orca, removal failed]"
    fi

    recorded_plan resume-after-failed-cleanup claude
    export SLEEP_HOOK="echo late >'$WT/late.txt'"
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 7
    wait_cleanup
    unset SLEEP_HOOK
    # The report is written a moment before the record is changed.
    local i
    for i in $(seq 1 50); do [ -n "$(record removing)" ] || break; /bin/sleep 0.1; done
    run_pw resume "$SLUG"
    want_first launched "[claude, removal failed]"

    recorded_plan resume-after-cut-short claude
    git -C "$M" config --local "plan-worktree.$SLUG.removing" "$(($(date +%s) - 1))"
    run_pw resume "$SLUG"
    want_first launched "[cut short]"

    # The computer slept longer than the delay, and the plan was resumed before
    # the removal woke up.
    local by
    for by in claude $([ "$WINDOWS" = yes ] || echo orca); do
        recorded_plan "resume-late-removal-$by" "$by"
        export SLEEP_HOOK="[ -e '$D/once' ] || { : >'$D/once'; git -C '$M' config --local plan-worktree.$SLUG.removing 1; cd '$M'; bash '$PW' resume '$SLUG' >'$D/resume'; }"
        run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 7
        if [ "$by" = orca ]; then run_cleanup; else wait_cleanup; fi
        unset SLEEP_HOOK
        OUT=$(cat "$D/resume")
        want_first launched "[late $by]"
        want_true "[late $by] worktree kept" "[ -d '$WT/plans' ]"
        want_eq "[late $by] record kept" "$WT" "$(record path)"
    done

    [ "$WINDOWS" = no ] || { with_orca "an Orca removal that is late, and one that is not scheduled"; return 0; }
    recorded_plan remove-not-scheduled orca
    export ORCA_TERMINAL_FAIL=1
    run_pw remove "$WT" --delay 60
    want_eq "[not scheduled] record" "" "$(record removing)"
}

# resume starts nothing in a worktree that lacks the plan, where `/plan <slug>`
# would write a new one. An archived plan counts: its ship may have been cut off.
case_resume_without_plan() {
    recorded_plan resume-no-plan claude
    git -C "$WT" reset -q --hard main~1
    run_pw resume "$SLUG"
    want_rc 13
    want_first "refused: $WT holds no plan $SLUG"
    want_eq "sessions started" "" "$(cat "$CLAUDE_DIR/log")"
    git -C "$WT" reset -q --hard main
    mkdir -p "$WT/plans/shipped"
    git -C "$WT" mv "plans/$SLUG.md" plans/shipped/
    git -C "$WT" commit -qm ship
    run_pw resume "$SLUG"
    want_first launched "[shipped]"
    recorded_plan resume-abandoned claude
    mkdir -p "$WT/plans/archive"
    git -C "$WT" mv "plans/$SLUG.md" plans/archive/
    git -C "$WT" commit -qm abandon
    run_pw resume "$SLUG"
    want_first launched "[abandoned]"
}

# Git reports a failing post-checkout hook as a failed `worktree add`, although
# the worktree exists by then. Nothing may be left that no record names.
case_claude_checkout_hook_failed() {
    claude_case checkout-hook
    printf '#!/bin/sh\necho the hook said no\nexit 2\n' >"$M/.git/hooks/post-checkout"
    chmod +x "$M/.git/hooks/post-checkout"
    local before
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc 1
    want_first failed
    want_out "the hook said no"
    want_true "worktree gone" "[ ! -e '$WT' ]"
    want_eq "repository state" "$before" "$(state)"
    want_eq "sessions started" "" "$(cat "$CLAUDE_DIR/log")"
}

# The printed line leaves nothing without a record either: it is not given when its
# folder is taken, and it writes the record before it makes the worktree.
case_printed_create_failed() {
    claude_case printed-taken
    launcher print
    mkdir -p "$WT"
    : >"$WT/file"
    run_pw create "$SLUG" "$PLAN"
    want_rc 13 "[taken]"
    want_first "refused: $WT already exists" "[taken]"
    claude_case printed-hook
    launcher print
    printf '#!/bin/sh\nexit 2\n' >"$M/.git/hooks/post-checkout"
    chmod +x "$M/.git/hooks/post-checkout"
    run_pw create "$SLUG" "$PLAN"
    RUN_WITH="$FAKEBIN:$BASEPATH" run_printed "worktree add"
    run_pw status "$SLUG"
    want_first stopped "[hook]"
    # Git still lists a worktree whose folder is gone.
    claude_case printed-listed
    launcher print
    git -C "$M" worktree add -q -b old "$WT" main
    rm -r "$TMP/printed-listed/main-worktrees/$SLUG"
    run_pw create "$SLUG" "$PLAN"
    want_rc 13 "[listed]"
    want_first "refused: Git still lists a worktree at $WT" "[listed]"
    want_out "worktree prune" "[listed]"
}

# The user pastes the printed create line after another create has launched the
# plan. The record of the running plan stays as it is.
case_printed_create_late() {
    claude_case printed-late
    launcher print
    run_pw create "$SLUG" "$PLAN"
    local line before
    line=$(printed_line "worktree add")
    launcher claude
    run_pw create "$SLUG" "$PLAN"
    want_first launched
    before=$(state)
    OUT=$(cd "$M" && PATH="$FAKEBIN:$BASEPATH" type_line "$line" 2>&1)
    want_out "branch plan/$SLUG already exists" "pasted line"
    want_eq "repository state" "$before" "$(state)"
    want_true "no session by hand" "! claude_log_has 'run cwd='"
}

# With files left by the hook, Git refuses to remove the worktree. It is then
# recorded, so that status, resume and remove know it.
case_claude_checkout_hook_left_files() {
    claude_case checkout-hook-files
    printf '#!/bin/sh\necho x >left.txt\nexit 2\n' >"$M/.git/hooks/post-checkout"
    chmod +x "$M/.git/hooks/post-checkout"
    run_pw create "$SLUG" "$PLAN"
    want_rc 1
    want_first failed
    want_out "removing the new worktree $WT or its branch plan/$SLUG failed"
    want_true "file kept" "[ -e '$WT/left.txt' ]"
    want_eq "recorded path" "$WT" "$(record path)"
    want_eq "sessions started" "" "$(cat "$CLAUDE_DIR/log")"
}

# The path create would use is a clean worktree the user made. It is not create's
# to remove, although Git lists it and would remove it without a word.
case_claude_path_is_own_worktree() {
    claude_case path-own-worktree
    git -C "$M" worktree add -q --no-track -b mine "$WT" main
    local before
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc 1
    want_first failed
    want_true "worktree kept" "[ -d '$WT/plans' ]"
    want_eq "repository state" "$before" "$(state)"
}

# An untrusted launch after a setup command that left files: Git refuses to
# remove the worktree, so it, its branch and its record stay, and the result
# says so instead of claiming a removal.
case_claude_untrusted_kept() {
    claude_case untrusted-kept
    git -C "$M" config --local plan-worktree.setup 'echo x >left.txt'
    export CLAUDE_BG=untrusted
    run_pw create "$SLUG" "$PLAN"
    want_rc 1
    want_first failed
    want_out "run \`claude\` once in $M"
    want_out "removing the new worktree $WT or its branch plan/$SLUG failed"
    want_eq "recorded path" "$WT" "$(record path)"
    want_true "file kept" "[ -e '$WT/left.txt' ]"
}

# Git cannot make the worktree because something is already in its place. Nothing
# of the attempt stays: a leftover branch would block the next create.
case_claude_path_taken() {
    claude_case path-taken
    mkdir -p "$WT"
    echo mine >"$WT/file"
    local before
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc 1
    want_first failed
    want_out "already exists"
    want_eq "sessions started" "" "$(cat "$CLAUDE_DIR/log")"
    want_eq "repository state" "$before" "$(state)"
    want_eq "the file" mine "$(cat "$WT/file")"
}

# The default worktrees folder may be a link, to a bigger disk for example. Git
# lists the worktree by its real path, so the record must hold that one, or find
# and every later step would miss the running session.
case_claude_linked_folder() {
    claude_case linked-folder
    mkdir "$D/disk"
    link "$D/disk" "$D/main-worktrees"
    run_pw create "$SLUG" "$PLAN"
    want_first launched
    want_eq "recorded path" "$D/disk/$SLUG" "$(record path)"
    run_pw find "$SLUG"
    want_rc 0 "[find]"
}

# A launcher this script does not know is refused before anything is made,
# instead of falling back to one the user did not choose.
case_launcher_unknown() {
    claude_case launcher-unknown
    launcher tmux
    local before
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc 13
    want_first "refused: plan-worktree.launcher"
    want_out tmux
    want_eq "repository state" "$before" "$(state)"
}

# recorded_plan <name> <launcher>: a claude_case whose plan already has a
# worktree at $WT and a record naming that launcher ("none" writes no launcher,
# as records made before there was a choice).
recorded_plan() {
    claude_case "$1"
    git -C "$M" worktree add -q --no-track -b "plan/$SLUG" "$WT" main
    [ "$2" = none ] || git -C "$M" config --local "plan-worktree.$SLUG.launcher" "$2"
    git -C "$M" config --local "plan-worktree.$SLUG.branch" "plan/$SLUG"
    git -C "$M" config --local "plan-worktree.$SLUG.path" "$WT"
}
# sessions <"kind timeline">...: the fake claude's sessions, all in $WT, oldest
# first, with the ids s0, s1 and so on. "kind@sub/folder timeline" puts one in a
# folder below $WT. The first two are always ones of other folders, the second
# beside $WT with a longer name, which no command may count or touch.
sessions() {
    python3 -I - "$CLAUDE_DIR/rows.json" "$M" "$WT" "$@" <<'PY'
import json, sys
out, main, wt, *specs = sys.argv[1:]
rows = [{"id": "other", "cwd": main, "start": 0, "timeline": "0=waiting/blocked"},
        {"id": "beside", "cwd": wt + "-2", "start": 0, "timeline": "0=waiting/blocked"}]
for i, spec in enumerate(specs):
    kind, timeline = spec.split(" ", 1)
    kind, _, folder = kind.partition("@")
    rows.append({"id": "s%d" % i, "cwd": wt + ("/" + folder if folder else ""), "kind": kind,
                 "start": 0, "timeline": timeline})
json.dump(rows, open(out, "w"))
PY
}

# status_row <word> <count> <"kind timeline">...: what status says for these
# sessions, oldest first, and how many of them are live.
status_row() {
    local word=$1 live=$2
    shift 2
    sessions "$@"
    run_pw status "$SLUG"
    want_rc 0 "[$*]"
    want_first "$word: $SLUG" "[$*]"
    want_out "  sessions $live" "[$*] output"
}
case_status_words() {
    recorded_plan status-words claude
    status_row running 1 "background 0=busy/working"
    status_row stopped 0
    status_row idle 1 "background 0=idle/done"
    status_row waiting 1 "interactive 0=waiting/-"
    status_row waiting 1 "background 0=idle/blocked"
    # Several live sessions: the first rule that any of them meets decides, wherever
    # that one stands in the list.
    status_row waiting 3 "background 0=busy/working" "background 0=waiting/blocked" "interactive 0=idle/-"
    status_row running 3 "interactive 0=idle/-" "background 0=busy/working" "interactive 0=idle/-"
    status_row stopped 0 "background 0=idle/failed"
    status_row waiting 0 "background 0=-/blocked"
    status_row restarting 0 "background 0=-/working"
    status_row stopped 0 "background 0=-/failed"
    status_row stopped 0 "background 0=-/done"
    # Only the newest of the sessions without a process counts, and none of them
    # does beside a live one.
    status_row stopped 0 "background 0=-/blocked" "background 0=-/stopped"
    status_row waiting 0 "background 0=-/stopped" "background 0=-/blocked"
    status_row idle 1 "background 0=-/failed" "background 0=idle/done" "background 0=-/blocked"
    # One opened in a folder of the worktree works on the plan too.
    status_row running 1 "interactive@packages/api 0=busy/-"
}

# status answers for a recorded worktree only, and never takes a list it cannot
# read for "no session".
case_status_no_answer() {
    claude_case status-no-answer
    run_pw status "$SLUG"
    want_rc 24 "[no record]"
    want_first none "[no record]"
    run_pw status
    want_rc 13 "[no slug]"
    run_pw status '../x'
    want_rc 13 "[bad slug]"
    recorded_plan status-unknown claude
    local how
    for how in fail garbage object; do
        export CLAUDE_LIST=$how
        run_pw status "$SLUG"
        want_rc 23 "[$how]"
        want_first unknown "[$how]"
    done
    RUN_PATH="$NOORCA:$BASEPATH"
    run_pw status "$SLUG"
    want_rc 23 "[no claude]"
    want_first unknown "[no claude]"
    want_out "claude is not on PATH" "[no claude]"
    want_out "  next look for its session" "[no claude]"
}

# run_printed_next: run the command that brings a deleted folder back.
run_printed_next() {
    OUT=$(cd "$M" && PATH="$BASEPATH" type_line "$(printf '%s\n' "$OUT" | sed -n 's/^  next .*if it was deleted, \(.*\) restores .*/\1/p')" 2>&1)
}

# A folder deleted or moved by hand is still listed by Git. No session can start
# there, and resume must not say that one may have.
case_worktree_folder_gone() {
    recorded_plan folder-gone claude
    # HEAD is detached, so Git names no branch to restore from.
    git -C "$WT" checkout -q --detach
    git -C "$M" config --local plan-worktree.setup true
    mkdir -p "$M/.git/plan-worktree"
    echo "failed: earlier" >"$M/.git/plan-worktree/$SLUG-cleanup.log"
    rm -r "$TMP/folder-gone/main-worktrees/$SLUG"
    run_pw remove "$WT"
    want_first "refused: no such directory: $WT" "[remove]"
    local how
    for how in resume status; do
        run_pw $how "$SLUG"
        want_rc 1 "[$how]"
        want_first "failed: the folder $WT of $SLUG is gone" "[$how]"
        want_out "to drop the plan" "[$how]"
    done
    want_out "  cleanup failed: earlier" "[status]"
    want_eq "calls" "" "$(cat "$CLAUDE_DIR/log")"
    run_printed_next
    run_pw status "$SLUG"
    want_first stopped "[restored]"
    # What the setup had made is gone too.
    want_out "  next plan-worktree.setup did not finish" "[restored]"
}

# next_row <launcher> <text> [<"kind timeline">]: what status says to do for a
# plan with that recorded launcher and session. The launcher setting does not
# matter; each plan is handled by the one that started it.
next_row() {
    git -C "$M" config --local --unset "plan-worktree.$SLUG.launcher"
    [ "$1" = none ] || git -C "$M" config --local "plan-worktree.$SLUG.launcher" "$1"
    sessions "${@:3}"
    run_pw status "$SLUG"
    case "$(printf '%s\n' "$OUT" | grep '^  next ')" in
        *"$2"*) ok ;;
        *) bad "[$*] next should say '$2'; got: $OUT" ;;
    esac
}
case_status_next() {
    recorded_plan status-next claude
    next_row claude "claude attach s0" "background 0=waiting/blocked"
    # The command can be pasted into any terminal in the repository.
    next_row claude "bash '$PW' resume '$SLUG'"
    next_row print "cd '$WT' && claude '$PROMPT $SLUG'"
    next_row orca "open the workspace of this plan in Orca first"
    next_row none "open the workspace of this plan in Orca first"
    next_row orca "terminal in Orca" "interactive 0=waiting/-"
    next_row claude "the terminal it was opened in" "interactive 0=waiting/-"
    next_row orca "a question asked in plain text" "interactive 0=idle/-"
    next_row claude "restarts it within about 30 seconds" "background 0=-/working"
}

# A crash between the record and the launch leaves a worktree without a session:
# status says stopped, create refuses, and resume starts the session, with the
# same settings create would use.
case_resume_after_crash() {
    claude_case resume-after-crash
    git -C "$M" config --local plan-worktree.model haiku
    # The setup command is the last step before the launch; it ends the script there.
    # At resume the command runs again, and this time it finishes.
    git -C "$M" config --local plan-worktree.setup "echo run >>'$D/runs'; [ -e '$D/again' ] || { : >'$D/again'; kill -9 \$(cat /proc/\$PPID/ppid 2>/dev/null || ps -o ppid= -p \$PPID); }"
    run_pw create "$SLUG" "$PLAN" 2>/dev/null
    want_rc 137 "[crash]"
    want_eq "sessions started before the crash" "" "$(cat "$CLAUDE_DIR/log")"
    run_pw status "$SLUG"
    want_first stopped "[status]"
    run_pw create "$SLUG" "$PLAN"
    want_rc 20 "[create again]"
    run_pw resume "$SLUG"
    want_rc 0 "[resume]"
    want_first "launched: $SLUG on plan/$SLUG at $WT" "[resume]"
    want_eq "the session" "bg cwd=$WT args=--name $SLUG --model haiku /plan $SLUG" "$(cat "$CLAUDE_DIR/log")"
    want_eq "setup runs" 2 "$(grep -c run "$D/runs")"
}

# resume_refused_row <word> <text> <"kind timeline">: resume starts nothing while
# the plan's session may still be there, because a plan has one writer. It says
# what to do instead.
resume_refused_row() {
    sessions "$3"
    run_pw resume "$SLUG"
    want_rc 13 "[$3]"
    want_first "refused: $SLUG is $1" "[$3]"
    want_out "$2" "[$3] output"
    want_eq "[$3] calls" "" "$(cat "$CLAUDE_DIR/log")"
}
case_resume_refused() {
    recorded_plan resume-refused claude
    resume_refused_row waiting "claude attach s0" "background 0=waiting/blocked"
    resume_refused_row waiting "claude attach s0" "background 0=-/blocked"
    resume_refused_row running "claude attach s0" "background 0=busy/working"
    resume_refused_row idle "terminal it was opened in" "interactive 0=idle/-"
    run_pw resume
    want_rc 13 "[no slug]"
    run_pw resume other
    want_rc 24 "[no record]"
    export CLAUDE_LIST=garbage
    run_pw resume "$SLUG"
    want_rc 23 "[unreadable]"
    want_first unknown "[unreadable]"
    want_eq "calls" "" "$(cat "$CLAUDE_DIR/log")"
}

# A plan that reads restarting may come back by itself, so resume waits for that,
# up to 2 minutes. When it does, nothing is started.
case_resume_restarting() {
    recorded_plan resume-restarting claude
    sessions "background 0=-/working 25=busy/working"
    run_pw resume "$SLUG"
    want_rc 13 "[restarted]"
    want_first "refused: $SLUG is running" "[restarted]"
    want_eq "[restarted] waited" 30 "$(cat "$CLAUDE_DIR/clock")"
    want_eq "[restarted] calls" "" "$(cat "$CLAUDE_DIR/log")"
    # One that does not come back is stopped for good before the new one starts,
    # so that it cannot return beside it.
    sessions "background 0=-/working"
    echo 0 >"$CLAUDE_DIR/clock"
    run_pw resume "$SLUG"
    want_rc 0 "[gone]"
    want_first launched "[gone]"
    want_eq "[gone] calls" "stop s0 folder=yes record=yes
bg cwd=$WT args=--name $SLUG /plan $SLUG" "$(cat "$CLAUDE_DIR/log")"
    want_eq "[gone] waited, launch included" 138 "$(cat "$CLAUDE_DIR/clock")"
}

# resume stops every leftover session that could come back, a failed one that
# still has its process included, and leaves finished ones and other folders'
# sessions alone. When a process does not go within a minute, nothing starts.
case_resume_leftovers() {
    recorded_plan resume-leftovers claude
    sessions "background 0=-/done" "background 0=idle/failed" "background 0=-/failed"
    export CLAUDE_STOP=slow
    run_pw resume "$SLUG"
    want_first launched "[slow]"
    want_eq "[slow] calls" "stop s2 folder=yes record=yes
stop s1 folder=yes record=yes
bg cwd=$WT args=--name $SLUG /plan $SLUG" "$(cat "$CLAUDE_DIR/log")"
    want_eq "[slow] waited, launch included" 24 "$(cat "$CLAUDE_DIR/clock")"
    recorded_plan resume-stuck claude
    sessions "background 0=idle/failed"
    export CLAUDE_STOP=stuck
    run_pw resume "$SLUG"
    want_rc 1 "[stuck]"
    want_first "failed: a session in $WT did not end" "[stuck]"
    want_eq "[stuck] calls" "stop s0 folder=yes record=yes" "$(cat "$CLAUDE_DIR/log")"
    want_eq "[stuck] waited" 60 "$(cat "$CLAUDE_DIR/clock")"
    # A list that cannot be read does not show that the process went.
    recorded_plan resume-blind claude
    sessions "background 0=idle/failed"
    export CLAUDE_STOP=slow CLAUDE_LIST=garbage CLAUDE_LIST_AT=3
    run_pw resume "$SLUG"
    want_rc 1 "[blind]"
    want_eq "[blind] calls" "stop s0 folder=yes record=yes" "$(cat "$CLAUDE_DIR/log")"
}

# When the list cannot be read just before the launch, the new session could not
# be told from an old one, so none is started. resume can do it later.
case_claude_list_lost_before_launch() {
    claude_case list-lost
    git -C "$M" config --local plan-worktree.setup 'sleep 1'
    export CLAUDE_LIST=garbage CLAUDE_LIST_AT=1
    run_pw create "$SLUG" "$PLAN"
    want_rc 1
    want_first "failed: the list of Claude Code sessions could not be read"
    want_out "resume '$SLUG'"
    want_eq "sessions started" "" "$(cat "$CLAUDE_DIR/log")"
    want_eq "recorded path" "$WT" "$(record path)"
}

# An untrusted repository at resume: the worktree is the plan's work, so unlike
# create, resume removes nothing.
case_resume_untrusted() {
    recorded_plan resume-untrusted claude
    export CLAUDE_BG=untrusted
    local before
    before=$(state)
    run_pw resume "$SLUG"
    want_rc 1
    want_first failed
    want_out "run \`claude\` once in $M"
    want_eq "repository state" "$before" "$(state)"
}

# A session the user started by hand is resumed by hand: resume prints the
# command, with the settings of today.
case_resume_printed() {
    recorded_plan resume-printed print
    git -C "$M" config --local plan-worktree.model haiku
    run_pw resume "$SLUG"
    want_rc 30
    want_first printed
    want_out "  cd '$WT' && claude --model 'haiku' '$PROMPT $SLUG'"
    want_eq "calls" "" "$(cat "$CLAUDE_DIR/log")"
    [ "$WINDOWS" = no ] || { with_orca "resume with an unusable Orca"; return 0; }
    # So is one whose launcher cannot be used now, and the reason is given.
    recorded_plan resume-orca-unusable orca
    export ORCA_STATE=starting
    run_pw resume "$SLUG"
    want_rc 30 "[orca]"
    want_first "printed: Orca is not usable here (it is not running)" "[orca]"
    # Started by hand, the session is no longer Orca's to end.
    want_out "  git -C '$M' config --local 'plan-worktree.$SLUG.launcher' 'print' && cd '$WT' && claude '$PROMPT $SLUG'" "[orca]"
    want_true "[orca] nothing closed" "! orca_log_has 'terminal close'"
}

# orca_changes: the fake orca calls that change something, in order.
orca_changes() { grep -vE '^(status|repo show|worktree show) ' "$ORCA_LOG"; }

# Orca brings the sessions of a workspace back when it is opened again. So resume
# of an Orca plan first closes the workspace's terminals, which drops what Orca
# would bring back, and then launches there. Closing an empty workspace succeeds.
orca_resume_row() {
    recorded_plan "orca-resume-$1" "$2"
    export ORCA_CLOSE=$1
    run_pw resume "$SLUG"
    want_rc 0 "[$1]"
    want_first "launched: $SLUG on plan/$SLUG at $WT" "[$1]"
    want_out "closed every terminal of this workspace" "[$1] output"
    want_eq "[$1] orca calls" "terminal close --worktree path:$WT --all --json
agent launch --agent claude --surface terminal --worktree path:$WT --prompt /plan $SLUG --json" "$(orca_changes)"
    want_eq "[$1] claude calls" "" "$(cat "$CLAUDE_DIR/log")"
}
case_resume_orca() {
    orca_resume_row full orca
    orca_resume_row empty none
}

# orca_resume_refused_row <label> <rc> <text>: nothing is launched, and nothing is
# closed either unless the close itself is what failed. Closing ends every
# terminal of the workspace, so it must not happen beside a live session or end
# the terminal this command runs in.
orca_resume_refused_row() {
    local label=$1 closes=0
    recorded_plan "orca-refused-$label" orca
    case $label in
        close_fails) export ORCA_CLOSE=fail; closes=1 ;;
        live_session) sessions "interactive 0=idle/-" ;;
        caller_workspace) export ORCA_WORKSPACE_ID="repo1::$WT" ;;
        caller_folder) RUN_IN="$WT/plans" ;;
        effort_alone) git -C "$M" config --local plan-worktree.effort high ;;
    esac
    run_pw resume "$SLUG"
    RUN_IN=
    want_rc "$2" "[$label]"
    want_out "$3" "[$label] output"
    want_eq "[$label] closes" "$closes" "$(grep -c '^terminal close' "$ORCA_LOG")"
    want_true "[$label] nothing launched" "! orca_called 'agent launch'"
}
case_resume_orca_refused() {
    orca_resume_refused_row close_fails 1 "terminal_stop_live"
    orca_resume_refused_row live_session 13 "refused: $SLUG is idle"
    orca_resume_refused_row caller_workspace 13 "run it from the main checkout, $TMP/orca-refused-caller_workspace/main"
    orca_resume_refused_row caller_folder 13 "run it from the main checkout, $TMP/orca-refused-caller_folder/main"
    orca_resume_refused_row effort_alone 13 "plan-worktree.model"
}

# remove for a plan Claude Code started. It returns at once, and the cleanup it
# leaves behind is not part of the calling session: it stops that session, waits
# for its process to go, checks the worktree again, removes it, deletes the
# merged branch, clears the record and only then drops the session entries. The
# fake claude's log shows that order. A usable Orca is not called.
#
# wait_cleanup: wait, for real, until the cleanup of $SLUG has ended, which it
# says in the last line of its log, or by deleting the log when all went well.
CLEANUP_LOG=
wait_cleanup() {
    # Up to two minutes: the case of a session that never ends reads the session
    # list twenty times, which took more than 20 seconds on GitHub's Mac.
    local i
    CLEANUP_LOG="$M/.git/plan-worktree/$SLUG-cleanup.log"
    for i in $(seq 1 1200); do
        [ -e "$CLEANUP_LOG" ] || return 0
        tail -n 1 "$CLEANUP_LOG" | grep -q '^failed: ' && return 0
        /bin/sleep 0.1
    done
    bad "the cleanup did not end; log: $(cat "$CLEANUP_LOG")"
}
case_claude_remove() {
    recorded_plan claude-remove claude
    git -C "$M" switch -q -c elsewhere main~1
    sessions "background 0=-/failed" "background 0=busy/working"
    export CLAUDE_STOP=slow SLEEP_HOOK='[ -e /proc/$PPID/winpid ] || ps -o pgid= -p $PPID >"$CLAUDE_DIR/group"'
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 7
    want_rc 0
    want_first "scheduled: removal of $WT in 7s"
    want_out "  path $WT"
    want_out "  branch plan/$SLUG"
    wait_cleanup
    want_true "log of a clean run gone" "[ ! -e '$CLEANUP_LOG' ]"
    want_eq "calls" "stop s1 folder=yes record=yes
stop s0 folder=yes record=yes
rm s1 folder=no record=no
rm s0 folder=no record=no" "$(cat "$CLAUDE_DIR/log")"
    # `claude stop` ends the process group of the session that asked for this.
    # ps cannot say that on Windows; the removal there is checked with a real session.
    if [ "$WINDOWS" = yes ]; then
        echo "left out on Windows: that the cleanup has a process group of its own; case_windows_cleanup_outlives has its place"
    else
        want_true "a process group of its own" \
        "[ -s '$CLAUDE_DIR/group' ] && [ \"\$(cat '$CLAUDE_DIR/group')\" != \"\$(ps -o pgid= -p $$)\" ]"
    fi
    want_eq "first wait" 7 "$(head -n 1 "$CLAUDE_DIR/sleeps")"
    want_true "worktree gone" "! git -C '$M' worktree list --porcelain | grep -qF '$WT'"
    want_eq "branch deleted" "" "$(git -C "$M" branch --list "plan/$SLUG")"
    want_eq "record cleared" "" "$(git -C "$M" config --local --get-regexp '^plan-worktree\.' || true)"
    want_eq "orca calls" "" "$(cat "$ORCA_LOG")"
}

# cleanup_kept_row <label> <text>: a cleanup that cannot finish keeps the worktree,
# its branch, the record and the session entries, and says why in its log, which
# `status` repeats, because nobody sees the cleanup itself.
cleanup_kept_row() {
    local stopped="stop s0"
    recorded_plan "cleanup-kept-$1" claude
    sessions "background 0=busy/working"
    case $1 in
        # Written after remove had checked, while the cleanup waited.
        dirty) export SLEEP_HOOK="echo late >'$WT/late.txt'" ;;
        unmerged) export SLEEP_HOOK="echo p1 done >'$WT/plans/$SLUG-p1.md'; git -C '$WT' commit -qam late" ;;
        locked) export SLEEP_HOOK="git -C '$M' worktree lock '$WT'" ;;
        # The user opened a session of their own in the worktree meanwhile. It has no
        # id to stop, and the folder must not go from under it.
        opened)
            export -f sessions
            export M WT SLEEP_HOOK="sessions 'background 0=busy/working' 'interactive 0=idle/-'"
            ;;
        stuck) export CLAUDE_STOP=stuck ;;
        # It cannot tell what to stop, so it stops nothing.
        blind) export CLAUDE_LIST=garbage CLAUDE_LIST_AT=7; stopped= ;;
        starting) export SLEEP_HOOK="git -C '$M' config --local plan-worktree.$SLUG.starting $LIVE_PID"; stopped= ;;
        folder_gone) export SLEEP_HOOK="mv '$WT' '$WT-moved'"; stopped= ;;
    esac
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 7
    want_first scheduled "[$1]"
    wait_cleanup
    unset CLAUDE_LIST CLAUDE_LIST_AT
    [ "$1" != folder_gone ] || mv "$WT-moved" "$WT"
    want_true "[$1] worktree kept" "[ -d '$WT/plans' ]"
    want_true "[$1] branch kept" "git -C '$M' show-ref --verify --quiet refs/heads/plan/$SLUG"
    want_eq "[$1] record kept" "$WT" "$(record path)"
    want_eq "[$1] calls" "$stopped" "$(sed 's/ folder.*//' "$CLAUDE_DIR/log")"
    run_pw status "$SLUG"
    want_out "  cleanup failed: $2" "[$1] status"
    want_out "$CLEANUP_LOG" "[$1] status"
}
case_claude_cleanup_kept() {
    cleanup_kept_row dirty "$TMP/cleanup-kept-dirty/main-worktrees/$SLUG has uncommitted or untracked files"
    cleanup_kept_row stuck "a session in $TMP/cleanup-kept-stuck/main-worktrees/$SLUG did not end within a minute"
    cleanup_kept_row blind "a session in $TMP/cleanup-kept-blind/main-worktrees/$SLUG did not end within a minute, or the list"
    cleanup_kept_row unmerged "branch plan/$SLUG has commits that main lacks"
    cleanup_kept_row locked "Git could not remove $TMP/cleanup-kept-locked/main-worktrees/$SLUG"
    cleanup_kept_row starting "the session of $SLUG is being started by process $LIVE_PID"
    cleanup_kept_row folder_gone "the folder $TMP/cleanup-kept-folder_gone/main-worktrees/$SLUG is gone"
    cleanup_kept_row opened "a session in $TMP/cleanup-kept-opened/main-worktrees/$SLUG did not end within a minute"
}

# A cleanup that removed the worktree but could not finish the rest (here the
# record, because Git's config is locked) does the steps it can and still
# reports, although there is no worktree left for status to answer about.
case_claude_cleanup_partial() {
    recorded_plan cleanup-partial claude
    sessions "background 0=idle/done"
    export SLEEP_HOOK=": >'$M/.git/config.lock'"
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 7
    wait_cleanup
    rm -f "$M/.git/config.lock"
    want_true "worktree gone" "[ ! -e '$WT' ]"
    want_true "entry gone" "claude_log_has 'rm s0'"
    run_pw status "$SLUG"
    want_rc 24
    want_first none
    want_out "  cleanup failed: $WT was removed, but not the record of $SLUG"
    # Its report ends with the next execution of the slug.
    run_pw create "$SLUG" "$PLAN"
    want_first launched "[create]"
    run_pw status "$SLUG"
    want_not_out "  cleanup " "[status after create]"
}

# Git forgets a worktree although some of its files could not be deleted. The
# cleanup then goes on with the branch and the record, and names the files.
case_claude_cleanup_folder_left() {
    # Root may delete everything, so nothing would be left.
    [ "$(id -u)" != 0 ] || return 0
    recorded_plan cleanup-folder-left claude
    echo cache >>"$M/.git/info/exclude"
    mkdir "$WT/cache"
    : >"$WT/cache/file"
    keep_folder "$WT/cache"
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 7
    wait_cleanup
    free_folder "$WT/cache"
    want_eq "branch deleted" "" "$(git -C "$M" branch --list "plan/$SLUG")"
    want_eq "record cleared" "" "$(record path)"
    run_pw status "$SLUG"
    want_out "  cleanup failed: $WT was removed, but not some files in its folder"
}
# A cleanup cut short, as by a restart of the machine, leaves no failure behind.
# status still says that one was scheduled and has not finished.
case_claude_cleanup_interrupted() {
    recorded_plan interrupted claude
    # The script's copy that a killed cleanup leaves on Windows goes with the fixture.
    export TMPDIR="$D"
    export SLEEP_HOOK='kill -9 $PPID'
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 7
    want_first scheduled
    local i
    for i in $(seq 1 100); do
        [ -s "$CLAUDE_DIR/sleeps" ] && break
        /bin/sleep 0.1
    done
    run_pw status "$SLUG"
    want_first stopped
    want_out "  cleanup scheduled "
    want_out "and has not finished"
}

# A cleanup that cannot be started is not reported as scheduled.
case_claude_cleanup_not_started() {
    recorded_plan not-started claude
    echo x >"$M/.git/plan-worktree"
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
    want_rc 1
    want_out "failed: the cleanup of $WT could not be started; nothing was scheduled"
    want_eq "record kept" "$WT" "$(record path)"
}

# remove_printed_row <label> <reason>: remove runs nothing, says why, and prints
# the plain Git commands.
remove_printed_row() {
    local before
    recorded_plan "rm-printed-$1" claude
    case $1 in
        planning)
            # A planning worktree has no record. The session asking for its removal
            # is open in the user's terminal, which only the user closes.
            clear_plan_record
            ;;
        print) git -C "$M" config --local "plan-worktree.$SLUG.launcher" print ;;
        open_below) sessions "interactive@packages/api 0=idle/-" ;;
        no_claude) RUN_PATH="$NOORCA:$BASEPATH" ;;
        list_unreadable) export CLAUDE_LIST=garbage ;;
    esac
    before=$(state)
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
    RUN_PATH=
    want_rc 30 "[$1]"
    want_first "printed: $2" "[$1]"
    want_out "{ git -C '$M' worktree remove '$WT' || " "[$1] output"
    want_eq "[$1] calls" "" "$(cat "$CLAUDE_DIR/log" "$ORCA_LOG")"
    want_eq "[$1] repository state" "$before" "$(state)"
}
clear_plan_record() { git -C "$M" config --local --remove-section "plan-worktree.$SLUG"; }
case_remove_printed() {
    remove_printed_row planning "$TMP/rm-printed-planning/main-worktrees/$SLUG is kept"
    remove_printed_row print "$TMP/rm-printed-print/main-worktrees/$SLUG is kept"
    remove_printed_row open_below "a session is open in a terminal in $TMP/rm-printed-open_below/main-worktrees/$SLUG"
    remove_printed_row no_claude "claude is not on PATH"
    remove_printed_row list_unreadable "claude agents --json did not give a session list that can be read, so a session of $SLUG could not be ended; once none is open there, run these"
}

# What neither a cleanup nor printed commands could finish is refused.
case_remove_refused_claude() {
    local before
    recorded_plan rm-two-sessions claude
    # The commands would leave the background session running without its folder.
    sessions "background 0=busy/working" "interactive 0=idle/-"
    before=$(state)
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
    want_rc 13 "[two sessions]"
    want_first "refused: a session is open in a terminal in $WT" "[two sessions]"
    want_eq "[two sessions] repository state" "$before" "$(state)"
    # Git removes no worktree with an initialized submodule, whose repository is
    # kept here.
    recorded_plan rm-submodule claude
    mkdir -p "$M/.git/worktrees/$SLUG/modules/lib"
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
    want_rc 30 "[submodule]"
    want_first "printed: $WT has an initialized submodule" "[submodule]"
    # Forced, Git would delete what was written since.
    echo late >"$WT/late.txt"
    before=$(state)
    run_printed "worktree remove"
    want_true "[submodule] late file kept" "[ -e '$WT/late.txt' ]"
    want_eq "[submodule] repository state" "$before" "$(state)"
    rm "$WT/late.txt"
    run_printed "worktree remove"
    want_eq "[submodule] what is left" "refs/heads/main" "$(git -C "$M" for-each-ref --format='%(refname)'; record path)"
    # One without a process can still come back.
    local row
    for row in -/working -/blocked -/failed; do
        recorded_plan "rm-returning-${row#-/}" claude
        sessions "background 0=$row" "interactive 0=idle/-"
        run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
        want_rc 13 "[$row]"
    done
}

# Orca removes what Orca started, although the launcher is claude by now, and,
# with the launcher set to orca, a planning worktree. The fake claude is usable
# and is not called. (case_claude_remove has the opposite: a usable Orca.)
case_remove_by_orca() {
    local how
    for how in orca none planning; do
        recorded_plan "rm-by-orca-$how" "$how"
        if [ "$how" = planning ]; then
            clear_plan_record
            launcher orca
        fi
        run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
        want_rc 0 "[$how]"
        want_first scheduled "[$how]"
        want_true "[$how] in an Orca terminal" "orca_called 'terminal create'"
        want_eq "[$how] claude calls" "" "$(cat "$CLAUDE_DIR/log")"
    done
}

# On Windows create, resume and remove refuse Orca, by the setting or the record,
# say which launchers work, and change nothing.
case_windows_orca() {
    [ "$WINDOWS" = yes ] || return 0
    local how before
    recorded_plan windows-orca orca
    for how in resume remove; do
        before=$(state)
        case $how in
            resume) run_pw resume "$SLUG" ;;
            remove) run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0 ;;
        esac
        want_rc 13 "[$how]"
        want_out "where claude and print work" "[$how]"
        want_eq "[$how] repository state" "$before" "$(state)"
    done
    fixture windows-orca-setting
    launcher orca
    before=$(state)
    run_pw create "$SLUG" "$PLAN"
    want_rc 13 "[create]"
    want_first "refused: Orca is not supported on Windows; set plan-worktree.launcher to claude or print" "[create]"
    want_eq "[create] repository state" "$before" "$(state)"
    want_eq "orca calls" "" "$(cat "$ORCA_LOG")"
    want_eq "claude calls" "" "$(cat "$CLAUDE_DIR/log")"
}

# windows_root_row <label> <root> <folder>: with that plan-worktree.root the printed
# line makes the worktree in <folder> below this fixture and find knows it by Git's
# spelling, however the root was written.
windows_root_row() {
    fixture "windows root $1"
    launcher print
    local root=$2 wt="$D/$3/main/$SLUG"
    git -C "$M" config --local plan-worktree.root "$root"
    run_pw create "$SLUG" "$PLAN"
    want_rc 30 "[$1]"
    want_out "run this in Git Bash instead" "[$1]"
    RUN_WITH="$FAKEBIN:$BASEPATH" run_printed "worktree add"
    want_eq "[$1] started" "run cwd=$wt args=/plan $SLUG" "$(cat "$CLAUDE_DIR/log")"
    run_pw find "$SLUG"
    want_first "found: $SLUG at $wt on plan/$SLUG" "[$1]"
    want_eq "[$1] Git's spelling" "worktree $wt" "$(git -C "$M" worktree list --porcelain | grep "^worktree .*/$SLUG\$")"
}
case_windows_root() {
    [ "$WINDOWS" = yes ] || return 0
    local d="$TMP/windows root"
    windows_root_row mixed "$d mixed/trees" trees
    windows_root_row back "$(cygpath -w "$d back")\\trees\\" trees
    windows_root_row unix "$(cygpath -u "$d unix")/trees" trees
    # Typed in another case than the folder has.
    mkdir -p "$d case/Trees"
    windows_root_row case "$d case/tREES" Trees
}

# remove knows a worktree however its path is written.
case_windows_remove_spelling() {
    [ "$WINDOWS" = yes ] || return 0
    local given
    recorded_plan windows-spelling print
    link "$D/main-worktrees" "$D/linked"
    for given in "$(cygpath -u "$WT")" "$(cygpath -w "$WT")" "${WT^^}" "$D/linked/$SLUG"; do
        run_pw remove "$given" --delete-branch "plan/$SLUG" --delay 0
        want_first "printed: $WT is kept" "[$given]"
        want_out "remove-section 'plan-worktree.$SLUG'" "[$given]"
    done
    run_pw remove "$(cygpath -w "$M")" --delay 0
    want_first "refused: $M is the main checkout"
}

# A junction in a worktree leads to files elsewhere, such as shared packages. No way
# of removing the worktree deletes those.
case_windows_junction() {
    [ "$WINDOWS" = yes ] || return 0
    local how shared line
    for how in cleanup printed untrusted; do
        if [ "$how" = untrusted ]; then claude_case "junction-$how"; else recorded_plan "junction-$how" claude; fi
        shared="$D/shared packages"
        mkdir -p "$shared/deep"
        echo keep >"$shared/deep/file"
        echo node_modules >>"$M/.git/info/exclude"
        if [ "$how" = untrusted ]; then
            # A create that fails removes the worktree it made.
            export -f link
            export WINDOWS CLAUDE_BG=untrusted
            git -C "$M" config --local plan-worktree.setup "link '$shared' '$WT/node_modules'"
            run_pw create "$SLUG" "$PLAN"
            want_first "failed: Claude Code does not trust" "[$how]"
        else
            mkdir "$WT/node_modules"
            link "$shared" "$WT/node_modules/it's [a] link"
            if [ "$how" = cleanup ]; then
                run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 7
                want_first scheduled "[$how]"
                wait_cleanup
            else
                git -C "$M" config --local "plan-worktree.$SLUG.launcher" print
                run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
                line=$(printed_line "worktree remove")
                # Not while the worktree holds other work.
                echo late >"$WT/late.txt"
                run_printed "worktree remove"
                want_true "[$how] link kept with the worktree" "[ -e \"$WT/node_modules/it's [a] link/deep/file\" ]"
                rm "$WT/late.txt"
                run_printed "worktree remove"
            fi
        fi
        want_true "[$how] worktree gone" "[ ! -e '$WT' ]"
        want_eq "[$how] the shared file" keep "$(cat "$shared/deep/file" 2>/dev/null)"
    done
    # Git's own check follows this setting and would see nothing. Neither the late file
    # nor what the junction leads to may go.
    recorded_plan junction-hidden print
    echo node_modules >>"$M/.git/info/exclude"
    git -C "$M" config status.showUntrackedFiles no
    mkdir "$D/out"
    echo keep >"$D/out/file"
    link "$D/out" "$WT/node_modules"
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 0
    echo late >"$WT/late.txt"
    run_printed "worktree remove"
    want_true "[hidden] everything kept" "[ -e '$WT/late.txt' ] && [ -e '$D/out/file' ] && [ -e '$WT/node_modules' ]"
    # A worktree that Git keeps, keeps its links.
    rm "$WT/late.txt"
    git -C "$M" worktree lock "$WT"
    run_printed "worktree remove"
    want_true "[locked] link kept" "[ -e '$WT/node_modules/file' ]"
    git -C "$M" worktree unlock "$WT"
    # A junction where Git tracks a symbolic link, hidden from its status.
    git -C "$M" config core.symlinks false
    printf target >"$WT/l"
    git -C "$WT" update-index --add --cacheinfo "120000,$(git -C "$WT" hash-object -w l),l"
    git -C "$WT" commit -qm l
    git -C "$M" merge -q --ff-only "plan/$SLUG"
    git -C "$WT" update-index --assume-unchanged l
    rm "$WT/l"
    link "$D/out" "$WT/l"
    echo l >>"$M/.git/info/exclude"
    want_eq "[tracked link] Git sees no change" "" "$(git -C "$WT" status --porcelain --untracked-files=all)"
    run_printed "worktree remove"
    want_true "[tracked link] everything kept" "[ -e '$D/out/file' ] && [ -e '$WT/node_modules/file' ]"
    want_true "[tracked link] named" "case \"\$PRINTED\" in *'/l is a junction where Git tracks'*) ;; *) false ;; esac"
    # A junction in place of a folder that Git tracks, whose first entry is a link:
    # nothing is removed, and the message names it.
    recorded_plan junction-tracked claude
    git -C "$M" config core.symlinks false
    mkdir "$WT/d" "$D/out"
    printf target >"$WT/d/a"
    echo b >"$WT/d/b"
    git -C "$WT" add d
    git -C "$WT" update-index --cacheinfo "120000,$(git -C "$WT" hash-object -w d/a),d/a"
    git -C "$WT" commit -qm d
    git -C "$M" merge -q --ff-only "plan/$SLUG"
    cp "$WT/d/"* "$D/out/"
    rm -r "${WT:?}/d"
    link "$D/out" "$WT/D"
    want_eq "[tracked] Git sees no change" "" "$(git -C "$WT" status --porcelain)"
    run_pw remove "$WT" --delete-branch "plan/$SLUG" --delay 7
    want_first scheduled "[tracked]"
    wait_cleanup
    want_true "[tracked] files kept" "[ -e '$D/out/a' ] && [ -e '$D/out/b' ]"
    want_true "[tracked] named" "grep -q '/D is a link to a folder' '$CLEANUP_LOG'"
    want_eq "[tracked] record kept" "$WT" "$(record path)"
}

# The removal goes on when everything that asked for it is ended, as `claude stop` does.
case_windows_cleanup_outlives() {
    [ "$WINDOWS" = yes ] || return 0
    recorded_plan windows-outlives claude
    echo "while [ ! -e '$D/ended' ]; do /bin/sleep 0.1; done" >"$D/sleep-hook"
    printf '%s\n' "cd '$M' && PATH='$FAKEBIN:$BASEPATH' SLEEP_ALWAYS='$D/sleep-hook' '$BASH' '$PW' remove '$WT' --delete-branch 'plan/$SLUG' --delay 7 >'$D/said' 2>&1; : >'$D/asked'; /bin/sleep 60" >"$D/session"
    python3 -c 'import subprocess, sys
session = subprocess.Popen([sys.argv[1], sys.argv[2] + "/session"])
open(sys.argv[2] + "/pid", "w").write(str(session.pid))
session.wait()' "$TEST_BASH" "$D" &
    local i
    for i in $(seq 1 200); do [ ! -e "$D/asked" ] || break; /bin/sleep 0.1; done
    MSYS_NO_PATHCONV=1 "$(cygpath -S)/taskkill.exe" /F /T /PID "$(cat "$D/pid")" >/dev/null 2>&1
    wait
    OUT=$(cat "$D/said")
    want_first scheduled
    want_true "worktree there when the session ended" "[ -e '$WT' ]"
    : >"$D/ended"
    wait_cleanup
    want_true "worktree gone" "[ ! -e '$WT' ]"
    want_eq "record cleared" "" "$(record path)"
}

# A user can have turned off Git Bash's path conversion, for Docker for example.
# Their own setup command keeps that; what the script itself starts needs it on.
case_windows_no_conversion() {
    [ "$WINDOWS" = yes ] || return 0
    fixture windows-no-conversion
    launcher claude
    git -C "$M" config --local plan-worktree.setup "echo \"\${MSYS_NO_PATHCONV-unset} \${MSYS2_ARG_CONV_EXCL-unset}\" >'$D/setup'"
    OUT=$(cd "$M" && MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='/a b;*' PATH="$FAKEBIN:$BASEPATH" bash "$PW" create "$SLUG" "$PLAN" 2>&1)
    want_first launched
    want_eq "the setup command's environment" "1 /a b;*" "$(cat "$D/setup")"
}

# The settings are part of the printed command, quoted for a shell.
case_windows_printed_settings() {
    [ "$WINDOWS" = yes ] || return 0
    fixture windows-printed-settings
    launcher print
    git -C "$M" config --local plan-worktree.effort high
    run_pw create "$SLUG" "$PLAN"
    want_out "&& claude --effort 'high' '$PROMPT $SLUG'" "[effort alone]"
    git -C "$M" config --local plan-worktree.model 'opus[1m]'
    run_pw create "$SLUG" "$PLAN"
    want_out "&& claude --model 'opus[1m]' --effort 'high' '$PROMPT $SLUG'" "[both]"
}

# Started by a path with backslashes, the script still names itself as a command
# that can be pasted.
case_windows_own_path() {
    [ "$WINDOWS" = yes ] || return 0
    recorded_plan windows-own-path claude
    OUT=$(cd "$M" && PATH="$FAKEBIN:$BASEPATH" bash "$(cygpath -w "$PW")" status "$SLUG" 2>&1)
    want_out "bash '$PW' resume '$SLUG'"
}

# The session that asked for a removal has the worktree as its folder until it ends.
# The cleanup waits for that instead of leaving half of it. No copy of the script stays.
case_windows_folder_in_use() {
    [ "$WINDOWS" = yes ] || return 0
    recorded_plan windows-in-use claude
    mkdir "$D/temp"
    # The first wait is the delay; the holder goes at the third.
    (cd "$WT/plans" && exec python3 -c 'import os, sys, time
open(sys.argv[1] + "/holds", "w").close()
end = time.monotonic() + 90
while not os.path.exists(sys.argv[1] + "/free") and time.monotonic() < end: time.sleep(0.05)' "$D") &
    local i
    for i in $(seq 1 100); do [ ! -e "$D/holds" ] || break; /bin/sleep 0.1; done
    cat >"$D/sleep-hook" <<EOF
[ "\$(wc -l <'$CLAUDE_DIR/sleeps')" -lt 3 ] || { : >'$D/free'; /bin/sleep 1; }
EOF
    export SLEEP_ALWAYS="$D/sleep-hook"
    OUT=$(cd "$M" && TMPDIR="$D/temp" PATH="$FAKEBIN:$BASEPATH" bash "$PW" remove "$WT" --delete-branch "plan/$SLUG" --delay 7 2>&1)
    want_first scheduled
    wait_cleanup
    unset SLEEP_ALWAYS
    want_true "worktree gone" "[ ! -e '$WT' ]"
    want_eq "record cleared" "" "$(record path)"
    want_true "waited" "[ \"\$(wc -l <'$CLAUDE_DIR/sleeps')\" -ge 3 ]"
    for i in $(seq 1 30); do [ -n "$(ls "$D/temp")" ] || break; /bin/sleep 0.1; done
    want_eq "no copy of the script left" "" "$(ls "$D/temp")"
    wait
}

# ── Runner ──────────────────────────────────────────────────────────────────

# With no names, every case runs, in eight groups at the same time: each group is
# a run of this file with some of the names, in scratch folders of its own.
if [ $# -eq 0 ]; then
    set -- $(declare -F | awk '$3 ~ /^case_/ {sub(/^case_/, "", $3); print $3}')
    groups=8
    pids=()
    for ((g = 0; g < groups; g++)); do
        names=()
        for ((i = g + 1; i <= $#; i += groups)); do names+=("${!i}"); done
        bash "$0" "${names[@]}" >"$TMP/group-$g" 2>&1 &
        pids+=($!)
    done
    for ((g = 0; g < groups; g++)); do
        # A group that failed without a failed assertion counts as one.
        group_ok=yes
        wait "${pids[$g]}" || group_ok=no
        read -r p f <<<"$(sed -n 's/^pass=\([0-9]*\) fail=\([0-9]*\)$/\1 \2/p' "$TMP/group-$g")"
        [ "$group_ok" = yes ] || [ "${f:-0}" -gt 0 ] || f=1
        pass=$((pass + ${p:-0}))
        fail=$((fail + ${f:-0}))
        grep -vE '^(-----|pass=[0-9]+ fail=[0-9]+)$' "$TMP/group-$g"
    done
    COMPLETED=yes
    exit 0
fi
for name in "$@"; do
    CASE=$name
    # A mistyped case name must fail the run, not pass with no assertions.
    if ! declare -F "case_$name" >/dev/null; then
        bad "no such case"
        continue
    fi
    RUN_IN=
    RUN_PATH=
    case "$ORCA_CASES" in
        *" $name "*) with_orca "case_$name" ;;
        *) "case_$name" ;;
    esac
done
COMPLETED=yes
