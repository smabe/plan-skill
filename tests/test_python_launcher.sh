#!/bin/bash
# python.sh starts Python for the skills' documented commands and their scripts.
# On macOS and Linux it is `python3` and nothing else; on Windows it has to find
# one that really runs. bash takes OSTYPE from the environment when it is set,
# so the Windows choice is tested everywhere, with stand-ins for Python.
#
# Run: bash tests/test_python_launcher.sh   (exit 0 = all pass)

set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
LAUNCHER="$ROOT/skills/auto-review/scripts/python.sh"
PHASE="$ROOT/skills/auto-review/scripts/phase-review.py"
TMP=$(mktemp -d 2>/dev/null || mktemp -d -t python-launcher) || TMP=
if [ -z "$TMP" ] || [ ! -d "$TMP" ]; then
    printf 'cannot create a scratch directory\n' >&2
    exit 1
fi
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "${TMP:?}"' EXIT
export PYTHONDONTWRITEBYTECODE=1

pass=0
fail=0
OUT=
want_eq() { # name, wanted, got
    if [ "$2" = "$3" ]; then pass=$((pass + 1)); else
        fail=$((fail + 1))
        printf 'FAIL: %s\n  want: %s\n  got:  %s\n  output: %s\n' "$1" "$2" "$3" "$OUT"
    fi
}

# stand_in <folder> <name> <good|old|placeholder>: a Python that prints its name
# and arguments. An old one fails the version probe; a placeholder never runs.
stand_in() {
    mkdir -p "$TMP/$1"
    {
        printf '#!/bin/bash\n'
        [ "$3" != placeholder ] || printf 'exit 49\n'
        printf 'for a in "$@"; do case "$a" in *version_info*) cat >/dev/null; exit %s ;; esac; done\n' "$([ "$3" = old ] && echo 1 || echo 0)"
        printf 'printf "%s:"; printf " <%%s>" "$@"; echo; cat; exit 7\n' "$2"
    } >"$TMP/$1/$2"
    chmod +x "$TMP/$1/$2"
}
# launch <ostype> <folder> [argument]...: run the launcher with only that folder on
# PATH, and /bin for the stand-ins' own cat.
launch() {
    local os=$1 dir=$2
    shift 2
    OUT=$(printf 'program on stdin' | OSTYPE=$os PATH="$TMP/$dir" "$BASH" "$LAUNCHER" "$@" 2>&1)
    RC=$?
}
# The stand-ins need `cat`, and nothing else may come from the system folders,
# because they can hold a Python.
cat_path=$(command -v cat)
mkdir "$TMP/tools"
printf '#!%s\nexec "%s" "$@"\n' "$BASH" "$cat_path" >"$TMP/tools/cat"
chmod +x "$TMP/tools/cat"
tools() { cp "$TMP/tools/cat" "$TMP/$1/cat"; }

stand_in unix python3 good
stand_in unix python good
tools unix
launch linux-gnu unix -I "a b" ''
want_eq "elsewhere python3 gets the arguments and stdin unchanged" \
    "python3: <-I> <a b> <>
program on stdin" "$OUT"
want_eq "elsewhere the exit status passes through" 7 "$RC"

stand_in only-python python good
tools only-python
launch linux-gnu only-python x
want_eq "elsewhere no other name is tried" 127 "$RC"

for os in msys cygwin; do
    launch "$os" unix -I "a b"
    want_eq "[$os] Windows adds UTF-8 mode and keeps stdin for the program" \
        "python3: <-X> <utf8> <-I> <a b>
program on stdin" "$OUT"
    want_eq "[$os] the exit status passes through" 7 "$RC"
done

for kind in placeholder old; do
    stand_in "skip-$kind" python3 "$kind"
    stand_in "skip-$kind" python good
    tools "skip-$kind"
    launch msys "skip-$kind" x
    want_eq "Windows skips a python3 that is $kind" "python: <-X> <utf8> <x>
