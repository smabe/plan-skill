#!/bin/bash
# Behaviour tests for install.sh, which links the skill folders of this
# checkout into ~/.claude/skills. Every case runs it with a scratch HOME, so
# the caller's own skills are never read or changed.
#
# Run: bash tests/test_install.sh   (exit 0 = all pass)

set -u
SOURCE=$(cd "$(dirname "$0")/.." && pwd -P)
SKILLS="auto-review commit plan tdd"

TMP=$(mktemp -d 2>/dev/null || mktemp -d -t install) || TMP=
if [ -z "$TMP" ] || [ ! -d "$TMP" ]; then
    printf 'cannot create a scratch directory\n' >&2
    exit 1
fi
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "${TMP:?}"' EXIT

# The installer runs from a copy of the checkout, so a faulty one that writes
# through a link cannot change the skills being tested.
ROOT="$TMP/plan skill"
mkdir "$ROOT"
cp "$SOURCE/install.sh" "$ROOT/install.sh"
cp -R "$SOURCE/skills" "$ROOT/skills"
CHECKOUT=$(find "$ROOT/skills" | LC_ALL=C sort)

pass=0
fail=0
want_eq() { # name, wanted, got
    if [ "$2" = "$3" ]; then pass=$((pass + 1)); else
        fail=$((fail + 1))
        printf 'FAIL: %s\n  want: %s\n  got:  %s\n  output: %s\n' "$1" "$2" "$3" "$OUT"
    fi
}
want_out() { # name, text
    case "$OUT" in
        *"$2"*) pass=$((pass + 1)) ;;
        *) fail=$((fail + 1)); printf 'FAIL: %s\n  output lacks: %s\n  output: %s\n' "$1" "$2" "$OUT" ;;
    esac
}
# home <name>: a fresh HOME for one case. Its path has a space.
home() { H="$TMP/$1 home"; D="$H/.claude/skills"; mkdir -p "$H"; }
run_install() { OUT=$(HOME="$H" bash "$ROOT/install.sh" "$@" 2>&1); RC=$?; }
# tree: every path in $H, with each link's target and each file's content.
tree() {
    (cd "$H" && find . | LC_ALL=C sort | while IFS= read -r p; do
        if [ -L "$p" ]; then printf '%s -> %s\n' "$p" "$(readlink "$p")"
        elif [ -f "$p" ]; then printf '%s = %s\n' "$p" "$(cat "$p")"
        else printf '%s\n' "$p"; fi
    done)
}
# linked: the tree of a HOME that holds the four links and nothing else.
linked() {
    printf '.\n./.claude\n./.claude/skills\n'
    for s in $SKILLS; do printf './.claude/skills/%s -> %s/skills/%s\n' "$s" "$ROOT" "$s"; done
}

home empty
run_install
want_eq "an empty HOME gets the four links" "$(linked)" "$(tree)"
want_eq "a first install succeeds" 0 "$RC"

run_install
want_eq "a second install succeeds" 0 "$RC"
want_eq "a second install changes nothing" "$(linked)" "$(tree)"
want_eq "a second install leaves the checkout as it was" "$CHECKOUT" "$(find "$ROOT/skills" | LC_ALL=C sort)"

# conflict_row <label>: something the installer did not create already has a
# skill's name. Nothing is linked, not even the skills whose names are free,
# and every conflict is named.
conflict_row() {
    home "conflict $1"
    mkdir -p "$D"
    case $1 in
        file) printf 'mine\n' >"$D/plan" ;;
        folder) mkdir "$D/plan" && printf 'mine\n' >"$D/plan/SKILL.md" ;;
        link) mkdir "$H/other" && ln -s "$H/other" "$D/plan" ;;
        broken-link) ln -s "$H/gone" "$D/plan" ;;
    esac
    ln -s "$H/elsewhere" "$D/tdd"
    local before
    before=$(tree)
    run_install
    want_eq "[$1] a conflict fails the install" 1 "$RC"
    want_eq "[$1] a conflict changes nothing" "$before" "$(tree)"
    want_out "[$1] the conflict is named" "$D/plan"
    want_out "[$1] a link's target is named" "$D/tdd -> $H/elsewhere"
}
for kind in file folder link broken-link; do conflict_row "$kind"; done

# A mistyped option, or a request for help, must not install anything.
home option
run_install --unistall
want_eq "an unknown option installs nothing" "." "$(tree)"
want_eq "an unknown option fails" 2 "$RC"

# A folder that cannot be made is a failure, not a quiet partial install.
home not-a-folder
mkdir "$H/.claude"
printf 'x' >"$D"
run_install
want_eq "an unusable skills folder fails the install" 1 "$RC"
want_eq "an unusable skills folder is left as it was" "$(printf '.\n./.claude\n./.claude/skills = x')" "$(tree)"

# Uninstalling removes this checkout's links and nothing else.
home uninstall
run_install
rm "$D/tdd"
printf 'mine\n' >"$D/tdd"
mkdir "$D/other"
run_install --uninstall
want_eq "uninstall removes the links and keeps what is not ours" \
    "$(printf '.\n./.claude\n./.claude/skills\n./.claude/skills/other\n./.claude/skills/tdd = mine')" "$(tree)"
want_eq "uninstall succeeds" 0 "$RC"
want_eq "uninstall leaves the checkout as it was" "$CHECKOUT" "$(find "$ROOT/skills" | LC_ALL=C sort)"

printf 'passed: %d   failed: %d\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
