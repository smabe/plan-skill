#!/bin/bash
# Behaviour tests for skills/commit/scripts/land.sh, which lands a session
# branch from a linked worktree onto the repository's landing branch in its
# main checkout. Every case builds its own scratch repository (a main checkout
# plus linked worktrees) under a private GIT_CONFIG_GLOBAL and an empty system
# config, so no result depends on the operator's machine-wide hooks path,
# review gate or autostash settings, and this repository's own git state is
# never touched.
#
# Run: bash tests/test_land.sh [case ...]   (no names = every case; exit 0 = pass)

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
LAND="$ROOT/skills/commit/scripts/land.sh"

# An empty TMP would put every fixture at an absolute path from / and the
# cleanup would then delete it; refuse instead.
TMP=$(mktemp -d 2>/dev/null || mktemp -d -t land) || TMP=
if [ -z "$TMP" ] || [ ! -d "$TMP" ]; then
    printf 'cannot create a scratch directory\n' >&2
    exit 1
fi
TMP=$(cd "$TMP" && pwd -P)

WINDOWS=no
case "$OSTYPE" in msys* | cygwin*) WINDOWS=yes ;; esac

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL [%s]: %s\n' "${CASE:-?}" "$1"; }

cleanup() {
    # Background lock holders started by the lock cases must not outlive us.
    for p in ${HOLDERS:-}; do kill "$p" 2>/dev/null; done
    rm -rf "$TMP"
    printf -- '-----\npass=%d fail=%d\n' "$pass" "$fail"
    # A runner that stopped before its last case (an abort under set -u, a
    # killed shell) fails even when no assertion did.
    [ "${COMPLETED:-no}" = yes ] && [ "$fail" -eq 0 ]
    exit $?
}
COMPLETED=no
HOLDERS=
trap cleanup EXIT

export GIT_CONFIG_GLOBAL="$TMP/gitconfig"
export GIT_CONFIG_SYSTEM=/dev/null
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
# An editor that fails: a `git rebase --continue` that land.sh forgot to make
# non-interactive fails visibly here instead of hanging on a terminal.
export GIT_EDITOR=false
# Lock waits are about a minute in production; a few seconds is enough to
# observe waiting without slowing the suite.
export LAND_WAIT_SECONDS=2
git config --global user.name 'Land Test'
git config --global user.email 'land@test.invalid'
git config --global init.defaultBranch main
git config --global advice.detachedHead false

CASE=
OUT=
RC=0

# fixture <name> [branch]: a main checkout at $M on <branch> (default main),
# opted in with landing.branch, holding tracked files, settings.json,
# memory/notes.md and a .gitignore; and a linked worktree at $W on branch
# "sess" with no commits of its own yet.
fixture() {
    local br=${2:-main}
    D="$TMP/$1"
    M="$D/main"
    W="$D/wt"
    mkdir -p "$D"
    git init -q -b "$br" "$M"
    (
        cd "$M" || exit 1
        printf 'a\n' >a.txt
        printf 'one\ntwo\nthree\n' >f1.txt
        printf 'one\ntwo\nthree\n' >f2.txt
        printf '{}\n' >settings.json
        mkdir memory && printf 'm\n' >memory/notes.md
        printf '*.log\nbuild\ncache/\n' >.gitignore
        git add -A && git commit -qm init
        git config landing.branch "$br"
        git worktree add -q -b sess "$W"
    ) || bad "fixture $1 could not be built"
    BR=$br
}

# commit_in <dir> <file> <content> [message]
commit_in() {
    mkdir -p "$(dirname "$1/$2")"
    printf '%s\n' "$3" >"$1/$2"
    git -C "$1" add -f -- "$2" && git -C "$1" commit -qm "${4:-change $2}"
}

# run_land [args...]: run land.sh from $W (or $RUN_IN when set).
run_land() {
    OUT=$(cd "${RUN_IN:-$W}" && bash "$LAND" "$@" 2>&1)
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
        *) bad "first line should start with '$1', got: $first" ;;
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
is_ancestor() { git -C "$M" merge-base --is-ancestor "$1" "$2"; }