program on stdin" "$OUT"
done

stand_in only-py py good
tools only-py
launch msys only-py x
want_eq "Windows takes py -3 when that is all there is" "py: <-3> <-X> <utf8> <x>
program on stdin" "$OUT"

stand_in none python3 placeholder
stand_in none python old
launch msys none x
want_eq "no usable Python exits 127" 127 "$RC"
want_eq "no usable Python is said in one line" 1 "$(printf '%s\n' "$OUT" | grep -c .)"

# With the Python that is really here.
OUT=$("$BASH" "$LAUNCHER" -I -c 'import sys; sys.stdout.buffer.write(("\u2713 " + sys.argv[1]).encode(sys.stdout.encoding))' 'a b' 2>&1)
want_eq "the Python here writes UTF-8 through a pipe" "✓ a b" "$OUT"

# The scripts find the launcher by their own path, which on Windows can be
# written with backslashes only.
if command -v cygpath >/dev/null; then
    for script in commit/scripts/land.sh plan/scripts/plan-worktree.sh; do
        OUT=$(cd "$TMP" && "$BASH" -x "$(cygpath -w "$ROOT/skills/$script")" 2>&1 | sed -n 's/^+* *PYTHON_SH=\(.*python\.sh\)$/\1/p' | tail -n 1)
        want_eq "$script finds the launcher from a path with backslashes" yes "$([ -f "$OUT" ] && echo yes)"
    done
fi

# Git Bash users turn off its path conversion for Docker and the like. Git and
# Python would then not find the /c/... paths that the scripts give them.
if command -v cygpath >/dev/null; then
    mkdir "$TMP/unconverted" && git -C "$TMP/unconverted" init -q -b main
    git -C "$TMP/unconverted" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m seed
    git -C "$TMP/unconverted" config landing.branch main
    git -C "$TMP/unconverted" worktree add -q "$TMP/unconverted-wt" -b topic
    mkdir "$TMP/unconverted/plans" && echo '# demo' >"$TMP/unconverted/plans/demo.md"
    echo 'print("started")' >"$TMP/started.py"
    unconverted() { OUT=$(cd "$1" && shift && MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$BASH" "$@" 2>&1); RC=$?; }
    unconverted "$TMP" "$LAUNCHER" "$TMP/started.py"
    want_eq "without path conversion, Python finds its program" started "$OUT"
    unconverted "$TMP/unconverted" "$ROOT/skills/plan/scripts/plan-check.sh" demo --repo "$TMP/unconverted"
    want_eq "without path conversion, plan-check reads the plan" 1 "$RC"
    unconverted "$TMP/unconverted-wt" "$ROOT/skills/commit/scripts/land.sh"
    want_eq "without path conversion, land.sh knows both checkouts" yes "$(case $OUT in *'nothing to land'*) echo yes ;; *) echo "$OUT" ;; esac)"
fi

# phase-review.py has to start where fcntl does not exist. What needs the lock
# is refused there by name.
git -C "$TMP" init -q -b main repo
git -C "$TMP/repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m seed
cat >"$TMP/blocked.py" <<'PY'
# subprocess picks its own implementation by looking for msvcrt, so it goes first.
import runpy, subprocess, sys, tempfile
sys.modules["fcntl"] = None
sys.modules["msvcrt"] = None
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
phase() { OUT=$("$BASH" "$LAUNCHER" "$TMP/blocked.py" "$PHASE" --repo "$TMP/repo" "$@" 2>&1); RC=$?; }
phase status
want_eq "without a lock, status answers" 0 "$RC"
phase begin --plan demo --shard p1
want_eq "without a lock, begin is refused" 3 "$RC"
case "$OUT" in *'"LOCK_UNSUPPORTED"'*) pass=$((pass + 1)) ;; *) want_eq "the refusal has a name" LOCK_UNSUPPORTED "$OUT" ;; esac

printf 'passed: %d   failed: %d\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
