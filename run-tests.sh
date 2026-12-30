#!/bin/bash
# Runs every suite, all at the same time: each builds its own scratch
# repositories and shares nothing with the others. Prints one line per suite,
# the cases it left out on this system, and the whole output of any that failed.
#
# Run: ./run-tests.sh   (exit 0 = every suite passed)

set -u
ROOT=$(cd "$(dirname "$0")" && pwd -P)
cd "$ROOT" || exit 1

LOGS=$(mktemp -d 2>/dev/null || mktemp -d -t plan-skill-tests) || exit 1
trap 'rm -rf "${LOGS:?}"' EXIT

# An installed copy of these skills, or the caller's own Git and Claude files,
# must not decide a result, so every suite gets an empty HOME of its own below,
# and Git is kept from reading its config through this variable instead.
unset XDG_CONFIG_HOME
# Suites import the shipped Python helpers; keep bytecode out of the skill
# folders, which are linked or copied into installations as they are.
export PYTHONDONTWRITEBYTECODE=1

suites=(
    tests/test_*.sh
    skills/auto-review/scripts/selftest.sh
    skills/plan/scripts/fixtures/run.sh
)

# Python on Windows takes the home folder from USERPROFILE.
windows=no
case "$OSTYPE" in msys* | cygwin*) windows=yes ;; esac

pids=()
for i in "${!suites[@]}"; do
    mkdir "$LOGS/home-$i" || exit 1
    (
        export HOME="$LOGS/home-$i"
        [ "$windows" = no ] || USERPROFILE=$(cygpath -w "$HOME")
        exec bash "${suites[$i]}"
    ) >"$LOGS/$i" 2>&1 &
    pids+=($!)
done

failed=0
for i in "${!suites[@]}"; do
    if wait "${pids[$i]}"; then
        printf 'ok   %s: %s\n' "${suites[$i]}" "$(tail -n 1 "$LOGS/$i")"
        sed -n 's/^left out/     &/p' "$LOGS/$i"
    else
        failed=$((failed + 1))
        printf 'FAIL %s\n' "${suites[$i]}"
        sed 's/^/     /' "$LOGS/$i"
    fi
done

printf '%d suites, %d failed\n' "${#suites[@]}" "$failed"
[ "$failed" -eq 0 ]