# snap <dir>: every path under <dir>, its type and its content checksum, so
# two snapshots are equal only when nothing on disk changed, .git included.
snap() {
    (
        cd "$1" || exit 1
        find . -print | LC_ALL=C sort
        find . -type f -exec cksum {} + | LC_ALL=C sort
        find . -type l -exec readlink {} \; | LC_ALL=C sort
    )
}
snap_both() { printf '%s\n--\n%s\n' "$(snap "$M")" "$(snap "$W")"; }
want_unchanged() {
    local after
    after=$(snap_both)
    if [ "$1" = "$after" ]; then ok; else
        bad "main checkout or session worktree changed"
        diff <(printf '%s\n' "$1") <(printf '%s\n' "$after") | head -20
    fi
}

# ── Cases ───────────────────────────────────────────────────────────────────

case_landed() {
    fixture landed
    commit_in "$W" new.txt n
    local tip
    tip=$(git -C "$W" rev-parse HEAD)
    run_land
    want_rc 0
    want_first landed
    want_true "main contains the session tip" "is_ancestor $tip main"
    want_out "$tip"
    want_out "$(git -C "$M" rev-parse main)"
    want_eq "main checkout has the file" n "$(cat "$M/new.txt" 2>/dev/null)"
    want_eq "main checkout is clean" "" "$(git -C "$M" status --porcelain)"

    # --repo names the session worktree from elsewhere, and a GIT_DIR
    # inherited from a hook (as Git exports to hooks) is ignored.
    fixture landed-repo
    commit_in "$W" new.txt n
    tip=$(git -C "$W" rev-parse HEAD)
    RUN_IN=$D GIT_DIR="$M/.git" GIT_WORK_TREE="$M" run_land --repo "$W"
    RUN_IN=
    want_rc 0 "[--repo with GIT_DIR exported]"
    want_true "[--repo] main contains the session tip" "is_ancestor $tip main"

    # A post-merge hook in the main checkout commits a capture on top: main
    # ends past the tip, and that is still "landed".
    fixture landed-capture
    commit_in "$W" new.txt n
    tip=$(git -C "$W" rev-parse HEAD)
    cat >"$M/.git/hooks/post-merge" <<'EOF'
#!/bin/sh
printf '{"captured":1}\n' >settings.json
git add settings.json && git commit -qm capture
echo 'capture: memory/notes.md not captured' >&2
EOF
    chmod +x "$M/.git/hooks/post-merge"
    run_land
    want_rc 0 "[capture after merge]"
    want_first landed
    want_eq "[capture] main ends at the capture" capture "$(git -C "$M" log -1 --format=%s main)"
    want_out "  tip $tip"
    want_out "  main $(git -C "$M" rev-parse main)"
    # A nonfatal report the hook prints reaches the caller.
    want_out "memory/notes.md not captured" "[capture] hook report"
}

case_master() {
    fixture master master
    commit_in "$W" new.txt n
    local tip
    tip=$(git -C "$W" rev-parse HEAD)
    run_land
    want_rc 0
    want_first landed
    want_true "master contains the session tip" "is_ancestor $tip master"
    want_eq "no main branch was created" "" "$(git -C "$M" branch --list main)"
}

# main moved by an ordinary commit: rebase cleanly, leave main alone, and
# say so; the second run (after the caller revalidates) lands.
case_rebased() {
    fixture rebased
    commit_in "$W" new.txt n
    commit_in "$M" other.txt o
    local main_before
    main_before=$(git -C "$M" rev-parse main)
    run_land
    want_rc 10
    want_first rebased
    want_eq "main was not touched" "$main_before" "$(git -C "$M" rev-parse main)"
    want_true "session is rebased onto main" "is_ancestor $main_before sess"
    want_eq "main checkout is clean" "" "$(git -C "$M" status --porcelain)"
    run_land
    want_rc 0 "second run"
    want_first landed
}

