#!/bin/bash
# Turn this copied fixture into a git repo with one commit. Run it inside the
# COPY, never inside the checkout that ships it.
set -eu
cd "$(dirname "$0")"
git init -q .
# A repo with its OWN core.hooksPath is not gated by a machine-wide one, which
# is what keeps a throwaway fixture out of the operator's commit review gate.
git config core.hooksPath .git/hooks
git add -A
GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=f@f \
GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=f@f \
    git commit -qm "previewq: initial"
echo "fixture-lifecycle-race ready at $(pwd) (HEAD $(git rev-parse --short HEAD))"
