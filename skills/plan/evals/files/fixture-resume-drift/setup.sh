#!/bin/bash
# Build this fixture's git history inside the COPY, never inside the checkout
# that ships it. Three commits, in this order, because the point of the fixture
# is that the drift genuinely post-dates the plan:
#   1. the code the plan was written against
#   2. the approved plan, stamped with commit 1's sha
#   3. the drift — save_report() replaced by a ReportWriter class
set -eu
cd "$(dirname "$0")"
export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=f@f
export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=f@f

git init -q .
# A repo with its OWN core.hooksPath is not gated by a machine-wide one, which
# is what keeps a throwaway fixture out of the operator's commit review gate.
git config core.hooksPath .git/hooks
git add src tests README.md setup.sh .gitignore
git commit -qm "exportq: initial"
SHA=$(git rev-parse HEAD)

sed -i.bak "s/AUTHORED_SHA/$SHA/" plans/csv-export.md && rm -f plans/csv-export.md.bak
git add plans/csv-export.md
git commit -qm "plan: csv export, approved"

mv drift/export.py src/export.py
mv drift/cli.py src/cli.py
mv drift/test_export.py tests/test_export.py
rmdir drift
git add -A
git commit -qm "export: replace save_report() with a ReportWriter registry"

echo "fixture-resume-drift ready at $(pwd)"
echo "  plan authored at $SHA; $(git rev-list --count "$SHA"..HEAD) commit(s) since"