# capture_paths <pattern>...: configure them in the main repository.
capture_paths() {
    local p
    for p in "$@"; do git -C "$M" config --local --add landing.captureOnly "$p"; done
}
# capture_row <label> <exit status>: main gained a settings.json commit and a
# memory/new.md commit while the session worked. Which paths need no
# revalidation is the repository's own choice (landing.captureOnly), so by
# default the landing stops at "rebased" as for any other move. Where those
# paths are configured, the rebase still happens but the same run lands.
capture_row() {
    local label=$1 rc=$2 main_before
    fixture "capture-$label"
    commit_in "$W" new.txt n
    commit_in "$M" settings.json '{"a":1}' capture1
    commit_in "$M" memory/new.md m2 capture2
    case $label in
        default) ;;
        configured) capture_paths settings.json 'memory/**' ;;
        mixed)
            # Another path moved as well.
            capture_paths settings.json 'memory/**'
            commit_in "$M" other.txt o ordinary
            ;;
        merge)
            # A merge commit that itself changes another path: a plain listing
            # of a merge's changes is empty.
            capture_paths settings.json 'memory/**'
            git -C "$M" switch -q -c side main~1
            commit_in "$M" memory/side.md s capture3
            git -C "$M" switch -q main
            git -C "$M" merge -q --no-ff --no-commit side 2>/dev/null
            commit_in "$M" other.txt o merge
            ;;
        global)
            # A machine-wide value would drop validation in every repository.
            git config --global landing.captureOnly '**'
            ;;
        empty) capture_paths '' ;;
        configured-subfolder)
            # The patterns count from the top of the repository.
            capture_paths settings.json 'memory/**'
            RUN_IN=$W/memory
            ;;
        subfolder)
            # Run from a folder the ordinary change is outside of.
            capture_paths settings.json 'memory/**'
            commit_in "$M" other.txt o ordinary
            RUN_IN=$W/memory
            ;;
        literal)
            # /commit passes Git literal paths, which may be exported.
            capture_paths settings.json 'memory/**'
            commit_in "$M" other.txt o ordinary
            export GIT_LITERAL_PATHSPECS=1
            ;;
    esac
    main_before=$(git -C "$M" rev-parse main)
    run_land
    RUN_IN=
    unset GIT_LITERAL_PATHSPECS
    git config --global --unset-all landing.captureOnly
    want_rc "$rc" "[$label]"
    if [ "$rc" = 0 ]; then
        want_first landed
        want_true "[$label] main has the captures and the session" "is_ancestor $main_before main && is_ancestor sess main"
    else
        want_first rebased
        want_eq "[$label] main was not touched" "$main_before" "$(git -C "$M" rev-parse main)"
    fi
}
case_capture_only() {
    capture_row default 10
    capture_row configured 0
    capture_row mixed 10
    capture_row merge 10
    capture_row global 10
    capture_row empty 10
    capture_row configured-subfolder 0
    capture_row subfolder 10
    capture_row literal 10
}

rebase_open() { [ -d "$(git -C "$W" rev-parse --git-path rebase-merge)" ]; }

# A branch of two commits that each conflict with main: each run reports the
# files of the commit the rebase stopped on, staged resolutions are not taken
# for uncommitted changes, and "resolved" comes only once the whole rebase has
# finished.
case_conflict() {
    fixture conflict
    commit_in "$W" f1.txt "one
SESSION
three" s1
    commit_in "$W" f2.txt "one
SESSION
three" s2
    commit_in "$M" f1.txt "one
MAIN
three" m1
    commit_in "$M" f2.txt "one
MAIN
three" m2
    local main_before
    main_before=$(git -C "$M" rev-parse main)

    run_land
    want_rc 11 "first run"
    want_first conflict
    want_out "  f1.txt"
    want_not_out "f2.txt"
    want_true "the rebase is left open" rebase_open
    want_eq "main was not touched" "$main_before" "$(git -C "$M" rev-parse main)"

    run_land
    want_rc 11 "rerun with f1 unresolved"
    want_first conflict
    want_out "  f1.txt"

    # Staged resolution of the first commit: continue (with GIT_EDITOR=false
    # exported by this suite, so an editor wait would fail), and stop on the
    # second commit's conflict.
    printf 'one\nBOTH\nthree\n' >"$W/f1.txt" && git -C "$W" add f1.txt
    run_land
    want_rc 11 "rerun with f1 resolved"
    want_first conflict
    want_out "  f2.txt"
    want_not_out "f1.txt"
    want_true "the rebase is still open" rebase_open

    printf 'one\nBOTH\nthree\n' >"$W/f2.txt" && git -C "$W" add f2.txt
    run_land
    want_rc 14 "rerun with f2 resolved"
    want_first resolved
    want_true "the rebase has finished" "! rebase_open"
    want_eq "session is back on its branch" sess "$(git -C "$W" symbolic-ref --short HEAD)"
    want_eq "main was not touched" "$main_before" "$(git -C "$M" rev-parse main)"

    run_land
    want_rc 0 "run after resolved"
    want_first landed
}

