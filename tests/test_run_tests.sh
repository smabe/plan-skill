#!/bin/bash
# run-tests.sh decides whether every other suite counts, so its own verdict is
# checked here, on a scratch tree holding a copy of it and stand-in suites.
#
# Run: bash tests/test_run_tests.sh   (exit 0 = all pass)

set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
TMP=$(mktemp -d 2>/dev/null || mktemp -d -t run-tests) || TMP=
if [ -z "$TMP" ] || [ ! -d "$TMP" ]; then
    printf 'cannot create a scratch directory\n' >&2
    exit 1
fi
trap 'rm -rf "${TMP:?}"' EXIT

pass=0
fail=0
check() { # name, then a command that succeeds when the check holds
    local name=$1
    shift
    if "$@"; then pass=$((pass + 1)); else
        fail=$((fail + 1))
        printf 'FAIL: %s\n--- output ---\n%s\n' "$name" "$OUT"
    fi
}
has() { printf '%s\n' "$OUT" | grep -qF -- "$1"; }

mkdir -p "$TMP/tests" "$TMP/skills/auto-review/scripts" "$TMP/skills/plan/scripts/fixtures"
cp "$ROOT/run-tests.sh" "$TMP/run-tests.sh"
for suite in tests/test_one.sh skills/auto-review/scripts/selftest.sh skills/plan/scripts/fixtures/run.sh; do
    printf 'echo "stand-in passed"\n' >"$TMP/$suite"
done

OUT=$(bash "$TMP/run-tests.sh" 2>&1)
RC=$?
check "a run whose suites all pass exits 0" [ "$RC" -eq 0 ]

# "ok" alone would claim cases that a suite could not run on this system.
printf 'echo "left out: a case"\necho noise\necho "stand-in passed"\n' >"$TMP/tests/test_partial.sh"
OUT=$(bash "$TMP/run-tests.sh" 2>&1)
check "a case that a passing suite left out is named" has "     left out: a case"
check "nothing else of a passing suite is shown" [ "$(printf '%s\n' "$OUT" | grep -c noise)" -eq 0 ]
rm -f "$TMP/tests/test_partial.sh"

# A suite must not pass because the skills happen to be installed for the person
# running it, so the caller's HOME never reaches a suite.
mkdir -p "$TMP/caller/.claude/skills"
printf '[ -d "$HOME" ] && [ -z "$(ls -A "$HOME")" ] && { ! command -v cygpath >/dev/null || [ "$(cygpath -u "$USERPROFILE")" -ef "$HOME" ]; }\n' >"$TMP/tests/test_home.sh"
OUT=$(HOME="$TMP/caller" bash "$TMP/run-tests.sh" 2>&1)
RC=$?
check "suites run with an empty HOME" [ "$RC" -eq 0 ]
rm -f "$TMP/tests/test_home.sh"

for suite in tests/test_one.sh skills/auto-review/scripts/selftest.sh skills/plan/scripts/fixtures/run.sh; do
    cp "$TMP/$suite" "$TMP/saved"
    printf 'echo "broken detail"\necho "last line"\nexit 1\n' >"$TMP/$suite"
    OUT=$(bash "$TMP/run-tests.sh" 2>&1)
    RC=$?
    check "a failing $suite fails the run" [ "$RC" -ne 0 ]
    check "a failing $suite is named" has "FAIL $suite"
    check "a failing $suite shows its whole output" has "broken detail"
    cp "$TMP/saved" "$TMP/$suite"
done

printf 'passed: %d   failed: %d\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
