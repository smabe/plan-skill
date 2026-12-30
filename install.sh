#!/bin/bash
# install.sh [--uninstall] — link this checkout's skills into ~/.claude/skills.
#
# Claude Code gives the names /plan and /commit only to a personal skill, so
# each folder under skills/ is linked there one by one. The links point at this
# checkout: `git pull` updates the skills, and moving the checkout breaks them.
# On Windows, where this runs in Git for Windows' bash, they are junctions, which
# need no administrator; `ln -s` would make a copy there.
#
# It never replaces or removes anything that is not a link to this checkout.
# If one of the names is taken, it links nothing at all, because the skills
# call each other and a partial set would run against someone else's version.
#
# Exit: 0 done, 1 nothing or not everything could be linked, 2 wrong usage.

set -u
ROOT=$(cd "$(dirname "$0")" && pwd -P) || exit 1
case "$OSTYPE" in
    msys* | cygwin*)
        # Claude Code reads its skills from here, whatever HOME says.
        HOME=$(cygpath -u "${USERPROFILE:?}") || exit 1
        # A path goes to cmd as a quoted value of a variable that it expands
        # last, so no character in the path has a meaning to it. bash must not
        # take /J and the like for paths.
        link_to() { # <target> <link>
            TARGET="\"$(cygpath -w "$1")\"" LINK="\"$(cygpath -w "$2")\"" MSYS_NO_PATHCONV=1 \
                cmd.exe /d /v:on /c mklink /J '!LINK!' '!TARGET!' >/dev/null
        }
        ;;
    *) link_to() { ln -s "$1" "$2"; } ;;
esac
DEST="${HOME:?}/.claude/skills"

# ours <path> <skill folder>: <path> leads to that folder of this checkout. The
# folders are compared, not their names, which Windows spells in any case.
ours() { [ "$1" -ef "$2" ]; }

case "$#:${1:-}" in
    0:) ;;
    1:--uninstall)
        for skill in "$ROOT"/skills/*/; do
            skill=${skill%/}
            link="$DEST/${skill##*/}"
            if [ -L "$link" ] && ours "$link" "$skill"; then
                rm "$link" || exit 1
                printf 'removed %s\n' "$link"
            fi
        done
        exit 0
        ;;
    *)
        printf 'usage: install.sh [--uninstall]\n' >&2
        exit 2
        ;;
esac

conflicts=
for skill in "$ROOT"/skills/*/; do
    skill=${skill%/}
    link="$DEST/${skill##*/}"
    if [ -L "$link" ] || [ -e "$link" ]; then
        ours "$link" "$skill" && continue
        [ -L "$link" ] && link="$link -> $(readlink "$link")"
        conflicts="$conflicts  $link
"
    fi
done
if [ -n "$conflicts" ]; then
    printf 'Nothing was installed. These exist already and do not lead to %s:\n%sMove or remove them, then run install.sh again.\n' \
        "$ROOT/skills" "$conflicts" >&2
    exit 1
fi

mkdir -p "$DEST" || exit 1
for skill in "$ROOT"/skills/*/; do
    skill=${skill%/}
    link="$DEST/${skill##*/}"
    ours "$link" "$skill" && continue
    link_to "$skill" "$link" && ours "$link" "$skill" || {
        printf '%s could not be linked to %s.\n' "$link" "$skill" >&2
        exit 1
    }
done
printf 'The skills in %s are linked into %s.\n' "$ROOT/skills" "$DEST"