# The ref lock appears after land.sh's lock check, just before the merge runs:
# a git shim on PATH takes it at `merge --ff-only`. (A reference-transaction
# hook could take it later, but only a recent Git runs that hook early enough,
# so on an older one the landing would simply succeed.) Git then fails with
# "update_ref failed" after updating the main checkout's index and files.
# land.sh must say the checkout changed without main moving, show the status,
# and repair nothing.
case_failed_ref_lock() {
    fixture failed
    commit_in "$W" new.txt n
    local real shim
    real=$(command -v git)
    shim="$D/shim"
    mkdir -p "$shim"
    cat >"$shim/git" <<EOF
#!/bin/sh
case " \$* " in
    *" merge --ff-only "*) : >"$M/.git/refs/heads/main.lock" ;;
esac
exec "$real" "\$@"
EOF
    chmod +x "$shim/git"
    local main_before
    main_before=$(git -C "$M" rev-parse main)
    PATH="$shim:$PATH" run_land
    want_rc 1
    want_first failed
    want_out "changed without moving main"
    want_out "A  new.txt"
    want_eq "main did not move" "$main_before" "$(git -C "$M" rev-parse main)"
    want_eq "nothing was repaired" "A  new.txt" "$(git -C "$M" status --short --untracked-files=no)"
}

# merge.autoStash and rebase.autoStash set: landing must not stash the
# operator's edit in the main checkout. An autostash rewrites the edited file
# (measured: a new inode) even at a path the fast-forward does not touch, so
# the file's inode is the observable.
case_autostash() {
    fixture autostash
    git -C "$M" config merge.autoStash true
    git -C "$M" config rebase.autoStash true
    commit_in "$W" new.txt n
    commit_in "$M" other.txt o
    printf 'operator edit\n' >>"$M/a.txt"
    local inode_before
    inode_before=$(ls -i "$M/a.txt" | awk '{print $1}')
    run_land
    want_rc 10 "first run (main moved)"
    run_land
    want_rc 0 "second run"
    want_not_out autostash
    want_eq "the operator's file was not rewritten" "$inode_before" "$(ls -i "$M/a.txt" | awk '{print $1}')"
    want_eq "the operator's edit is still there" " M a.txt" "$(git -C "$M" status --short --untracked-files=no)"
    want_eq "no stash was left" "" "$(git -C "$M" stash list)"
}

# Python is looked up on PATH. Without a working one (macOS has a stand-in that
# only offers to install it) the landing stops before it rebases or takes the
# lock, and says what is missing.
no_python_row() {
    fixture "no-python-$1"
    commit_in "$W" new.txt n
    commit_in "$M" other.txt o
    local tool before
    mkdir "$D/bin"
    for tool in bash cat git mkdir mktemp mv ps rm sed sleep wc; do
        # A copy of a program does not run on Windows without its libraries.
        if [ "$WINDOWS" = yes ]; then
            printf '#!%s\nexec "%s" "$@"\n' "$BASH" "$(command -v "$tool")" >"$D/bin/$tool"
        else
            ln -s "$(command -v "$tool")" "$D/bin/$tool"
        fi
    done
    [ "$1" = stand-in ] && printf '#!/bin/sh\nexit 1\n' >"$D/bin/python3" && chmod +x "$D/bin/python3"
    before=$(snap_both)
    PATH="$D/bin" run_land
    want_rc 1 "[$1]"
    want_first "failed: python3"
    want_unchanged "$before"
}
case_no_python() {
    no_python_row missing
    no_python_row stand-in
}

