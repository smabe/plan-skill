#!/bin/bash
# Regression suite for skills/plan/scripts/plan-check.sh.
#
# Every check gets both halves: a malformed fixture that must exit 1 naming the
# check, and the nearest LEGITIMATE format, which must exit 0. The tolerance
# half is the only evidence a check stays quiet where it should — a linter that
# rejects a valid plan is worse than one that misses, because the documented
# repair is to edit the plan.
#
# Every fixture is hermetic: its own throwaway git repo under mktemp, with git
# configuration isolated so a run depends on no checkout but this one.
#
# Run: bash skills/plan/scripts/fixtures/run.sh   (exit 0 = all pass)

set -u
if [ "$#" -ne 0 ]; then
    echo "run.sh takes no arguments (got: $*)" >&2
    exit 2
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
CHECK="$(cd "$HERE/.." && pwd)/plan-check.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }

# ---------------------------------------------------------------- helpers

mkrepo() { # $1 = name -> $TMP/$1, a git repo with one commit and plans/
    git -C "$TMP" init -q "$1"
    mkdir -p "$TMP/$1/plans"
    echo base > "$TMP/$1/base.txt"
    git -C "$TMP/$1" add base.txt
    git -C "$TMP/$1" commit -qm init
}

head_of() { git -C "$TMP/$1" rev-parse HEAD; }

run() { # $1 = repo, rest = args -> combined output; sets RC
    local repo="$1"; shift
    OUT=$(/bin/bash "$CHECK" "$@" --repo "$TMP/$repo" 2>&1)
    RC=$?
}

expect_rc() { # $1 = want rc  $2 = case  $3 = repo  $4.. = args
    local want="$1" name="$2"; shift 2
    run "$@"
    if [ "$RC" = "$want" ]; then ok; else
        bad "$name — exit $RC, wanted $want"$'\n'"$OUT"; fi
}

expect_says() { # $1 = grep -E pattern  $2 = case  $3 = repo  $4.. = args
    local pat="$1" name="$2"; shift 2
    run "$@"
    if printf '%s' "$OUT" | grep -qE "$pat"; then ok; else
        bad "$name — output lacks /$pat/"$'\n'"$OUT"; fi
}

expect_quiet() { # $1 = grep -E pattern the output must NOT contain
    local pat="$1" name="$2"; shift 2
    run "$@"
    if printf '%s' "$OUT" | grep -qE "$pat"; then
        bad "$name — output contains /$pat/ and must not"$'\n'"$OUT"; else ok; fi
}