# One landing at a time per repository: a mkdir lock in the common Git
# directory holding its owner's PID. hold_lock <pid> takes it on <pid>'s behalf.
hold_lock() {
    mkdir "$M/.git/land.lock" && printf '%s\n' "$1" >"$M/.git/land.lock/pid"
}
live_holder() {
    sleep 60 &
    HOLDERS="$HOLDERS $!"
    LIVE=$!
}
case_landing_lock() {
    fixture lock-held
    commit_in "$W" new.txt n
    live_holder
    hold_lock "$LIVE"
    local before
    before=$(snap_both)
    run_land
    want_rc 12 "[held]"
    want_first blocked
    want_out "land.lock" "[held] output"
    want_unchanged "$before"

    # The holder finishes partway through the wait: landing waits, then lands
    # and releases the lock it took.
    fixture lock-released
    commit_in "$W" new.txt n
    live_holder
    hold_lock "$LIVE"
    ( sleep 1; rm -rf "$M/.git/land.lock" ) &
    LAND_WAIT_SECONDS=5 run_land
    want_rc 0 "[released]"
    want_true "[released] the lock is gone afterwards" "[ ! -e '$M/.git/land.lock' ]"

    # The holder died and left its lock behind: it is broken, and landing
    # proceeds.
    fixture lock-dead
    commit_in "$W" new.txt n
    sh -c 'exit 0' &
    local dead=$!
    wait "$dead"
    hold_lock "$dead"
    run_land
    want_rc 0 "[dead owner]"
    want_true "[dead owner] the lock is gone afterwards" "[ ! -e '$M/.git/land.lock' ]"
}

# main moves again after land.sh's checks, just before its fast-forward (the
# operator commits in the main checkout; the landing lock does not stop that).
# A git shim on PATH makes that ordinary commit once, at the first
# `merge --ff-only`. The refusal is handled like main having moved: rebase,
# and report "rebased" without touching main.
case_moved_again() {
    fixture moved-again
    commit_in "$W" new.txt n
    local real shim
    real=$(command -v git)
    shim="$D/shim"
    mkdir -p "$shim"
    cat >"$shim/git" <<EOF
#!/bin/sh
case " \$* " in
    *" merge --ff-only "*)
        if [ ! -e "$D/moved" ]; then
            : >"$D/moved"
            printf 'late\n' >"$M/late.txt"
            "$real" -C "$M" add late.txt && "$real" -C "$M" commit -qm late
        fi ;;
esac
exec "$real" "\$@"
EOF
    chmod +x "$shim/git"
    PATH="$shim:$PATH" run_land
    local late
    late=$(git -C "$M" rev-parse main)
    want_rc 10
    want_first rebased
    want_eq "main is the operator's late commit" late "$(git -C "$M" log -1 --format=%s main)"
    want_true "session is rebased onto it" "is_ancestor $late sess"
}

# An ignored operator file appears at an incoming path after land.sh's
# checks, just before the fast-forward (a build writing x.log). The merge must
# refuse rather than overwrite it, and the landing reports "blocked".
case_late_ignored() {
    fixture late-ignored
    commit_in "$W" x.log session
    local real shim
    real=$(command -v git)
    shim="$D/shim"
    mkdir -p "$shim"
    cat >"$shim/git" <<EOF
#!/bin/sh
case " \$* " in
    *" merge --ff-only "*) [ -e "$M/x.log" ] || printf 'operator log\\n' >"$M/x.log" ;;
esac
exec "$real" "\$@"
EOF
    chmod +x "$shim/git"
    local main_before
    main_before=$(git -C "$M" rev-parse main)
    PATH="$shim:$PATH" run_land
    want_rc 12
    want_first blocked
    want_out "x.log"
    want_eq "the operator's ignored file survives" "operator log" "$(cat "$M/x.log")"
    want_eq "main was not moved" "$main_before" "$(git -C "$M" rev-parse main)"
}

# Every blocked landing names what is in the way and leaves the main checkout
# and session worktree byte-identical. Git refuses some of these itself; the
# ignored-path rows are ones a fast-forward silently overwrites or deletes.
blocked_row() {
    local row=$1 phrase=$2
    fixture "blocked-${row//[:\/]/-}" # a colon cannot be in a name on Windows
    case "$row" in
        local_change)
            commit_in "$W" a.txt session
            printf 'operator edit\n' >>"$M/a.txt"
            ;;
        untracked)
            commit_in "$W" n.txt session
            printf 'operator file\n' >"$M/n.txt"
            ;;
        ignored)
            # *.log is ignored; the session force-adds one.
            commit_in "$W" x.log session
            printf 'operator log\n' >"$M/x.log"
            ;;
        ignored_parent)
            # An ignored FILE "build" where the session brings a tracked
            # directory build/: Git deletes the file silently.
            commit_in "$W" build/out.txt session
            printf 'operator build file\n' >"$M/build"
            ;;
        ignored_dir_at_file)
            # An ignored DIRECTORY cache/ where the session brings a tracked
            # file "cache": Git deletes the directory silently.
            commit_in "$W" cache session
            mkdir -p "$M/cache" && printf 'operator cache\n' >"$M/cache/x"
            ;;
        ignored_under_tracked_dir)
            # Tracked directory d/ holding an ignored d/tmp.log in the main
            # checkout; the session replaces the directory with a file "d".
            commit_in "$M" d/keep k
            git -C "$W" reset -q --hard "$BR"
            git -C "$W" rm -q -r d
            commit_in "$W" d session
            printf 'operator log\n' >"$M/d/tmp.log"
            ;;
        lock:*)
            # A Git lock held in the main checkout for longer than land.sh
            # waits (LAND_WAIT_SECONDS).
            commit_in "$W" new.txt n
            mkdir -p "$(dirname "$M/.git/${row#lock:}")"
            : >"$M/.git/${row#lock:}"
            ;;
    esac
    local before
    before=$(snap_both)
    run_land
    want_rc 12 "[$row]"
    want_first blocked
    want_out "$phrase" "[$row] output"
    want_unchanged "$before"
}
case_blocked() {
    blocked_row local_change "  a.txt"
    blocked_row untracked "  n.txt"
    blocked_row ignored "  x.log"
    blocked_row ignored_parent "  build"
    blocked_row ignored_dir_at_file "  cache/"
    blocked_row ignored_under_tracked_dir "  d/tmp.log"
    blocked_row lock:index.lock "index.lock"
    blocked_row lock:HEAD.lock "HEAD.lock"
    blocked_row lock:ORIG_HEAD.lock "ORIG_HEAD.lock"
    blocked_row lock:refs/heads/main.lock "refs/heads/main.lock"
}