# A structurally valid single-phase plan, parameterized only by its sha.
valid_single() { # $1 = sha
    cat <<EOF
# Fixture plan

## Status
**Approval: APPROVED 2026-09-01**
**Authored at: $1**

## Goal
Do one bounded thing.

## Scope contract
- **Requested outcome:** the one bounded thing
- **Named semantic boundary:** the fixture module
- **Explicit inclusions:** base.txt
- **Explicit exclusions:** everything else
- **Intent class:** bounded outcome

## Non-goals
- Not touching anything else.

## Work
- Scope trace: DIRECT — the goal names it
- \`base.txt\` — rewrite the base value

## Decisions & findings
### Decision: keep it small  *(status: active)*
- **Rationale:** it is small
- **Alternatives considered:** none
- **Evidence:** base.txt:1

## Failure modes to anticipate
- The value is read somewhere unexpected.

## Test scope
- Runner: the repository suite; base.txt has no tests to extend.

## Done criteria
- base.txt holds the new value and the suite is green.

## Parking lot
(empty)
EOF
}

# ====================================================== 1. USAGE / ENVIRONMENT

mkrepo r_usage
SHA_USAGE=$(head_of r_usage)
valid_single "$SHA_USAGE" > "$TMP/r_usage/plans/good.md"

expect_rc 0 "a structurally valid single-phase plan exits 0" r_usage good
expect_says 'ok — single-phase' "the valid run says what it validated" r_usage good
# A checkout on Windows can hold the plan with CRLF line endings.
valid_single "$SHA_USAGE" | sed "s/\$/$(printf '\r')/" > "$TMP/r_usage/plans/crlf.md"
expect_rc 0 "a valid plan with CRLF line endings exits 0" r_usage crlf
expect_rc 2 "an unknown option is a usage failure" r_usage good --nope
expect_rc 2 "--repo with no value is a usage failure" r_usage good --repo
expect_rc 2 "two plan arguments are a usage failure" r_usage good extra
expect_rc 2 "an unresolvable slug is a usage failure" r_usage no-such-plan
expect_says 'no plan file' "the missing-plan message names the problem" r_usage no-such-plan

# --help is a request that succeeded, not a usage failure.
/bin/bash "$CHECK" --help >/dev/null 2>&1
if [ $? -eq 0 ]; then ok; else bad "--help exits 0"; fi
/bin/bash "$CHECK" >/dev/null 2>&1
if [ $? -eq 2 ]; then ok; else bad "no arguments at all exits 2"; fi

# Outside a git repository there is no authored-at commit to resolve.
mkdir -p "$TMP/nogit/plans"
valid_single "$SHA_USAGE" > "$TMP/nogit/plans/good.md"
/bin/bash "$CHECK" good --repo "$TMP/nogit" >/dev/null 2>&1
if [ $? -eq 2 ]; then ok; else bad "a non-git directory is an environment failure"; fi

# clu's master is a different machine-parsed format; refusing is a usage answer.
mkrepo r_clu
{ valid_single "$(head_of r_clu)"; echo; echo "## Sessions index"; } > "$TMP/r_clu/plans/clu.md"
expect_rc 2 "a clu master is refused rather than judged" r_clu clu
expect_says 'Sessions index' "the clu refusal names what it saw" r_clu clu

# A plan resolved by PATH rather than by slug.
expect_rc 0 "a plan given by path resolves" r_usage "$TMP/r_usage/plans/good.md"

# ============================================================== 2. HEADINGS

mkrepo r_head
SHA_HEAD=$(head_of r_head)
valid_single "$SHA_HEAD" | grep -v '^## Parking lot' > "$TMP/r_head/plans/noparking.md"
expect_rc 1 "a missing retained heading is a violation" r_head noparking
expect_says 'heading .* Parking lot' "the heading violation names the section" r_head noparking

valid_single "$SHA_HEAD" | sed 's/^## Failure modes to anticipate$/## Risks/' \
    > "$TMP/r_head/plans/renamed.md"
expect_rc 1 "a renamed section is a missing heading" r_head renamed

# Test scope is required on an active plan, and must say something — "none"
# with its reason counts. An archived plan predates the section and is history,
# so neither the archive check nor a later check of an archived path asks for it.
valid_single "$SHA_HEAD" | sed '/^## Test scope$/,/^$/d' > "$TMP/r_head/plans/notestscope.md"
expect_rc 1 "an active plan without Test scope fails" r_head notestscope
expect_says 'heading .* Test scope' "the missing Test scope is named" r_head notestscope
valid_single "$SHA_HEAD" | sed '/^## Test scope$/,/^$/{ /^- /d; }' > "$TMP/r_head/plans/emptytestscope.md"
expect_rc 1 "an empty Test scope fails" r_head emptytestscope
expect_says 'test-scope' "the empty Test scope is diagnosed" r_head emptytestscope
mkdir -p "$TMP/r_head/plans/shipped"
valid_single "$SHA_HEAD" | sed '/^## Test scope$/,/^$/d' > "$TMP/r_head/plans/shipped/oldplan.md"
expect_rc 0 "an archived plan without Test scope passes" r_head oldplan
expect_rc 0 "an archived plan without Test scope passes --archive-move" r_head oldplan --archive-move
mkdir -p "$TMP/r_head/plans/archive/old-feature"
valid_single "$SHA_HEAD" | sed '/^## Test scope$/,/^$/d' > "$TMP/r_head/plans/archive/old-feature/nested.md"
expect_rc 0 "a plan archived in a feature folder without Test scope passes" r_head "$TMP/r_head/plans/archive/old-feature/nested.md"

# Tolerance: an EXTRA section is fine — Diagnosis and the task tier are optional.
{ valid_single "$SHA_HEAD"; echo; echo "## Diagnosis"; echo "- **Hypothesis:** the guard runs twice"; } \
    > "$TMP/r_head/plans/extra.md"
expect_rc 0 "an optional extra section is not a violation" r_head extra

# ======================================================== 3. STATUS MARKERS

mkrepo r_status
SHA_STATUS=$(head_of r_status)
valid_single "$SHA_STATUS" | grep -v '^\*\*Approval:' > "$TMP/r_status/plans/noapproval.md"
expect_rc 1 "a missing Approval marker is a violation" r_status noapproval
expect_says 'status .*Approval' "the status violation names the marker" r_status noapproval

valid_single "$SHA_STATUS" | sed 's/^\*\*Approval:.*$/**Approval: yes, go ahead**/' \
    > "$TMP/r_status/plans/loose.md"
expect_rc 1 "an Approval marker that is not DRAFT or APPROVED <date> is a violation" r_status loose

valid_single "$SHA_STATUS" | sed 's/^\*\*Approval:.*$/**Approval: DRAFT**/' \
    > "$TMP/r_status/plans/draft.md"
expect_rc 0 "DRAFT is a valid Approval marker" r_status draft

valid_single "$SHA_STATUS" | grep -v '^\*\*Authored at:' > "$TMP/r_status/plans/noauth.md"
expect_rc 1 "a missing Authored at marker is a violation" r_status noauth

valid_single "deadbee" > "$TMP/r_status/plans/badsha.md"
expect_rc 1 "an authored-at sha that resolves to nothing is a violation" r_status badsha
expect_says 'authored-at' "the unresolvable sha is reported as authored-at" r_status badsha

# Tolerance: a short-but-real sha resolves.
valid_single "$(printf '%s' "$SHA_STATUS" | cut -c1-8)" > "$TMP/r_status/plans/shortsha.md"
expect_rc 0 "an abbreviated but real sha resolves" r_status shortsha

# Tolerance: the audit record and spec-check lines sit in Status and say nothing
# the marker checks care about.
{ valid_single "$SHA_STATUS" | sed '/^\*\*Authored at:/a\
Verification pass 2026-09-01 — 9/9 claims resolve · 1 fixed (Work cited `old` → `new`)\
**Spec check** — 6/6 Work items evidenced · none unclaimed'; } > "$TMP/r_status/plans/records.md"
expect_rc 0 "audit and spec-check records in Status are not violations" r_status records

# ======================================================== 4. SCOPE CONTRACT

mkrepo r_scope
SHA_SCOPE=$(head_of r_scope)
valid_single "$SHA_SCOPE" | grep -v '^- \*\*Explicit exclusions:' > "$TMP/r_scope/plans/missing.md"
expect_rc 1 "a missing scope-contract field is a violation" r_scope missing
expect_says 'scope-contract .*Explicit exclusions' "the field violation names the field" r_scope missing

valid_single "$SHA_SCOPE" | sed 's/^- \*\*Intent class:.*$/- **Intent class:** medium/' \
    > "$TMP/r_scope/plans/badintent.md"
expect_rc 1 "an intent class outside the three values is a violation" r_scope badintent

valid_single "$SHA_SCOPE" | sed 's/^- \*\*Requested outcome:.*$/- **Requested outcome:**/' \
    > "$TMP/r_scope/plans/emptyfield.md"
expect_rc 1 "a scope-contract field with no value is a violation" r_scope emptyfield

for ic in "bounded outcome" "bounded consolidation" "system-wide cleanup"; do
    valid_single "$SHA_SCOPE" | sed "s/^- \*\*Intent class:.*\$/- **Intent class:** $ic/" \
        > "$TMP/r_scope/plans/ic.md"
    expect_rc 0 "intent class \`$ic\` is accepted" r_scope ic
done
valid_single "$SHA_SCOPE" | sed 's/^- \*\*Intent class:.*$/- **Intent class:** bounded outcome./' \
    > "$TMP/r_scope/plans/icdot.md"
expect_rc 0 "an intent class with a trailing period is accepted" r_scope icdot

# ===================================================== 5. WORK BULLET GRAMMAR

mkrepo r_work
SHA_WORK=$(head_of r_work)

valid_single "$SHA_WORK" | sed 's|^- `base.txt` — rewrite the base value$|- base.txt — rewrite the base value|' \
    > "$TMP/r_work/plans/bare.md"
expect_rc 1 "an unbackticked leading path is a violation" r_work bare
expect_says 'work-grammar' "the bare path is reported as a grammar violation" r_work bare

valid_single "$SHA_WORK" | sed 's|^- `base.txt` — rewrite the base value$|- `base.txt` rewrite the base value|' \
    > "$TMP/r_work/plans/nodash.md"
expect_rc 1 "a path bullet with no em dash is a violation" r_work nodash

valid_single "$SHA_WORK" | sed 's|^- `base.txt` — rewrite the base value$|- `base.txt` —|' \
    > "$TMP/r_work/plans/nochange.md"
expect_rc 1 "a path bullet with no change description is a violation" r_work nochange

valid_single "$SHA_WORK" | grep -v '^- `base.txt`' > "$TMP/r_work/plans/nofiles.md"
expect_rc 1 "a Work section naming no file is a violation" r_work nofiles

# Tolerance: metadata bullets, prose bullets, mid-bullet path mentions, a
# backticked non-path, a number that looks like an extension, an indented
# sub-bullet, a spaced path, and a directory path all pass untouched.
cat > "$TMP/r_work/plans/tolerant.md" <<EOF
# Tolerant

## Status
**Approval: APPROVED 2026-09-01**
**Authored at: $SHA_WORK**

## Goal
Exercise every legitimate Work bullet shape.

## Scope contract
- **Requested outcome:** tolerate the real formats
- **Named semantic boundary:** the Work grammar
- **Explicit inclusions:** base.txt
- **Explicit exclusions:** nothing else
- **Intent class:** bounded outcome

## Non-goals
- Not widening the grammar.

## Work
- Scope trace: DIRECT — the goal names it
- Consumes: none
- \`base.txt\` — rewrite the value; the old one moves to \`archive/base.txt\`
  \`base.txt\` — an indented continuation is not its own bullet
- \`My App/thing.swift\` — a path with a space stays one path
- \`skills/plan-workspace/\` — a directory bullet
- \`--archive-move\` — a backticked flag is not a path
- Validation commands — run the suite; it costs 1.5x the old time
- e.g. prose that opens with an abbreviation

## Decisions & findings
- none

## Failure modes to anticipate
- The grammar tightens and this fixture goes red.

## Test scope
- none — the fixture changes no testable logic.

## Done criteria
- Every bullet above is read the way this fixture says.

## Parking lot
(empty)
EOF
mkdir -p "$TMP/r_work/My App" "$TMP/r_work/skills/plan-workspace"
expect_rc 0 "every legitimate Work bullet shape passes" r_work tolerant
expect_quiet 'work-grammar' "no legitimate bullet is reported" r_work tolerant

# Tolerance: a fenced block quoting the grammar is sample text, not a bullet.
cat > "$TMP/r_work/plans/fenced.md" <<EOF
$(valid_single "$SHA_WORK")

## Appendix
\`\`\`markdown
## Work
- path/to/file.ext — the template models it this way
**Approval: DRAFT**
\`\`\`
EOF
expect_rc 0 "a fenced quotation of the grammar is not parsed as bullets" r_work fenced

# ========================================================== 6. MULTI-PHASE

master() { # $1 = sha, $2.. = extra Files-touched bullets
    local sha="$1"; shift
    cat <<EOF
# Fixture arc

## Phase map
**Phase p1 — first thing**
- Enters when: start here
- Done signal: base.txt carries the new value
- If it fails: no gate — fix-forward
- Shard: \`plans/arc-p1.md\`

**Phase p2 — second thing**
- Enters when: p1 landed
- Done signal: other.txt carries the new value
- If it fails: no gate — fix-forward
- Shard: \`plans/arc-p2.md\`

## Status & cold-start
**Approval: APPROVED 2026-09-01**
**Authored at: $sha**
Read \`plans/arc-p1.md\` FIRST. p1 is NEXT.

## Goal
Two bounded things, in order.

## Scope contract
- **Requested outcome:** both values updated
- **Named semantic boundary:** the fixture module
- **Explicit inclusions:** base.txt, other.txt
- **Explicit exclusions:** everything else
- **Intent class:** bounded outcome

## Non-goals
- Not touching anything else.

## Files touched
- \`base.txt\` — P1 — the base value
- \`other.txt\` — P2 — the other value
$*

## Background findings
Both files are read by the same caller.

## Done criteria
- Both values updated and the suite is green.

## Parking lot
(empty)
EOF
}

shard() { # $1 = id, $2 = path
    cat <<EOF
# arc-$1 — one bounded thing

You are phase \`$1\` of the \`arc\` plan. It updates one value as one commit.

## Locked decisions
See the master \`plans/arc.md\`. The decisions binding this phase:
- The value is written in place.

## Work
- Scope trace: DIRECT — the goal names it
- \`$2\` — rewrite the value

## Decisions & findings
### Decision: write in place  *(status: active)*
- **Rationale:** no migration is needed
- **Alternatives considered:** a copy; rejected as pointless
- **Evidence:** $2:1

## Failure modes to anticipate
- Another caller reads the old value.

## Test scope
- Extend: \`tests/test_value.py\` — add the new value as a case.

## Done criteria
- $2 holds the new value.
EOF
}

mkrepo r_multi
SHA_MULTI=$(head_of r_multi)
master "$SHA_MULTI" > "$TMP/r_multi/plans/arc.md"
shard p1 base.txt  > "$TMP/r_multi/plans/arc-p1.md"
shard p2 other.txt > "$TMP/r_multi/plans/arc-p2.md"
expect_rc 0 "a valid master plus shards exits 0" r_multi arc
expect_says 'ok — master \+ 2 shard' "the valid multi-phase run counts its shards" r_multi arc

# A shard is not a plan of its own: it is refused with a pointer at its master,
# rather than reported as a plan missing a dozen sections it never carries.
expect_rc 2 "a slug naming a shard is refused, not checked as a plan" r_multi arc-p1
expect_says 'is a shard of' "the shard refusal points at the master" r_multi arc-p1

rm "$TMP/r_multi/plans/arc-p2.md"
expect_rc 1 "a phase block naming a shard that is not on disk is a violation" r_multi arc
expect_says 'shard-set' "the missing shard is reported as shard-set" r_multi arc
shard p2 other.txt > "$TMP/r_multi/plans/arc-p2.md"

master "$SHA_MULTI" | sed '/^- Done signal: base.txt carries the new value$/d' \
    > "$TMP/r_multi/plans/arc.md"
expect_rc 1 "a phase block missing a sub-field is a violation" r_multi arc
expect_says 'phase-map .*Done signal' "the phase-map violation names the missing sub-field" r_multi arc

master "$SHA_MULTI" | sed 's/^\*\*Phase p2 — second thing\*\*$/**Phase p1 — second thing**/' \
    > "$TMP/r_multi/plans/arc.md"
expect_rc 1 "two blocks carrying one phase id is duplicate ownership" r_multi arc
expect_says 'duplicate-phase' "the duplicate id is reported as duplicate-phase" r_multi arc

master "$SHA_MULTI" | sed 's|^- Shard: `plans/arc-p2.md`$|- Shard: `plans/arc-p1.md`|' \
    > "$TMP/r_multi/plans/arc.md"
expect_rc 1 "two blocks naming one shard is duplicate ownership" r_multi arc

# One phase block in a Phase map means the plan should be the single-file shape.
master "$SHA_MULTI" | sed '/^\*\*Phase p2 — second thing\*\*$/,/^- Shard: `plans\/arc-p2.md`$/d' \
    > "$TMP/r_multi/plans/arc.md"
expect_rc 1 "a Phase map with one block is a violation" r_multi arc

master "$SHA_MULTI" > "$TMP/r_multi/plans/arc.md"

# Master/shard file-set agreement, both directions.
shard p2 third.txt > "$TMP/r_multi/plans/arc-p2.md"
expect_rc 1 "a shard path absent from Files touched is a violation" r_multi arc
expect_says 'file-set .*third.txt' "the unlisted shard path is named" r_multi arc
shard p2 other.txt > "$TMP/r_multi/plans/arc-p2.md"

master "$SHA_MULTI" '- `spare.txt` — P3 — nothing works on it' > "$TMP/r_multi/plans/arc.md"
expect_rc 1 "a Files-touched path no shard works is a violation" r_multi arc
expect_says 'file-set .*spare.txt' "the unworked master path is named" r_multi arc
master "$SHA_MULTI" > "$TMP/r_multi/plans/arc.md"

# Shard structure.
shard p2 other.txt | grep -v '^## Locked decisions$' > "$TMP/r_multi/plans/arc-p2.md"
expect_rc 1 "a shard missing a retained heading is a violation" r_multi arc
expect_says 'heading .*arc-p2.md.*Locked decisions' "the shard heading violation names the shard" r_multi arc

shard p2 other.txt | grep -v '^You are phase' > "$TMP/r_multi/plans/arc-p2.md"
expect_rc 1 "a shard with no phase outcome preamble is a violation" r_multi arc
expect_says 'shard ' "the missing preamble is reported against the shard" r_multi arc

shard p2 other.txt > "$TMP/r_multi/plans/arc-p2.md"
expect_rc 0 "the restored multi-phase set is valid again" r_multi arc

# Tolerance: shards resolved from plans/shipped/ by basename, the way an
# archived master's own paths still read `plans/<slug>-<phase>.md`.
mkrepo r_shipped
SHA_SHIPPED=$(head_of r_shipped)
mkdir -p "$TMP/r_shipped/plans/shipped"
master "$SHA_SHIPPED" > "$TMP/r_shipped/plans/shipped/arc.md"
shard p1 base.txt  > "$TMP/r_shipped/plans/shipped/arc-p1.md"
shard p2 other.txt > "$TMP/r_shipped/plans/shipped/arc-p2.md"
expect_rc 0 "an archived master resolves its shards beside it" r_shipped arc
shard p1 base.txt  | sed '/^## Test scope$/,/^$/d' > "$TMP/r_shipped/plans/shipped/arc-p1.md"
shard p2 other.txt | sed '/^## Test scope$/,/^$/d' > "$TMP/r_shipped/plans/shipped/arc-p2.md"
expect_rc 0 "archived shards without Test scope pass" r_shipped arc
shard p1 base.txt  > "$TMP/r_shipped/plans/shipped/arc-p1.md"
shard p2 other.txt > "$TMP/r_shipped/plans/shipped/arc-p2.md"

# ========================================================= 7. ARCHIVE-MOVE

mkrepo r_arch
SHA_ARCH=$(head_of r_arch)
mkdir -p "$TMP/r_arch/plans/shipped" "$TMP/r_arch/plans/handoffs"
valid_single "$SHA_ARCH" > "$TMP/r_arch/plans/shipped/moved.md"
expect_rc 0 "a fully moved plan passes --archive-move" r_arch moved --archive-move
valid_single "$SHA_ARCH" > "$TMP/r_arch/plans/stay.md"
expect_rc 1 "an unmoved active plan fails --archive-move" r_arch stay --archive-move
expect_says 'archive-move .*plans/stay.md' "the unmoved master is the leftover" r_arch stay --archive-move
rm "$TMP/r_arch/plans/stay.md"

valid_single "$SHA_ARCH" > "$TMP/r_arch/plans/moved.md"
expect_rc 1 "a master left in plans/ fails --archive-move" r_arch "$TMP/r_arch/plans/shipped/moved.md" --archive-move
expect_says 'archive-move' "the leftover master is reported as archive-move" r_arch "$TMP/r_arch/plans/shipped/moved.md" --archive-move
expect_rc 0 "the same leftovers are not checked without the flag" r_arch moved
rm "$TMP/r_arch/plans/moved.md"

touch "$TMP/r_arch/plans/handoffs/moved-p1.md"
expect_rc 1 "a surviving handoff file fails --archive-move" r_arch moved --archive-move
rm "$TMP/r_arch/plans/handoffs/moved-p1.md"

touch "$TMP/r_arch/plans/RESUME-moved.md"
expect_rc 1 "a surviving resume briefing fails --archive-move" r_arch moved --archive-move
rm "$TMP/r_arch/plans/RESUME-moved.md"

echo "- moved — the plan" > "$TMP/r_arch/plans/RESUME.md"
expect_rc 1 "a RESUME.md index line naming the slug fails --archive-move" r_arch moved --archive-move
rm "$TMP/r_arch/plans/RESUME.md"
expect_rc 0 "the archive checks are clean once the leftovers are gone" r_arch moved --archive-move

# ========================================================== 8. REGRESSIONS

# Marker uniqueness includes malformed duplicates, but ignores fenced examples.
{ valid_single "$SHA_STATUS"; echo '**Approval: DRAFT**'; } > "$TMP/r_status/plans/duplicate.md"
expect_rc 1 "conflicting approvals fail" r_status duplicate
expect_says 'exactly one Approval' "duplicate approval is diagnosed" r_status duplicate
{ valid_single "$SHA_STATUS"; echo '**Approval: yes**'; } > "$TMP/r_status/plans/duplicate.md"
expect_rc 1 "a malformed second approval also fails" r_status duplicate
{ valid_single "$SHA_STATUS"; echo "**Authored at: $SHA_STATUS**"; } > "$TMP/r_status/plans/duplicate.md"
expect_rc 1 "duplicate authored baselines fail" r_status duplicate
expect_says 'exactly one Authored at' "duplicate baseline is diagnosed" r_status duplicate

valid_single "$SHA_WORK" | sed '/^- Scope trace:/d' > "$TMP/r_work/plans/content.md"
expect_rc 1 "missing Scope trace fails" r_work content
expect_says 'scope-trace' "missing trace is diagnosed" r_work content
valid_single "$SHA_WORK" | sed 's/^- Scope trace:.*/- Scope trace:   /' > "$TMP/r_work/plans/content.md"
expect_rc 1 "blank Scope trace fails" r_work content
valid_single "$SHA_WORK" | sed '/^## Done criteria$/,/^## Parking lot$/{ /^- /d; }' > "$TMP/r_work/plans/content.md"
expect_rc 1 "empty Done criteria fails" r_work content
expect_says 'done-criteria' "empty acceptance section is diagnosed" r_work content
valid_single "$SHA_WORK" | sed '/^## Done criteria$/,/^## Parking lot$/{ s/^- .*/- [ ] /; }' > "$TMP/r_work/plans/content.md"
expect_rc 1 "an empty checklist is not acceptance content" r_work content
valid_single "$SHA_WORK" | sed 's/`base.txt`/`Makefile`/' > "$TMP/r_work/plans/content.md"
expect_rc 0 "a backticked extensionless root file is a path" r_work content

shard p2 other.txt | sed '/^- Scope trace:/d' > "$TMP/r_multi/plans/arc-p2.md"
expect_rc 1 "shards require Scope trace too" r_multi arc
shard p2 other.txt | sed '/^## Done criteria$/,$ { /^- /d; }' > "$TMP/r_multi/plans/arc-p2.md"
expect_rc 1 "shards require acceptance content too" r_multi arc
shard p2 other.txt | sed '/^## Test scope$/,/^$/d' > "$TMP/r_multi/plans/arc-p2.md"
expect_rc 1 "shards require Test scope too" r_multi arc
expect_says 'heading .*arc-p2.md.* Test scope' "the shard missing Test scope is named" r_multi arc
shard p2 other.txt > "$TMP/r_multi/plans/arc-p2.md"

# Membership determines the owner even when the shard name has no master prefix.
mv "$TMP/r_multi/plans/arc-p2.md" "$TMP/r_multi/plans/unrelated-name.md"
master "$SHA_MULTI" | sed 's/arc-p2.md/unrelated-name.md/' > "$TMP/r_multi/plans/arc.md"
expect_rc 2 "nonconventional shard name resolves by phase-map membership" r_multi unrelated-name
expect_says 'is a shard of `arc`' "membership resolution identifies actual owner" r_multi unrelated-name
# A filename that resembles a shard is not sufficient evidence of membership.
shard unused other.txt > "$TMP/r_multi/plans/arc-unused.md"
expect_rc 1 "an unlisted suffix file is checked as malformed rather than assumed a shard" r_multi arc-unused

# Archived copies are authoritative even if active copies with the same names exist.
echo malformed > "$TMP/r_shipped/plans/arc-p1.md"
expect_rc 0 "archived master ignores malformed active shard" r_shipped arc
rm "$TMP/r_shipped/plans/shipped/arc-p1.md"
shard p1 base.txt > "$TMP/r_shipped/plans/arc-p1.md"
expect_rc 1 "active shard cannot fill a missing archived shard" r_shipped arc
expect_says 'shard-set' "missing archive-local shard is diagnosed" r_shipped arc
shard p1 base.txt > "$TMP/r_shipped/plans/shipped/arc-p1.md"
expect_rc 2 "archived shard resolves its archived master" r_shipped "$TMP/r_shipped/plans/shipped/arc-p1.md"

# A root file named like metadata remains a file when backticked.
master "$SHA_MULTI" '- `Consumes` — this is a file claim' > "$TMP/r_multi/plans/arc.md"
expect_rc 1 "unclaimed backticked extensionless name fails file-set agreement" r_multi arc
expect_says 'file-set .*Consumes' "extensionless file is not silently discarded as metadata" r_multi arc

# A nested plans root resolves beside its master, before same-named root files.
mkrepo r_nested
SHA_NESTED=$(head_of r_nested)
mkdir -p "$TMP/r_nested/sub/plans"
master "$SHA_NESTED" > "$TMP/r_nested/sub/plans/arc.md"
shard p1 base.txt > "$TMP/r_nested/sub/plans/arc-p1.md"
shard p2 other.txt > "$TMP/r_nested/sub/plans/arc-p2.md"
echo malformed > "$TMP/r_nested/plans/arc-p1.md"
expect_rc 0 "nested master uses its own plans directory" r_nested "$TMP/r_nested/sub/plans/arc.md"
expect_rc 2 "nested shard resolves actual local owner" r_nested "$TMP/r_nested/sub/plans/arc-p2.md"

# Membership drives archive leftovers, including nonconventional shard names.
mkrepo r_members
SHA_MEMBERS=$(head_of r_members)
mkdir -p "$TMP/r_members/plans/archive"
master "$SHA_MEMBERS" | sed 's/arc-p2.md/recovery.md/' > "$TMP/r_members/plans/archive/arc.md"
shard p1 base.txt > "$TMP/r_members/plans/archive/arc-p1.md"
shard p2 other.txt > "$TMP/r_members/plans/archive/recovery.md"
valid_single "$SHA_MEMBERS" > "$TMP/r_members/plans/arc-unrelated.md"
expect_rc 0 "archive check ignores unrelated prefix collision" r_members arc --archive-move
shard p2 other.txt > "$TMP/r_members/plans/recovery.md"
expect_rc 1 "nonconventional declared shard left active fails archive check" r_members arc --archive-move
expect_says 'archive-move .*plans/recovery.md' "archive leftover names actual member" r_members arc --archive-move
expect_rc 0 "active leftover is not checked without archive flag" r_members arc
rm "$TMP/r_members/plans/archive/recovery.md"
expect_rc 1 "archive directory cannot borrow missing member from active plans" r_members arc
expect_says 'shard-set' "archive-local absence is diagnosed" r_members arc
shard p2 other.txt > "$TMP/r_members/plans/archive/recovery.md"
expect_rc 2 "archive shard lookup finds its actual owner" r_members "$TMP/r_members/plans/archive/recovery.md"

# ------------------------------------------- the suite must not silently shrink
EXPECTED=117
if [ "$((pass + fail))" -ne "$EXPECTED" ]; then
    bad "suite size: ran $((pass + fail)) assertions, expected $EXPECTED — assertions were added or silently skipped"
fi

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