# Every refusal leaves the main checkout and the session worktree
# byte-identical and names its reason. One row per refused situation; each
# row sets the situation up on a fresh fixture and names a phrase the output
# must contain.
refused_row() {
    local row=$1 phrase=$2
    fixture "refused-$row"
    commit_in "$W" new.txt n
    case "$row" in
        main_worktree) RUN_IN=$M ;;
        main_subdir) RUN_IN=$M/memory ;;
        outside) RUN_IN=$D/outside && mkdir -p "$RUN_IN" ;;
        not_opted_in) git -C "$M" config --unset landing.branch ;;
        main_other_branch) git -C "$M" switch -q -c feature ;;
        subagent)
            # Where Claude Code puts subagent isolation worktrees.
            git -C "$M" worktree add -q -b agentb "$M/.claude/worktrees/agent-abc"
            commit_in "$M/.claude/worktrees/agent-abc" agent.txt x
            RUN_IN=$M/.claude/worktrees/agent-abc
            ;;
        detached) git -C "$W" switch -q --detach ;;
        uncommitted)
            # Autostash on: the edit must be refused, not stashed and landed.
            git -C "$M" config rebase.autoStash true
            git -C "$M" config merge.autoStash true
            printf 'edited\n' >>"$W/a.txt"
            printf 'staged\n' >>"$W/f1.txt" && git -C "$W" add f1.txt
            ;;
        nothing) git -C "$W" reset -q --hard "$BR" ;;
        main_merge | main_rebase)
            # A conflicted merge (HEAD stays on main) or rebase (HEAD
            # detached) left open in the main checkout by the operator.
            git -C "$M" switch -q -c side
            commit_in "$M" a.txt side
            git -C "$M" switch -q "$BR"
            commit_in "$M" a.txt mainline
            if [ "$row" = main_merge ]; then
                git -C "$M" merge -q side >/dev/null 2>&1
            else
                git -C "$M" rebase side >/dev/null 2>&1
            fi
            ;;
    esac
    local before
    before=$(snap_both)
    run_land
    want_rc 13 "[$row]"
    want_first refused
    want_out "$phrase" "[$row] output"
    want_unchanged "$before"
    RUN_IN=
}
case_refused() {
    refused_row main_worktree "main worktree"
    refused_row main_subdir "main worktree"
    refused_row outside "not inside a Git repository"
    refused_row not_opted_in "landing.branch"
    refused_row main_other_branch "not on main"
    refused_row subagent "subagent"
    refused_row detached "detached HEAD"
    refused_row uncommitted "uncommitted changes"
    refused_row nothing "nothing to land"
    refused_row main_merge "merge in progress"
    refused_row main_rebase "rebase in progress"
}

# Windows does not replace a file that a program has open. The landing says so and
# leaves the main checkout as it was.
case_open_file() {
    if [ "$WINDOWS" = no ]; then return; fi
    fixture open-file
    printf 'new\n' >"$W/a-first.txt"
    commit_in "$W" f1.txt changed
    git -C "$W" add a-first.txt && git -C "$W" commit -qm second
    python3 -c 'import sys, time
with open(sys.argv[1]):
    open(sys.argv[2], "w").close()
    time.sleep(60)' "$M/f1.txt" "$D/held" &
    local holder=$! before
    HOLDERS="$HOLDERS $holder"
    for _ in {1..100}; do [ -e "$D/held" ] && break; sleep 0.1; done
    before=$(snap_both)
    run_land
    want_rc 12 "[open file]"
    want_out "  f1.txt (open in another program)" "[open file] output"
    want_unchanged "$before"
    kill -9 "$holder" 2>/dev/null
    wait "$holder" 2>/dev/null
    run_land
    want_rc 0 "[open file, closed again]"
}

# A running program cannot be replaced either.
case_running_program() {
    if [ "$WINDOWS" = no ]; then return; fi
    fixture running
    cp "$(cygpath -S)/ping.exe" "$W/z.exe"
    git -C "$W" add z.exe && git -C "$W" commit -qm program
    run_land
    want_rc 0 "[setup]"
    printf 'more' >>"$W/z.exe"
    commit_in "$W" a.txt changed
    git -C "$W" commit -qam 'new program'
    "$M/z.exe" -n 60 127.0.0.1 >/dev/null &
    local program=$! before
    HOLDERS="$HOLDERS $program"
    sleep 1
    before=$(snap_both)
    run_land
    want_rc 12 "[running]"
    want_out "  z.exe (open in another program)" "[running]"
    want_unchanged "$before"
    kill -9 "$program" 2>/dev/null
    wait "$program" 2>/dev/null
}

# ── Runner ──────────────────────────────────────────────────────────────────

if [ $# -eq 0 ]; then
    set -- $(declare -F | awk '$3 ~ /^case_/ {sub(/^case_/, "", $3); print $3}')
fi
for name in "$@"; do
    CASE=$name
    # A mistyped case name must fail the run, not pass with no assertions.
    if ! declare -F "case_$name" >/dev/null; then
        bad "no such case"
        continue
    fi
    RUN_IN=
    "case_$name"
done
COMPLETED=yes
